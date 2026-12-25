package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestSyncPushPullLWW(t *testing.T) {
	_, h := newTestServer(t)
	_, token := register(t, h)

	push := `{"meals":[{"id":"m1","created_at":"2026-12-22T08:00:00+08:00","meal_type":"breakfast","note":"v1","items":[{"id":"i1","name":"米饭","calories":195}],"updated_at":1000,"deleted":false}],
		"profile":{"nickname":"小明","diabetes":true,"updated_at":1000},
		"settings":{"engine":"server","updated_at":1000},
		"glucose":[{"id":"g1","value_mmol":6.1,"kind":"fasting","measured_at":1000,"note":"","updated_at":1000,"deleted":false}]}`
	rec := do(t, h, "POST", "/api/v1/sync/push", push, token)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"accepted":4`) {
		t.Fatalf("push 应接受 4 条: %d %s", rec.Code, rec.Body)
	}
	var pushResp struct {
		ServerTime int64 `json:"server_time"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &pushResp)
	if pushResp.ServerTime <= 0 {
		t.Fatalf("server_time 应为毫秒戳: %s", rec.Body)
	}

	// 全量 pull
	rec = do(t, h, "GET", "/api/v1/sync/pull?since=0", "", token)
	body := rec.Body.String()
	for _, want := range []string{`"m1"`, "小明", `"g1"`, `"value_mmol":6.1`, `"meal_type":"breakfast"`} {
		if !strings.Contains(body, want) {
			t.Fatalf("pull 应含 %s: %s", want, body)
		}
	}
	// 增量 pull：since=server_time 应为空
	rec = do(t, h, "GET", fmt.Sprintf("/api/v1/sync/pull?since=%d", pushResp.ServerTime), "", token)
	var pull struct {
		Meals   []json.RawMessage `json:"meals"`
		Glucose []json.RawMessage `json:"glucose"`
		Profile json.RawMessage   `json:"profile"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &pull)
	if len(pull.Meals) != 0 || len(pull.Glucose) != 0 || (len(pull.Profile) != 0 && string(pull.Profile) != "null") {
		t.Fatalf("增量 pull 应为空: %s", rec.Body)
	}

	// 旧 updated_at 不覆盖（LWW）
	stale := `{"meals":[{"id":"m1","meal_type":"breakfast","note":"旧版","items":[],"updated_at":500,"deleted":false}]}`
	rec = do(t, h, "POST", "/api/v1/sync/push", stale, token)
	if !strings.Contains(rec.Body.String(), `"accepted":0`) {
		t.Fatalf("旧版本不应接受: %s", rec.Body)
	}
	// 墓碑删除
	tomb := `{"meals":[{"id":"m1","meal_type":"breakfast","note":"","items":[],"updated_at":2000,"deleted":true}]}`
	rec = do(t, h, "POST", "/api/v1/sync/push", tomb, token)
	if !strings.Contains(rec.Body.String(), `"accepted":1`) {
		t.Fatalf("墓碑应接受: %s", rec.Body)
	}
	rec = do(t, h, "GET", fmt.Sprintf("/api/v1/sync/pull?since=%d", pushResp.ServerTime), "", token)
	if !strings.Contains(rec.Body.String(), `"deleted":true`) {
		t.Fatalf("增量 pull 应含墓碑: %s", rec.Body)
	}
	// 非法 glucose kind 被跳过；无 token 被拒
	bad := `{"glucose":[{"id":"g2","value_mmol":6.0,"kind":"weird","measured_at":1,"updated_at":3000}]}`
	rec = do(t, h, "POST", "/api/v1/sync/push", bad, token)
	if !strings.Contains(rec.Body.String(), `"accepted":0`) {
		t.Fatalf("非法 kind 应跳过: %s", rec.Body)
	}
	if rec := do(t, h, "GET", "/api/v1/sync/pull?since=0", "", ""); rec.Code != 401 {
		t.Fatalf("无 token pull 应 401，得到 %d", rec.Code)
	}
	// 食物库预置
	rec = do(t, h, "GET", "/api/v1/foods", "", "")
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "白米饭") || !strings.Contains(rec.Body.String(), `"gi":83`) {
		t.Fatalf("foods 应含预置白米饭 GI83: %s", rec.Body)
	}
}

func TestConfigV11Fields(t *testing.T) {
	s, h := newTestServer(t)
	_, token := register(t, h)
	if _, err := s.db.Exec(`UPDATE app_config SET value='1.1.0' WHERE key='min_app_version'`); err != nil {
		t.Fatal(err)
	}
	rec := do(t, h, "GET", "/api/v1/config", "", token)
	var cfg struct {
		Announcement   string          `json:"announcement"`
		MinVersion     string          `json:"min_version"`
		DefaultModel   string          `json:"default_model"`
		DailyQuota     int             `json:"daily_quota"`
		BillingEnabled bool            `json:"billing_enabled"`
		IsMember       bool            `json:"is_member"`
		Features       map[string]bool `json:"features"`
		Switches       map[string]bool `json:"feature_switches"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &cfg)
	if cfg.MinVersion != "1.1.0" || cfg.DefaultModel != "qwen/qwen4-35b-a3b" || cfg.DailyQuota != 5 || cfg.BillingEnabled {
		t.Fatalf("config 新字段异常: %s", rec.Body)
	}
	// 免费用户：全局开关开，但会员功能不可用；云同步可用
	if !cfg.Switches["diabetes"] || cfg.Features["diabetes"] || !cfg.Features["cloud_sync"] {
		t.Fatalf("feature gate 异常: %s", rec.Body)
	}
	// 商品列表：月卡 ¥18 / 年卡 ¥128，收费关
	rec = do(t, h, "GET", "/api/v1/products", "", "")
	if !strings.Contains(rec.Body.String(), `"member_month"`) || !strings.Contains(rec.Body.String(), `"price_cents":1800`) ||
		!strings.Contains(rec.Body.String(), `"price_cents":12800`) || !strings.Contains(rec.Body.String(), `"billing_enabled":false`) {
		t.Fatalf("products 异常: %s", rec.Body)
	}
	// billing 关时下单明确拒绝
	rec = do(t, h, "POST", "/api/v1/orders", `{"product_id":"member_month"}`, token)
	if rec.Code != 503 || errCode(t, rec) != "billing_disabled" {
		t.Fatalf("收费关时下单应 503 billing_disabled: %d %s", rec.Code, rec.Body)
	}
	// me：免费状态
	rec = do(t, h, "GET", "/api/v1/me", "", token)
	if !strings.Contains(rec.Body.String(), `"is_member":false`) || !strings.Contains(rec.Body.String(), `"daily_quota":5`) {
		t.Fatalf("me 异常: %s", rec.Body)
	}
}

// fakeKepay 模拟 KEpay api.php 查单。
func fakeKepay(t *testing.T, paid *bool, amount string) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api.php" {
			http.NotFound(w, r)
			return
		}
		status := 0
		if *paid {
			status = 1
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"code": 1, "trade_no": "KE123", "out_trade_no": r.URL.Query().Get("out_trade_no"),
			"money": amount, "status": status,
		})
	}))
}

func TestOrderNotifyGrantAndReplay(t *testing.T) {
	s, h := newTestServer(t)
	uid, token := register(t, h)
	paid := true
	kepay := fakeKepay(t, &paid, "18.00")
	defer kepay.Close()
	s.kepayPID, s.kepayKey, s.kepayBase = "100001", "test-kepay-key", kepay.URL
	s.publicBase = "https://snapcal.example.com"
	if _, err := s.db.Exec(`UPDATE app_config SET value='true' WHERE key='billing_enabled'`); err != nil {
		t.Fatal(err)
	}
	rec := do(t, h, "POST", "/api/v1/orders", `{"product_id":"member_month"}`, token)
	if rec.Code != 200 {
		t.Fatalf("下单应 200: %d %s", rec.Code, rec.Body)
	}
	var orderResp struct {
		OrderID string `json:"order_id"`
		PayURL  string `json:"pay_url"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &orderResp)
	if orderResp.OrderID == "" || !strings.Contains(orderResp.PayURL, "/submit.php?") ||
		!strings.Contains(orderResp.PayURL, "sign=") || !strings.Contains(orderResp.PayURL, "money=18.00") {
		t.Fatalf("pay_url 异常: %s", rec.Body)
	}
	// 验 pay_url 签名
	u, _ := url.Parse(orderResp.PayURL)
	params := map[string]string{}
	for k, vs := range u.Query() {
		params[k] = vs[0]
	}
	if !kepayVerify(params, "test-kepay-key") {
		t.Fatalf("pay_url 签名应可验: %s", orderResp.PayURL)
	}

	notify := func() *httptest.ResponseRecorder {
		p := map[string]string{
			"pid": "100001", "trade_no": "KE123", "out_trade_no": orderResp.OrderID,
			"type": "alipay", "name": "拍卡记会员月卡", "money": "18.00", "trade_status": "TRADE_SUCCESS",
		}
		p["sign"] = kepaySign(p, "test-kepay-key")
		p["sign_type"] = "MD5"
		q := url.Values{}
		for k, v := range p {
			q.Set(k, v)
		}
		return do(t, h, "GET", "/api/v1/pay/notify?"+q.Encode(), "", "")
	}
	rec = notify()
	if rec.Body.String() != "success" {
		t.Fatalf("通知应回 success: %s", rec.Body)
	}
	// 会员开通：me 显示会员 + 配额 200
	rec = do(t, h, "GET", "/api/v1/me", "", token)
	if !strings.Contains(rec.Body.String(), `"is_member":true`) || !strings.Contains(rec.Body.String(), `"daily_quota":200`) {
		t.Fatalf("开通后 me 异常: %s", rec.Body)
	}
	var until1 string
	_ = s.db.QueryRow(`SELECT membership_until FROM users WHERE id=?`, uid).Scan(&until1)
	// 重放通知：仍 success，但不重复延期
	rec = notify()
	if rec.Body.String() != "success" {
		t.Fatalf("重放通知应回 success: %s", rec.Body)
	}
	var until2 string
	_ = s.db.QueryRow(`SELECT membership_until FROM users WHERE id=?`, uid).Scan(&until2)
	if until1 != until2 {
		t.Fatalf("重放不应重复延期: %s -> %s", until1, until2)
	}
	// 伪造签名被拒
	rec = do(t, h, "GET", "/api/v1/pay/notify?pid=100001&out_trade_no="+orderResp.OrderID+"&money=18.00&trade_status=TRADE_SUCCESS&sign=deadbeef&sign_type=MD5", "", "")
	if rec.Body.String() != "fail" {
		t.Fatalf("伪造签名应 fail: %s", rec.Body)
	}
	// 订单列表含已支付
	rec = do(t, h, "GET", "/api/v1/orders", "", token)
	if !strings.Contains(rec.Body.String(), `"status":"paid"`) {
		t.Fatalf("订单列表应含 paid: %s", rec.Body)
	}
	// 到期降级
	past := time.Now().Add(-time.Hour).UTC().Format(time.RFC3339)
	if _, err := s.db.Exec(`UPDATE users SET membership_until=? WHERE id=?`, past, uid); err != nil {
		t.Fatal(err)
	}
	rec = do(t, h, "GET", "/api/v1/me", "", token)
	if !strings.Contains(rec.Body.String(), `"is_member":false`) || !strings.Contains(rec.Body.String(), `"daily_quota":5`) {
		t.Fatalf("到期应降级免费: %s", rec.Body)
	}
}

func TestAdminV11Endpoints(t *testing.T) {
	_, h := newTestServer(t)
	uid, token := register(t, h)
	_ = do(t, h, "POST", "/api/v1/sync/push",
		`{"meals":[{"id":"m1","meal_type":"lunch","items":[{"id":"i1","name":"米饭"}],"updated_at":1000}],"profile":{"nickname":"阿珍","diabetes":true,"updated_at":1000}}`, token)
	cookie := adminLogin(t, h)

	rec := doAdmin(t, h, "GET", "/admin/api/overview", "", cookie)
	body := rec.Body.String()
	for _, want := range []string{`"total_users":1`, `"diabetes_users":1`, `"trend_14d"`, `"revenue_total_cents":0`} {
		if !strings.Contains(body, want) {
			t.Fatalf("看板应含 %s: %s", want, body)
		}
	}
	// 用户搜索昵称 + 详情
	rec = doAdmin(t, h, "GET", "/admin/api/users?q="+url.QueryEscape("阿珍"), "", cookie)
	if !strings.Contains(rec.Body.String(), uid) {
		t.Fatalf("按昵称搜索应命中: %s", rec.Body)
	}
	rec = doAdmin(t, h, "GET", "/admin/api/users/"+uid, "", cookie)
	if !strings.Contains(rec.Body.String(), "米饭") || !strings.Contains(rec.Body.String(), "阿珍") {
		t.Fatalf("用户详情应含餐食与昵称: %s", rec.Body)
	}
	// 食物库增删改
	rec = doAdmin(t, h, "POST", "/admin/api/foods", `{"name":"白糖","kcal":387,"protein":0,"carb":99.9,"fat":0,"gi":65,"note":"高GI"}`, cookie)
	if rec.Code != 200 {
		t.Fatalf("新增食物应 200: %s", rec.Body)
	}
	var foodResp struct {
		ID int64 `json:"id"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &foodResp)
	rec = doAdmin(t, h, "PUT", fmt.Sprintf("/admin/api/foods/%d", foodResp.ID),
		`{"name":"白糖","kcal":387,"protein":0,"carb":99.9,"fat":0,"gi":64,"note":""}`, cookie)
	if rec.Code != 200 {
		t.Fatalf("修改食物应 200: %s", rec.Body)
	}
	rec = doAdmin(t, h, "DELETE", fmt.Sprintf("/admin/api/foods/%d", foodResp.ID), "", cookie)
	if rec.Code != 200 {
		t.Fatalf("删除食物应 200: %s", rec.Body)
	}
	// 商品改价 + 订单页 + 系统页
	rec = doAdmin(t, h, "POST", "/admin/api/products",
		`{"id":"member_month","name":"会员月卡","price_cents":1800,"membership_days":30,"credits":0,"enabled":true,"sort":1}`, cookie)
	if rec.Code != 200 {
		t.Fatalf("商品保存应 200: %s", rec.Body)
	}
	if rec := doAdmin(t, h, "GET", "/admin/api/orders", "", cookie); rec.Code != 200 {
		t.Fatalf("订单页应 200: %s", rec.Body)
	}
	rec = doAdmin(t, h, "GET", "/admin/api/system", "", cookie)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"db_ok":true`) ||
		!strings.Contains(rec.Body.String(), `"ai_gateway":false`) {
		t.Fatalf("系统页异常: %s", rec.Body)
	}
	// 重置令牌：旧令牌作废
	rec = doAdmin(t, h, "POST", "/admin/api/users/"+uid+"/reset-token", "", cookie)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"token"`) {
		t.Fatalf("重置令牌应 200: %s", rec.Body)
	}
	if rec := do(t, h, "GET", "/api/v1/me", "", token); rec.Code != 401 {
		t.Fatalf("旧令牌应作废 401，得到 %d", rec.Code)
	}
	// 落地页含下载链接与功能
	rec = do(t, h, "GET", "/", "", "")
	for _, want := range []string{"拍卡记", "/downloads/SnapCal-Android-1.1.3.apk",
		"/downloads/SnapCal-Windows-1.1.3-Setup.exe", "TestFlight", "糖尿病", "/privacy"} {
		if !strings.Contains(rec.Body.String(), want) {
			t.Fatalf("落地页应含 %s", want)
		}
	}
}
