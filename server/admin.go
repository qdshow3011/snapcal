package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"golang.org/x/crypto/bcrypt"
)

const sessionCookie = "snapcal_admin_session"
const sessionTTL = 12 * time.Hour

func (s *server) signSession(username string, exp time.Time) string {
	payload := username + "|" + strconv.FormatInt(exp.Unix(), 10)
	mac := hmac.New(sha256.New, s.sessionKey)
	mac.Write([]byte(payload))
	sig := base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
	return base64.RawURLEncoding.EncodeToString([]byte(payload)) + "." + sig
}

func (s *server) verifySession(value string) (string, bool) {
	parts := strings.SplitN(value, ".", 2)
	if len(parts) != 2 {
		return "", false
	}
	payloadBytes, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		return "", false
	}
	mac := hmac.New(sha256.New, s.sessionKey)
	mac.Write(payloadBytes)
	expected := base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
	if !hmac.Equal([]byte(expected), []byte(parts[1])) {
		return "", false
	}
	fields := strings.SplitN(string(payloadBytes), "|", 2)
	if len(fields) != 2 {
		return "", false
	}
	exp, err := strconv.ParseInt(fields[1], 10, 64)
	if err != nil || s.now().Unix() > exp {
		return "", false
	}
	return fields[0], true
}

func (s *server) adminAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		cookie, err := r.Cookie(sessionCookie)
		if err != nil {
			writeError(w, http.StatusUnauthorized, "unauthorized", "请先登录")
			return
		}
		if _, ok := s.verifySession(cookie.Value); !ok {
			writeError(w, http.StatusUnauthorized, "unauthorized", "会话已过期，请重新登录")
			return
		}
		next(w, r)
	}
}

func clientIP(r *http.Request) string {
	if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
		return strings.TrimSpace(strings.Split(xff, ",")[0])
	}
	host := r.RemoteAddr
	if i := strings.LastIndex(host, ":"); i > 0 {
		host = host[:i]
	}
	return host
}

func (s *server) handleAdminLogin(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if !decodeBody(w, r, &req) {
		return
	}
	key := clientIP(r) + "|" + req.Username
	// 10 分钟内失败 5 次后锁定。
	if s.loginLimiter.count(key, 10*time.Minute, s.now()) >= 5 {
		writeError(w, http.StatusTooManyRequests, "rate_limited", "登录失败次数过多，请 10 分钟后再试")
		return
	}
	ok := len(s.adminHash) > 0 &&
		hmac.Equal([]byte(req.Username), []byte(s.adminUser)) &&
		bcrypt.CompareHashAndPassword(s.adminHash, []byte(req.Password)) == nil
	if !ok {
		s.loginLimiter.allow(key, 1000, 10*time.Minute, s.now())
		s.audit(req.Username, "login_failed", clientIP(r), "")
		writeError(w, http.StatusUnauthorized, "unauthorized", "用户名或密码不正确")
		return
	}
	exp := s.now().Add(sessionTTL)
	http.SetCookie(w, &http.Cookie{
		Name:     sessionCookie,
		Value:    s.signSession(req.Username, exp),
		Path:     "/admin",
		Expires:  exp,
		HttpOnly: true,
		Secure:   true,
		SameSite: http.SameSiteLaxMode,
	})
	s.audit(req.Username, "login", clientIP(r), "")
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "username": req.Username})
}

func (s *server) handleAdminLogout(w http.ResponseWriter, r *http.Request) {
	http.SetCookie(w, &http.Cookie{
		Name: sessionCookie, Value: "", Path: "/admin",
		Expires: time.Unix(0, 0), MaxAge: -1,
		HttpOnly: true, Secure: true, SameSite: http.SameSiteLaxMode,
	})
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

// ---- 统计 ----

type periodStats struct {
	Calls       int     `json:"calls"`
	Success     int     `json:"success"`
	SuccessRate float64 `json:"success_rate"`
	CostUSD     float64 `json:"cost_usd"`
	ActiveUsers int     `json:"active_users"`
	NewUsers    int     `json:"new_users"`
}

func (s *server) statsSince(since time.Time) periodStats {
	var st periodStats
	sinceStr := since.UTC().Format(time.RFC3339)
	_ = s.db.QueryRow(
		`SELECT COUNT(*), COALESCE(SUM(status='success'),0), COALESCE(SUM(est_cost_usd),0), COUNT(DISTINCT user_id)
		 FROM usage_events WHERE counted=1 AND created_at>=?`, sinceStr).
		Scan(&st.Calls, &st.Success, &st.CostUSD, &st.ActiveUsers)
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM users WHERE created_at>=?`, sinceStr).Scan(&st.NewUsers)
	if st.Calls > 0 {
		st.SuccessRate = float64(st.Success) / float64(st.Calls)
	}
	st.CostUSD = roundTo(st.CostUSD, 4)
	return st
}

func (s *server) handleAdminOverview(w http.ResponseWriter, r *http.Request) {
	today := s.dayStartUTC()
	var totalUsers int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&totalUsers)
	writeJSON(w, http.StatusOK, map[string]any{
		"today":       s.statsSince(today),
		"last_7_days": s.statsSince(today.AddDate(0, 0, -6)),
		"total_users": totalUsers,
	})
}

func (s *server) handleAdminUsers(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	page, _ := strconv.Atoi(r.URL.Query().Get("page"))
	if page < 1 {
		page = 1
	}
	const pageSize = 20
	where := ""
	args := []any{}
	if q != "" {
		where = "WHERE u.id LIKE ? OR u.platform LIKE ? OR u.nickname LIKE ?"
		args = append(args, "%"+q+"%", "%"+q+"%", "%"+q+"%")
	}
	var total int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM users u `+where, args...).Scan(&total)

	todayStr := s.dayStartUTC().Format(time.RFC3339)
	query := fmt.Sprintf(`
		SELECT u.id,u.platform,u.app_version,u.is_disabled,u.daily_quota,u.created_at,u.last_seen_at,u.nickname,u.membership_until,u.credits,
		  COALESCE((SELECT COUNT(*) FROM usage_events e WHERE e.user_id=u.id AND e.counted=1 AND e.created_at>=?),0),
		  COALESCE((SELECT COUNT(*) FROM usage_events e WHERE e.user_id=u.id AND e.counted=1),0),
		  COALESCE((SELECT SUM(est_cost_usd) FROM usage_events e WHERE e.user_id=u.id),0)
		FROM users u %s ORDER BY u.created_at DESC LIMIT ? OFFSET ?`, where)
	queryArgs := append([]any{todayStr}, args...)
	queryArgs = append(queryArgs, pageSize, (page-1)*pageSize)
	rows, err := s.db.Query(query, queryArgs...)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "查询失败")
		return
	}
	defer rows.Close()
	users := []map[string]any{}
	for rows.Next() {
		var id, platform, appVersion, createdAt, lastSeen, nickname, membershipUntil string
		var disabled, todayUsed, totalCalls, credits int
		var quota sql.NullInt64
		var cost float64
		if rows.Scan(&id, &platform, &appVersion, &disabled, &quota, &createdAt, &lastSeen,
			&nickname, &membershipUntil, &credits, &todayUsed, &totalCalls, &cost) != nil {
			continue
		}
		var quotaVal any
		if quota.Valid {
			quotaVal = quota.Int64
		}
		users = append(users, map[string]any{
			"id": id, "nickname": nickname, "platform": platform, "app_version": appVersion,
			"membership_until": membershipUntil, "credits": credits,
			"is_disabled": disabled != 0, "daily_quota": quotaVal,
			"created_at": createdAt, "last_seen_at": lastSeen,
			"today_used": todayUsed, "total_calls": totalCalls,
			"total_cost_usd": roundTo(cost, 4),
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"users": users, "total": total, "page": page, "page_size": pageSize,
	})
}

func (s *server) setUserDisabled(w http.ResponseWriter, r *http.Request, disabled bool) {
	id := r.PathValue("id")
	res, err := s.db.Exec(`UPDATE users SET is_disabled=? WHERE id=?`, boolToInt(disabled), id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "操作失败")
		return
	}
	if n, _ := res.RowsAffected(); n == 0 {
		writeError(w, http.StatusNotFound, "bad_request", "用户不存在")
		return
	}
	action := "user_enable"
	if disabled {
		action = "user_disable"
	}
	s.audit(s.adminUser, action, id, "")
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func boolToInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

func (s *server) handleAdminUserDisable(w http.ResponseWriter, r *http.Request) {
	s.setUserDisabled(w, r, true)
}

func (s *server) handleAdminUserEnable(w http.ResponseWriter, r *http.Request) {
	s.setUserDisabled(w, r, false)
}

func (s *server) handleAdminUserQuota(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var req struct {
		DailyQuota *int `json:"daily_quota"`
	}
	if !decodeBody(w, r, &req) {
		return
	}
	var res sql.Result
	var err error
	detail := "null（恢复全局）"
	if req.DailyQuota == nil {
		res, err = s.db.Exec(`UPDATE users SET daily_quota=NULL WHERE id=?`, id)
	} else {
		if *req.DailyQuota < 0 || *req.DailyQuota > 100000 {
			writeError(w, http.StatusBadRequest, "bad_request", "配额须在 0–100000 之间")
			return
		}
		res, err = s.db.Exec(`UPDATE users SET daily_quota=? WHERE id=?`, *req.DailyQuota, id)
		detail = strconv.Itoa(*req.DailyQuota)
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "操作失败")
		return
	}
	if n, _ := res.RowsAffected(); n == 0 {
		writeError(w, http.StatusNotFound, "bad_request", "用户不存在")
		return
	}
	s.audit(s.adminUser, "user_quota", id, detail)
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *server) handleAdminUsage(w http.ResponseWriter, r *http.Request) {
	today := s.dayStartUTC()

	// 近 14 天按日（北京时间日界：created_at 为 UTC，+8 小时后取日期）。
	daily := []map[string]any{}
	rows, err := s.db.Query(`
		SELECT date(created_at,'+8 hours') AS d, COUNT(*),
		       COALESCE(SUM(status='success'),0), COALESCE(SUM(est_cost_usd),0)
		FROM usage_events WHERE counted=1 AND created_at>=?
		GROUP BY d ORDER BY d`, today.AddDate(0, 0, -13).Format(time.RFC3339))
	if err == nil {
		defer rows.Close()
		for rows.Next() {
			var d string
			var calls, success int
			var cost float64
			if rows.Scan(&d, &calls, &success, &cost) == nil {
				daily = append(daily, map[string]any{
					"date": d, "calls": calls, "success": success, "cost_usd": roundTo(cost, 4),
				})
			}
		}
	}

	byModel := []map[string]any{}
	rows2, err := s.db.Query(`
		SELECT model, COUNT(*), COALESCE(SUM(status='success'),0),
		       COALESCE(SUM(input_tokens),0), COALESCE(SUM(output_tokens),0), COALESCE(SUM(est_cost_usd),0)
		FROM usage_events WHERE counted=1 AND created_at>=?
		GROUP BY model ORDER BY COUNT(*) DESC`, today.AddDate(0, 0, -6).Format(time.RFC3339))
	if err == nil {
		defer rows2.Close()
		for rows2.Next() {
			var model string
			var calls, success, inTok, outTok int
			var cost float64
			if rows2.Scan(&model, &calls, &success, &inTok, &outTok, &cost) == nil {
				byModel = append(byModel, map[string]any{
					"model": model, "calls": calls, "success": success,
					"input_tokens": inTok, "output_tokens": outTok, "cost_usd": roundTo(cost, 4),
				})
			}
		}
	}

	errDist := []map[string]any{}
	rows3, err := s.db.Query(`
		SELECT error_code, COUNT(*) FROM usage_events
		WHERE status='failed' AND error_code<>'' AND created_at>=?
		GROUP BY error_code ORDER BY COUNT(*) DESC`, today.AddDate(0, 0, -6).Format(time.RFC3339))
	if err == nil {
		defer rows3.Close()
		for rows3.Next() {
			var code string
			var n int
			if rows3.Scan(&code, &n) == nil {
				errDist = append(errDist, map[string]any{"error_code": code, "count": n})
			}
		}
	}

	recentFailures := []map[string]any{}
	rows4, err := s.db.Query(`
		SELECT user_id,model,mode,error_code,latency_ms,created_at FROM usage_events
		WHERE status='failed' ORDER BY id DESC LIMIT 20`)
	if err == nil {
		defer rows4.Close()
		for rows4.Next() {
			var uid, model, mode, code, created string
			var latency int64
			if rows4.Scan(&uid, &model, &mode, &code, &latency, &created) == nil {
				recentFailures = append(recentFailures, map[string]any{
					"user_id": uid, "model": model, "mode": mode,
					"error_code": code, "latency_ms": latency, "created_at": created,
				})
			}
		}
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"daily": daily, "by_model": byModel,
		"error_distribution": errDist, "recent_failures": recentFailures,
	})
}

var editableConfigKeys = map[string]bool{
	"vision_provider": true, "vision_model": true, "daily_free_quota": true,
	"rate_limit_per_minute": true, "maintenance_mode": true,
	"min_app_version": true, "announcement": true, "model_prices": true,
	"feature_diabetes": true, "feature_glucose": true, "feature_weekly_report": true,
	"billing_enabled": true, "member_daily_quota": true, "vision_temperature": true,
	"kepay_type": true, "landing_headline": true, "landing_subheadline": true,
	"landing_ios_note": true, "landing_android_url": true, "landing_windows_url": true,
}

func (s *server) handleAdminConfigGet(w http.ResponseWriter, r *http.Request) {
	cfg := s.loadConfig()
	writeJSON(w, http.StatusOK, map[string]any{"config": cfg.Raw})
}

func (s *server) handleAdminConfigPut(w http.ResponseWriter, r *http.Request) {
	var req map[string]any
	if !decodeBody(w, r, &req) {
		return
	}
	updates := map[string]string{}
	for k, v := range req {
		if !editableConfigKeys[k] {
			writeError(w, http.StatusBadRequest, "bad_request", "未知配置项："+k)
			return
		}
		switch val := v.(type) {
		case string:
			updates[k] = val
		case float64:
			updates[k] = strconv.FormatInt(int64(val), 10)
		case bool:
			updates[k] = strconv.FormatBool(val)
		case map[string]any:
			b, err := json.Marshal(val)
			if err != nil {
				writeError(w, http.StatusBadRequest, "bad_request", "配置值格式不正确："+k)
				return
			}
			updates[k] = string(b)
		default:
			writeError(w, http.StatusBadRequest, "bad_request", "配置值格式不正确："+k)
			return
		}
	}
	// 校验关键项。
	if v, ok := updates["vision_provider"]; ok && v != "ad3011-gateway" {
		writeError(w, http.StatusBadRequest, "bad_request", "vision_provider 固定为 ad3011-gateway（识别统一走 ad3011 网关）")
		return
	}
	for _, k := range []string{"daily_free_quota", "rate_limit_per_minute", "member_daily_quota"} {
		if v, ok := updates[k]; ok {
			if n, err := strconv.Atoi(v); err != nil || n < 0 || n > 100000 {
				writeError(w, http.StatusBadRequest, "bad_request", k+" 须为 0–100000 的整数")
				return
			}
		}
	}
	if v, ok := updates["vision_temperature"]; ok {
		if f, err := strconv.ParseFloat(v, 64); err != nil || f < 0 || f > 2 {
			writeError(w, http.StatusBadRequest, "bad_request", "vision_temperature 须在 0–2 之间")
			return
		}
	}
	if v, ok := updates["kepay_type"]; ok && v != "alipay" && v != "wxpay" {
		writeError(w, http.StatusBadRequest, "bad_request", "kepay_type 只能是 alipay 或 wxpay")
		return
	}
	if v, ok := updates["model_prices"]; ok {
		var prices map[string]modelPrice
		if json.Unmarshal([]byte(v), &prices) != nil {
			writeError(w, http.StatusBadRequest, "bad_request", "model_prices 不是有效的价格 JSON")
			return
		}
	}
	now := s.now().UTC().Format(time.RFC3339)
	for k, v := range updates {
		if _, err := s.db.Exec(
			`INSERT INTO app_config(key,value,updated_at,updated_by) VALUES(?,?,?,?)
			 ON CONFLICT(key) DO UPDATE SET value=excluded.value,updated_at=excluded.updated_at,updated_by=excluded.updated_by`,
			k, v, now, s.adminUser); err != nil {
			writeError(w, http.StatusInternalServerError, "upstream_error", "保存配置失败")
			return
		}
		s.audit(s.adminUser, "config_update", k, v)
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "config": s.loadConfig().Raw})
}

func (s *server) handleAdminFeedbackList(w http.ResponseWriter, r *http.Request) {
	rows, err := s.db.Query(`
		SELECT id,user_id,app_version,content,status,created_at FROM feedback
		ORDER BY id DESC LIMIT 100`)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "查询失败")
		return
	}
	defer rows.Close()
	list := []map[string]any{}
	for rows.Next() {
		var id int64
		var uid, appVersion, content, status, created string
		if rows.Scan(&id, &uid, &appVersion, &content, &status, &created) == nil {
			list = append(list, map[string]any{
				"id": id, "user_id": uid, "app_version": appVersion,
				"content": content, "status": status, "created_at": created,
			})
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"feedback": list})
}

func (s *server) handleAdminFeedbackDone(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	res, err := s.db.Exec(`UPDATE feedback SET status='done' WHERE id=?`, id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "操作失败")
		return
	}
	if n, _ := res.RowsAffected(); n == 0 {
		writeError(w, http.StatusNotFound, "bad_request", "反馈不存在")
		return
	}
	s.audit(s.adminUser, "feedback_done", id, "")
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *server) handleAdminAudit(w http.ResponseWriter, r *http.Request) {
	rows, err := s.db.Query(`
		SELECT id,admin,action,target,detail,created_at FROM admin_audit_log
		ORDER BY id DESC LIMIT 100`)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "查询失败")
		return
	}
	defer rows.Close()
	list := []map[string]any{}
	for rows.Next() {
		var id int64
		var admin, action, target, detail, created string
		if rows.Scan(&id, &admin, &action, &target, &detail, &created) == nil {
			list = append(list, map[string]any{
				"id": id, "admin": admin, "action": action,
				"target": target, "detail": detail, "created_at": created,
			})
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"audit": list})
}
