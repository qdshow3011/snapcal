package main

import (
	"crypto/md5"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"time"
)

// ---- 收费（KEpay / 开易支付，易支付 V1 协议）----
// KEpay 只做收银台路由与对账，永不做 merchant of record；钱走支付宝商户账户。
// 签名：除 sign/sign_type 外非空参数按名 ASCII 升序 k=v&k=v，末尾拼商户密钥后 MD5 小写
//（见 KEpay 仓库 docs/API.md 与 src/Epay.php）。
// billing_enabled 默认关：价格与支付宝公钥未就绪前下单接口明确拒绝，不假称能收款。

// kepaySign 易支付 V1 MD5 签名。
func kepaySign(params map[string]string, key string) string {
	keys := make([]string, 0, len(params))
	for k, v := range params {
		if k == "sign" || k == "sign_type" || v == "" {
			continue
		}
		keys = append(keys, k)
	}
	sort.Strings(keys)
	parts := make([]string, 0, len(keys))
	for _, k := range keys {
		parts = append(parts, k+"="+params[k])
	}
	sum := md5.Sum([]byte(strings.Join(parts, "&") + key))
	return hex.EncodeToString(sum[:])
}

func kepayVerify(params map[string]string, key string) bool {
	sign := strings.ToLower(strings.TrimSpace(params["sign"]))
	if sign == "" || key == "" {
		return false
	}
	if st := strings.ToUpper(strings.TrimSpace(params["sign_type"])); st != "" && st != "MD5" {
		return false
	}
	return kepaySign(params, key) == sign
}

func centsToMoney(cents int) string {
	return fmt.Sprintf("%d.%02d", cents/100, cents%100)
}

func moneyToCents(money string) (int, bool) {
	money = strings.TrimSpace(money)
	parts := strings.Split(money, ".")
	if len(parts) > 2 {
		return 0, false
	}
	yuan, err := strconv.Atoi(parts[0])
	if err != nil || yuan < 0 {
		return 0, false
	}
	fen := 0
	if len(parts) == 2 {
		f := parts[1]
		if len(f) == 1 {
			f += "0"
		}
		if len(f) != 2 {
			return 0, false
		}
		fen, err = strconv.Atoi(f)
		if err != nil {
			return 0, false
		}
	}
	return yuan*100 + fen, true
}

type product struct {
	ID             string `json:"id"`
	Name           string `json:"name"`
	PriceCents     int    `json:"price_cents"`
	MembershipDays int    `json:"membership_days"`
	Credits        int    `json:"credits"`
	Enabled        bool   `json:"enabled"`
	Sort           int    `json:"sort"`
}

func (s *server) listProducts(onlyEnabled bool) []product {
	q := `SELECT id,name,price_cents,membership_days,credits,enabled,sort FROM products`
	if onlyEnabled {
		q += ` WHERE enabled=1`
	}
	q += ` ORDER BY sort ASC, price_cents ASC`
	rows, err := s.db.Query(q)
	if err != nil {
		return []product{}
	}
	defer rows.Close()
	out := []product{}
	for rows.Next() {
		var p product
		var enabled int
		if rows.Scan(&p.ID, &p.Name, &p.PriceCents, &p.MembershipDays, &p.Credits, &enabled, &p.Sort) == nil {
			p.Enabled = enabled != 0
			out = append(out, p)
		}
	}
	return out
}

func (s *server) handleProducts(w http.ResponseWriter, r *http.Request) {
	cfg := s.loadConfig()
	writeJSON(w, http.StatusOK, map[string]any{
		"products":        s.listProducts(true),
		"billing_enabled": cfg.BillingEnabled,
	})
}

// handleMe 权益状态：会员到期、剩余次数、今日配额、功能可用性。
func (s *server) handleMe(w http.ResponseWriter, r *http.Request) {
	u := s.authUser(w, r)
	if u == nil {
		return
	}
	cfg := s.loadConfig()
	writeJSON(w, http.StatusOK, s.mePayload(u, cfg))
}

func (s *server) mePayload(u *user, cfg appConfig) map[string]any {
	member := u.isMember(s.now())
	var until any
	if u.MembershipUntil != "" {
		until = u.MembershipUntil
	}
	return map[string]any{
		"user_id":          u.ID,
		"nickname":         u.Nickname,
		"is_member":        member,
		"membership_until": until,
		"credits":          u.Credits,
		"daily_quota":      u.quotaFor(cfg, s.now()),
		"remaining_today":  s.remainingToday(u, cfg),
		"billing_enabled":  cfg.BillingEnabled,
		"features":         s.effectiveFeatures(u, cfg),
	}
}

// effectiveFeatures 功能可用性：全局开关 × 会员门控（糖尿病/血糖/周报为会员功能，
// 云同步基础记录免费可用；免费用户已有数据不锁死，同步接口不拦）。
func (s *server) effectiveFeatures(u *user, cfg appConfig) map[string]bool {
	member := u != nil && u.isMember(s.now())
	return map[string]bool{
		"diabetes":      cfg.Features["diabetes"] && member,
		"glucose":       cfg.Features["glucose"] && member,
		"weekly_report": cfg.Features["weekly_report"] && member,
		"cloud_sync":    true,
	}
}

type order struct {
	ID             string `json:"order_id"`
	UserID         string `json:"user_id,omitempty"`
	ProductID      string `json:"product_id"`
	ProductName    string `json:"product_name"`
	AmountCents    int    `json:"amount_cents"`
	Status         string `json:"status"`
	PayType        string `json:"pay_type"`
	KepayTradeNo   string `json:"kepay_trade_no,omitempty"`
	ChannelTradeNo string `json:"channel_trade_no,omitempty"`
	MembershipDays int    `json:"membership_days"`
	Credits        int    `json:"credits"`
	CreatedAt      string `json:"created_at"`
	PaidAt         string `json:"paid_at,omitempty"`
	ExpiresAt      string `json:"expires_at,omitempty"`
}

const orderSelect = `SELECT id,user_id,product_id,product_name,amount_cents,status,pay_type,
	kepay_trade_no,channel_trade_no,membership_days,credits,created_at,paid_at,expires_at FROM orders`

func scanOrder(row interface{ Scan(...any) error }) (*order, error) {
	var o order
	err := row.Scan(&o.ID, &o.UserID, &o.ProductID, &o.ProductName, &o.AmountCents, &o.Status,
		&o.PayType, &o.KepayTradeNo, &o.ChannelTradeNo, &o.MembershipDays, &o.Credits,
		&o.CreatedAt, &o.PaidAt, &o.ExpiresAt)
	if err != nil {
		return nil, err
	}
	return &o, nil
}

// expireStaleOrders 把超时未付订单置为 expired（下单/查单时顺带执行）。
func (s *server) expireStaleOrders() {
	now := s.now().UTC().Format(time.RFC3339)
	_, _ = s.db.Exec(`UPDATE orders SET status='expired',updated_at=? WHERE status='pending' AND expires_at<>'' AND expires_at<?`, now, now)
}

func (s *server) handleCreateOrder(w http.ResponseWriter, r *http.Request) {
	u := s.authUser(w, r)
	if u == nil {
		return
	}
	if u.Disabled {
		writeError(w, http.StatusForbidden, "disabled", "账号已被停用，如有疑问请联系我们")
		return
	}
	cfg := s.loadConfig()
	if !cfg.BillingEnabled {
		writeError(w, http.StatusServiceUnavailable, "billing_disabled", "收费尚未开通，敬请期待")
		return
	}
	if s.kepayPID == "" || s.kepayKey == "" {
		writeError(w, http.StatusServiceUnavailable, "billing_disabled", "支付通道尚未配置")
		return
	}
	var req struct {
		ProductID string `json:"product_id"`
		PayType   string `json:"pay_type"`
	}
	if !decodeBody(w, r, &req) {
		return
	}
	var p product
	var enabled int
	err := s.db.QueryRow(`SELECT id,name,price_cents,membership_days,credits,enabled,sort FROM products WHERE id=?`,
		strings.TrimSpace(req.ProductID)).Scan(&p.ID, &p.Name, &p.PriceCents, &p.MembershipDays, &p.Credits, &enabled, &p.Sort)
	if err == sql.ErrNoRows || enabled == 0 {
		writeError(w, http.StatusBadRequest, "bad_request", "商品不存在或已下架")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "下单失败，请重试")
		return
	}
	payType := strings.TrimSpace(req.PayType)
	if payType == "" {
		payType = cfg.KepayType
	}
	if payType != "alipay" && payType != "wxpay" {
		writeError(w, http.StatusBadRequest, "bad_request", "支付方式不支持")
		return
	}
	s.expireStaleOrders()
	now := s.now().UTC()
	orderID := "SC" + now.Format("20060102150405") + strings.ToUpper(randomHex(5))
	expires := now.Add(2 * time.Hour)
	if _, err := s.db.Exec(`INSERT INTO orders(id,user_id,product_id,product_name,amount_cents,status,pay_type,
		membership_days,credits,created_at,updated_at,expires_at) VALUES(?,?,?,?,?,'pending',?,?,?,?,?,?)`,
		orderID, u.ID, p.ID, p.Name, p.PriceCents, payType, p.MembershipDays, p.Credits,
		now.Format(time.RFC3339), now.Format(time.RFC3339), expires.Format(time.RFC3339)); err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "下单失败，请重试")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"order_id":     orderID,
		"pay_url":      s.kepayPayURL(orderID, p, payType),
		"amount_cents": p.PriceCents,
		"status":       "pending",
		"expires_at":   expires.Format(time.RFC3339),
	})
}

// kepayPayURL 构造 KEpay submit.php 收银台跳转 URL（签名参数）。
func (s *server) kepayPayURL(orderID string, p product, payType string) string {
	params := map[string]string{
		"pid":          s.kepayPID,
		"type":         payType,
		"out_trade_no": orderID,
		"notify_url":   s.publicBase + "/api/v1/pay/notify",
		"return_url":   s.publicBase + "/pay/return",
		"name":         "拍卡记" + p.Name,
		"money":        centsToMoney(p.PriceCents),
	}
	params["sign"] = kepaySign(params, s.kepayKey)
	params["sign_type"] = "MD5"
	q := url.Values{}
	for k, v := range params {
		q.Set(k, v)
	}
	return strings.TrimRight(s.kepayBase, "/") + "/submit.php?" + q.Encode()
}

func (s *server) handleMyOrders(w http.ResponseWriter, r *http.Request) {
	u := s.authUser(w, r)
	if u == nil {
		return
	}
	s.expireStaleOrders()
	// 待支付订单顺带查单兜底（回调丢失时用户打开订单页即可补开通），限最近 5 单。
	if s.kepayPID != "" && s.kepayKey != "" {
		rows, err := s.db.Query(`SELECT id FROM orders WHERE user_id=? AND status='pending' ORDER BY created_at DESC LIMIT 5`, u.ID)
		if err == nil {
			ids := []string{}
			for rows.Next() {
				var id string
				if rows.Scan(&id) == nil {
					ids = append(ids, id)
				}
			}
			rows.Close()
			for _, id := range ids {
				_, _ = s.syncOrderFromKepay(id, "client_poll")
			}
		}
	}
	rows, err := s.db.Query(orderSelect+` WHERE user_id=? ORDER BY created_at DESC LIMIT 100`, u.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "查询失败")
		return
	}
	defer rows.Close()
	orders := []order{}
	for rows.Next() {
		if o, err := scanOrder(rows); err == nil {
			o.UserID = ""
			orders = append(orders, *o)
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"orders": orders})
}

// grantOrderPaid 订单状态机：pending/expired -> paid 并开通权益，幂等防重放。
// 返回是否本次新开通。已 paid 重复通知直接返回 false，不重复延期/入账。
func (s *server) grantOrderPaid(orderID, kepayTradeNo, channelTradeNo, source string) (bool, error) {
	tx, err := s.db.Begin()
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	var userID, status string
	var days, credits, granted int
	err = tx.QueryRow(`SELECT user_id,status,membership_days,credits,granted FROM orders WHERE id=?`, orderID).
		Scan(&userID, &status, &days, &credits, &granted)
	if err == sql.ErrNoRows {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	now := s.now().UTC()
	nowStr := now.Format(time.RFC3339)
	if status == "paid" && granted == 1 {
		_, _ = tx.Exec(`UPDATE orders SET notify_count=notify_count+1,last_notify_at=? WHERE id=?`, nowStr, orderID)
		return false, tx.Commit()
	}
	if status == "refunded" || status == "failed" {
		return false, tx.Commit()
	}
	res, err := tx.Exec(`UPDATE orders SET status='paid',paid_at=?,updated_at=?,granted=1,
		kepay_trade_no=CASE WHEN ?<>'' THEN ? ELSE kepay_trade_no END,
		channel_trade_no=CASE WHEN ?<>'' THEN ? ELSE channel_trade_no END,
		notify_count=notify_count+1,last_notify_at=?,reconcile_note=?
		WHERE id=? AND granted=0`,
		nowStr, nowStr, kepayTradeNo, kepayTradeNo, channelTradeNo, channelTradeNo, nowStr, source, orderID)
	if err != nil {
		return false, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return false, tx.Commit()
	}
	if days > 0 {
		var until string
		_ = tx.QueryRow(`SELECT membership_until FROM users WHERE id=?`, userID).Scan(&until)
		base := now
		if t, err := time.Parse(time.RFC3339, until); err == nil && t.After(now) {
			base = t // 未到期续费从原到期日顺延
		}
		newUntil := base.AddDate(0, 0, days).Format(time.RFC3339)
		if _, err := tx.Exec(`UPDATE users SET membership_until=? WHERE id=?`, newUntil, userID); err != nil {
			return false, err
		}
	}
	if credits > 0 {
		if _, err := tx.Exec(`UPDATE users SET credits=credits+? WHERE id=?`, credits, userID); err != nil {
			return false, err
		}
	}
	return true, tx.Commit()
}

// revokeOrderRefunded 退款登记并回收权益（次数扣回不低于 0，会员天数扣回不早于现在）。
func (s *server) revokeOrderRefunded(orderID, source string) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var userID, status string
	var days, credits int
	err = tx.QueryRow(`SELECT user_id,status,membership_days,credits FROM orders WHERE id=?`, orderID).
		Scan(&userID, &status, &days, &credits)
	if err != nil {
		return nil
	}
	if status != "paid" {
		return tx.Commit()
	}
	now := s.now().UTC()
	if _, err := tx.Exec(`UPDATE orders SET status='refunded',updated_at=?,reconcile_note=? WHERE id=? AND status='paid'`,
		now.Format(time.RFC3339), source, orderID); err != nil {
		return err
	}
	if credits > 0 {
		_, _ = tx.Exec(`UPDATE users SET credits=MAX(0,credits-?) WHERE id=?`, credits, userID)
	}
	if days > 0 {
		var until string
		_ = tx.QueryRow(`SELECT membership_until FROM users WHERE id=?`, userID).Scan(&until)
		if t, err := time.Parse(time.RFC3339, until); err == nil {
			nt := t.AddDate(0, 0, -days)
			if nt.Before(now) {
				nt = now
			}
			_, _ = tx.Exec(`UPDATE users SET membership_until=? WHERE id=?`, nt.Format(time.RFC3339), userID)
		}
	}
	return tx.Commit()
}

// kepayQueryOrder 查单（api.php act=order，签名鉴权不用 key 明文）。
// 返回 KEpay 侧状态：1 已支付，2 已退款，0 未支付；err 表示查单不可用。
func (s *server) kepayQueryOrder(orderID string) (status int, tradeNo string, amountCents int, err error) {
	params := map[string]string{"act": "order", "pid": s.kepayPID, "out_trade_no": orderID}
	params["sign"] = kepaySign(params, s.kepayKey)
	params["sign_type"] = "MD5"
	q := url.Values{}
	for k, v := range params {
		q.Set(k, v)
	}
	reqURL := strings.TrimRight(s.kepayBase, "/") + "/api.php?" + q.Encode()
	client := &http.Client{Timeout: 10 * time.Second}
	resp, err := client.Get(reqURL)
	if err != nil {
		return 0, "", 0, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return 0, "", 0, err
	}
	var parsed struct {
		Code    int    `json:"code"`
		Msg     string `json:"msg"`
		TradeNo string `json:"trade_no"`
		Money   string `json:"money"`
		Status  int    `json:"status"`
	}
	if json.Unmarshal(data, &parsed) != nil || parsed.Code != 1 {
		return 0, "", 0, fmt.Errorf("KEpay 查单失败: %s", strings.TrimSpace(string(data)))
	}
	amountCents, _ = moneyToCents(parsed.Money)
	return parsed.Status, parsed.TradeNo, amountCents, nil
}

// kepaySyncOrder 触发 KEpay 向支付宝查单补记（act=sync），尽力而为。
func (s *server) kepaySyncOrder(orderID string) {
	params := map[string]string{"act": "sync", "pid": s.kepayPID, "out_trade_no": orderID}
	params["sign"] = kepaySign(params, s.kepayKey)
	params["sign_type"] = "MD5"
	q := url.Values{}
	for k, v := range params {
		q.Set(k, v)
	}
	client := &http.Client{Timeout: 15 * time.Second}
	resp, err := client.Get(strings.TrimRight(s.kepayBase, "/") + "/api.php?" + q.Encode())
	if err == nil {
		resp.Body.Close()
	}
}

// syncOrderFromKepay 查单兜底：KEpay 显示已付且金额一致才开通。返回订单当前状态。
func (s *server) syncOrderFromKepay(orderID, source string) (string, error) {
	var status string
	var amount int
	err := s.db.QueryRow(`SELECT status,amount_cents FROM orders WHERE id=?`, orderID).Scan(&status, &amount)
	if err != nil {
		return "", err
	}
	if status == "paid" || status == "refunded" {
		return status, nil
	}
	kStatus, tradeNo, kAmount, err := s.kepayQueryOrder(orderID)
	if err != nil {
		return status, err
	}
	if kStatus != 1 {
		s.kepaySyncOrder(orderID)
		kStatus, tradeNo, kAmount, err = s.kepayQueryOrder(orderID)
		if err != nil {
			return status, err
		}
	}
	if kStatus == 1 {
		if kAmount != amount {
			_, _ = s.db.Exec(`UPDATE orders SET reconcile_note=? WHERE id=?`,
				fmt.Sprintf("金额不一致: KEpay %d 分 vs 本地 %d 分", kAmount, amount), orderID)
			return status, fmt.Errorf("金额不一致")
		}
		if _, err := s.grantOrderPaid(orderID, tradeNo, "", source); err != nil {
			return status, err
		}
		return "paid", nil
	}
	if kStatus == 2 {
		_ = s.revokeOrderRefunded(orderID, source)
		return "refunded", nil
	}
	return status, nil
}

// handlePayNotify KEpay 异步通知：验签 + 核金额 + 查单兜底确认后开通，幂等。
// 成功返回纯文本 success（KEpay 约定），否则 fail。
func (s *server) handlePayNotify(w http.ResponseWriter, r *http.Request) {
	_ = r.ParseForm()
	params := map[string]string{}
	for k, vs := range r.Form {
		if len(vs) > 0 {
			params[k] = vs[0]
		}
	}
	fail := func() {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		_, _ = w.Write([]byte("fail"))
	}
	if s.kepayKey == "" || params["pid"] != s.kepayPID || !kepayVerify(params, s.kepayKey) {
		fail()
		return
	}
	orderID := params["out_trade_no"]
	var amount int
	var status string
	err := s.db.QueryRow(`SELECT amount_cents,status FROM orders WHERE id=?`, orderID).Scan(&amount, &status)
	if err != nil {
		fail()
		return
	}
	if cents, ok := moneyToCents(params["money"]); !ok || cents != amount {
		_, _ = s.db.Exec(`UPDATE orders SET reconcile_note=? WHERE id=?`, "通知金额与订单不一致", orderID)
		fail()
		return
	}
	switch params["trade_status"] {
	case "TRADE_SUCCESS":
		// 查单兜底确认：KEpay 侧确已支付才开通（防伪造/重放旧通知）。
		newStatus, err := s.syncOrderFromKepay(orderID, "notify")
		if err != nil || newStatus != "paid" {
			// 查单暂时不可用但通知验签已通过：记录待对账，返回 fail 让对方重试/后台补单。
			_, _ = s.db.Exec(`UPDATE orders SET notify_count=notify_count+1,last_notify_at=?,reconcile_note=? WHERE id=?`,
				s.now().UTC().Format(time.RFC3339), "通知验签通过，查单未确认", orderID)
			fail()
			return
		}
		// 补记 KEpay 交易号。
		if params["trade_no"] != "" {
			_, _ = s.db.Exec(`UPDATE orders SET kepay_trade_no=? WHERE id=? AND kepay_trade_no=''`, params["trade_no"], orderID)
		}
	case "TRADE_REFUND":
		_ = s.revokeOrderRefunded(orderID, "notify_refund")
	default:
		fail()
		return
	}
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	_, _ = w.Write([]byte("success"))
}

// handlePayReturn 支付后同步跳转落地页（开通以异步通知/查单为准，此页仅提示）。
func (s *server) handlePayReturn(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_, _ = w.Write([]byte(`<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>拍卡记 · 支付结果</title>
<style>body{margin:0;font-family:-apple-system,"PingFang SC","Microsoft YaHei",sans-serif;background:#0f1f18;color:#e8f2ec;display:flex;min-height:100vh;align-items:center;justify-content:center}main{text-align:center;padding:32px 20px}p{color:#b7cdc0;line-height:1.7}</style>
</head><body><main><h1>支付处理中</h1><p>如已完成支付，会员权益将在数秒内开通，请返回拍卡记 App 查看「我的」页面。</p></main></body></html>`))
}
