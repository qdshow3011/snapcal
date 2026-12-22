package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/bcrypt"
)

const fakeResult = `{"items":[{"name":"米饭","portion_grams":150,"calories":195,"protein":4,"carbs":43,"fat":0.5,"confidence":0.9}],"total_calories":195,"total_protein":4,"total_carbs":43,"total_fat":0.5,"confidence":0.9,"health_tip":"适量主食","note":""}`

func newTestServer(t *testing.T) (*server, http.Handler) {
	t.Helper()
	db, err := openDB(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	hash, _ := bcrypt.GenerateFromPassword([]byte("test-admin-pass"), bcrypt.MinCost)
	s := &server{
		db:           db,
		adminUser:    "admin",
		adminHash:    hash,
		sessionKey:   []byte("test-secret"),
		limiter:      newRateLimiter(),
		loginLimiter: newRateLimiter(),
		now:          time.Now,
		upstream: func(ctx context.Context, provider, model, prompt, img, mime string) (string, int, int, error) {
			return fakeResult, 1000, 200, nil
		},
	}
	return s, s.routes()
}

func do(t *testing.T, h http.Handler, method, path, body, token string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func register(t *testing.T, h http.Handler) (string, string) {
	t.Helper()
	rec := do(t, h, "POST", "/api/v1/register", `{"platform":"ios","app_version":"1.0.0"}`, "")
	if rec.Code != 200 {
		t.Fatalf("register 状态 %d: %s", rec.Code, rec.Body)
	}
	var resp struct {
		UserID         string `json:"user_id"`
		Token          string `json:"token"`
		DailyQuota     int    `json:"daily_quota"`
		RemainingToday int    `json:"remaining_today"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.UserID == "" || resp.Token == "" || resp.DailyQuota != 30 || resp.RemainingToday != 30 {
		t.Fatalf("register 响应异常: %+v", resp)
	}
	return resp.UserID, resp.Token
}

func errCode(t *testing.T, rec *httptest.ResponseRecorder) string {
	t.Helper()
	var resp struct {
		Error struct {
			Code string `json:"code"`
		} `json:"error"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &resp)
	return resp.Error.Code
}

const analyzeBody = `{"image_base64":"aGVsbG8=","mime_type":"image/jpeg","meal_type":"lunch","meal_type_label":"午餐","note":"少油"}`

func TestRegisterAndAuth(t *testing.T) {
	_, h := newTestServer(t)
	_, token := register(t, h)

	// 无 token / 坏 token 被拒
	rec := do(t, h, "POST", "/api/v1/analyze", analyzeBody, "")
	if rec.Code != 401 || errCode(t, rec) != "unauthorized" {
		t.Fatalf("无 token 应 401 unauthorized，得到 %d %s", rec.Code, rec.Body)
	}
	rec = do(t, h, "POST", "/api/v1/analyze", analyzeBody, "bad-token")
	if rec.Code != 401 {
		t.Fatalf("坏 token 应 401，得到 %d", rec.Code)
	}
	// 正常识别
	rec = do(t, h, "POST", "/api/v1/analyze", analyzeBody, token)
	if rec.Code != 200 {
		t.Fatalf("analyze 状态 %d: %s", rec.Code, rec.Body)
	}
	var result analysisResult
	if err := json.Unmarshal(rec.Body.Bytes(), &result); err != nil {
		t.Fatal(err)
	}
	if len(result.Items) != 1 || result.Items[0].Name != "米饭" || result.TotalCalories != 195 {
		t.Fatalf("analyze 结果异常: %+v", result)
	}
	if got := rec.Header().Get("X-Quota-Remaining"); got != "29" {
		t.Fatalf("X-Quota-Remaining 应为 29，得到 %s", got)
	}
}

func TestQuotaExhaustion(t *testing.T) {
	s, h := newTestServer(t)
	uid, token := register(t, h)
	// 单人配额改成 2
	if _, err := s.db.Exec(`UPDATE users SET daily_quota=2 WHERE id=?`, uid); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		rec := do(t, h, "POST", "/api/v1/analyze", analyzeBody, token)
		if rec.Code != 200 {
			t.Fatalf("第 %d 次应成功，得到 %d %s", i+1, rec.Code, rec.Body)
		}
	}
	rec := do(t, h, "POST", "/api/v1/analyze", analyzeBody, token)
	if rec.Code != 429 || errCode(t, rec) != "quota_exceeded" {
		t.Fatalf("超配额应 429 quota_exceeded，得到 %d %s", rec.Code, rec.Body)
	}
	// config 反映剩余 0
	rec = do(t, h, "GET", "/api/v1/config", "", token)
	var cfg struct {
		RemainingToday *int `json:"remaining_today"`
		DailyFreeQuota int  `json:"daily_free_quota"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &cfg)
	if cfg.RemainingToday == nil || *cfg.RemainingToday != 0 || cfg.DailyFreeQuota != 30 {
		t.Fatalf("config 异常: %s", rec.Body)
	}
}

func TestUpstreamFailureStillCounts(t *testing.T) {
	s, h := newTestServer(t)
	_, token := register(t, h)
	s.upstream = func(ctx context.Context, provider, model, prompt, img, mime string) (string, int, int, error) {
		return "", 500, 0, errors.New("上游挂了")
	}
	rec := do(t, h, "POST", "/api/v1/analyze", analyzeBody, token)
	if rec.Code != 502 || errCode(t, rec) != "upstream_error" {
		t.Fatalf("上游失败应 502 upstream_error，得到 %d %s", rec.Code, rec.Body)
	}
	if got := rec.Header().Get("X-Quota-Remaining"); got != "29" {
		t.Fatalf("上游失败也应计数，剩余应 29，得到 %s", got)
	}
	// 无 Key 不计数
	s.upstream = func(ctx context.Context, provider, model, prompt, img, mime string) (string, int, int, error) {
		return "", 0, 0, fmt.Errorf("%w（GEMINI_API_KEY）", errNoUpstreamKey)
	}
	rec = do(t, h, "POST", "/api/v1/analyze", analyzeBody, token)
	if rec.Code != 502 || !strings.Contains(rec.Body.String(), "未配置") {
		t.Fatalf("无 Key 应 502 并说明未配置，得到 %d %s", rec.Code, rec.Body)
	}
	if got := rec.Header().Get("X-Quota-Remaining"); got != "29" {
		t.Fatalf("无 Key 不应计数，剩余应仍 29，得到 %s", got)
	}
}

func TestDisabledAndRateLimit(t *testing.T) {
	s, h := newTestServer(t)
	uid, token := register(t, h)
	if _, err := s.db.Exec(`UPDATE users SET is_disabled=1 WHERE id=?`, uid); err != nil {
		t.Fatal(err)
	}
	rec := do(t, h, "POST", "/api/v1/analyze", analyzeBody, token)
	if rec.Code != 403 || errCode(t, rec) != "disabled" {
		t.Fatalf("封禁应 403 disabled，得到 %d %s", rec.Code, rec.Body)
	}
	if _, err := s.db.Exec(`UPDATE users SET is_disabled=0 WHERE id=?`, uid); err != nil {
		t.Fatal(err)
	}
	// 限流改成每分钟 2 次
	if _, err := s.db.Exec(`UPDATE app_config SET value='2' WHERE key='rate_limit_per_minute'`); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		if rec := do(t, h, "POST", "/api/v1/analyze", analyzeBody, token); rec.Code != 200 {
			t.Fatalf("限流内第 %d 次应成功，得到 %d", i+1, rec.Code)
		}
	}
	rec = do(t, h, "POST", "/api/v1/analyze", analyzeBody, token)
	if rec.Code != 429 || errCode(t, rec) != "rate_limited" {
		t.Fatalf("超限流应 429 rate_limited，得到 %d %s", rec.Code, rec.Body)
	}
}

func TestConfigFeedbackRefine(t *testing.T) {
	_, h := newTestServer(t)
	_, token := register(t, h)

	// 无 token config：remaining 为 null
	rec := do(t, h, "GET", "/api/v1/config", "", "")
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"remaining_today":null`) {
		t.Fatalf("公开 config 异常: %d %s", rec.Code, rec.Body)
	}
	// feedback
	rec = do(t, h, "POST", "/api/v1/feedback", `{"content":"识别挺准","app_version":"1.0.0"}`, token)
	if rec.Code != 200 {
		t.Fatalf("feedback 状态 %d: %s", rec.Code, rec.Body)
	}
	rec = do(t, h, "POST", "/api/v1/feedback", `{"content":""}`, token)
	if rec.Code != 400 || errCode(t, rec) != "bad_request" {
		t.Fatalf("空反馈应 400，得到 %d", rec.Code)
	}
	// refine
	refineBody := `{"previous":` + fakeResult + `,"instruction":"米饭减半","meal_type":"lunch","meal_type_label":"午餐","note":""}`
	rec = do(t, h, "POST", "/api/v1/refine", refineBody, token)
	if rec.Code != 200 {
		t.Fatalf("refine 状态 %d: %s", rec.Code, rec.Body)
	}
	// 输入限长
	longNote := `{"image_base64":"aGVsbG8=","note":"` + strings.Repeat("长", 501) + `"}`
	rec = do(t, h, "POST", "/api/v1/analyze", longNote, token)
	if rec.Code != 400 || errCode(t, rec) != "bad_request" {
		t.Fatalf("note 超长应 400，得到 %d", rec.Code)
	}
}

func TestMaintenanceAndVersion(t *testing.T) {
	s, h := newTestServer(t)
	_, token := register(t, h)
	if _, err := s.db.Exec(`UPDATE app_config SET value='true' WHERE key='maintenance_mode'`); err != nil {
		t.Fatal(err)
	}
	rec := do(t, h, "POST", "/api/v1/analyze", analyzeBody, token)
	if rec.Code != 503 || errCode(t, rec) != "maintenance" {
		t.Fatalf("维护模式应 503 maintenance，得到 %d %s", rec.Code, rec.Body)
	}
	if _, err := s.db.Exec(`UPDATE app_config SET value='false' WHERE key='maintenance_mode'`); err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.Exec(`UPDATE app_config SET value='2.0.0' WHERE key='min_app_version'`); err != nil {
		t.Fatal(err)
	}
	oldBody := `{"image_base64":"aGVsbG8=","app_version":"1.0.0"}`
	rec = do(t, h, "POST", "/api/v1/analyze", oldBody, token)
	if errCode(t, rec) != "version_too_old" {
		t.Fatalf("旧版本应 version_too_old，得到 %d %s", rec.Code, rec.Body)
	}
}

func adminLogin(t *testing.T, h http.Handler) *http.Cookie {
	t.Helper()
	rec := do(t, h, "POST", "/admin/api/login", `{"username":"admin","password":"test-admin-pass"}`, "")
	if rec.Code != 200 {
		t.Fatalf("admin 登录状态 %d: %s", rec.Code, rec.Body)
	}
	for _, c := range rec.Result().Cookies() {
		if c.Name == sessionCookie {
			if !c.HttpOnly || !c.Secure {
				t.Fatalf("会话 Cookie 应 HttpOnly+Secure: %+v", c)
			}
			return c
		}
	}
	t.Fatal("登录未返回会话 Cookie")
	return nil
}

func doAdmin(t *testing.T, h http.Handler, method, path, body string, cookie *http.Cookie) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	if cookie != nil {
		req.AddCookie(cookie)
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func TestAdminFlow(t *testing.T) {
	_, h := newTestServer(t)
	uid, token := register(t, h)
	_ = do(t, h, "POST", "/api/v1/analyze", analyzeBody, token)
	_ = do(t, h, "POST", "/api/v1/feedback", `{"content":"希望支持晚餐提醒","app_version":"1.0.0"}`, token)

	// 未登录访问后台 API 被拒；错密码被拒
	if rec := doAdmin(t, h, "GET", "/admin/api/overview", "", nil); rec.Code != 401 {
		t.Fatalf("未登录 overview 应 401，得到 %d", rec.Code)
	}
	if rec := do(t, h, "POST", "/admin/api/login", `{"username":"admin","password":"wrong"}`, ""); rec.Code != 401 {
		t.Fatalf("错密码应 401，得到 %d", rec.Code)
	}

	cookie := adminLogin(t, h)

	rec := doAdmin(t, h, "GET", "/admin/api/overview", "", cookie)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"calls":1`) {
		t.Fatalf("overview 异常: %d %s", rec.Code, rec.Body)
	}
	rec = doAdmin(t, h, "GET", "/admin/api/users", "", cookie)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), uid) {
		t.Fatalf("users 异常: %d %s", rec.Code, rec.Body)
	}
	// 改配置立即生效
	rec = doAdmin(t, h, "PUT", "/admin/api/config", `{"daily_free_quota":"5","announcement":"内测中"}`, cookie)
	if rec.Code != 200 {
		t.Fatalf("改配置状态 %d: %s", rec.Code, rec.Body)
	}
	rec = do(t, h, "GET", "/api/v1/config", "", "")
	if !strings.Contains(rec.Body.String(), `"daily_free_quota":5`) ||
		!strings.Contains(rec.Body.String(), "内测中") {
		t.Fatalf("配置未生效: %s", rec.Body)
	}
	// 封禁后识别被拒，解封恢复
	rec = doAdmin(t, h, "POST", "/admin/api/users/"+uid+"/disable", "", cookie)
	if rec.Code != 200 {
		t.Fatalf("封禁状态 %d", rec.Code)
	}
	if rec := do(t, h, "POST", "/api/v1/analyze", analyzeBody, token); errCode(t, rec) != "disabled" {
		t.Fatalf("封禁后应 disabled，得到 %s", rec.Body)
	}
	rec = doAdmin(t, h, "POST", "/admin/api/users/"+uid+"/enable", "", cookie)
	if rec.Code != 200 {
		t.Fatalf("解封状态 %d", rec.Code)
	}
	// 改单人配额
	rec = doAdmin(t, h, "POST", "/admin/api/users/"+uid+"/quota", `{"daily_quota":7}`, cookie)
	if rec.Code != 200 {
		t.Fatalf("改配额状态 %d: %s", rec.Code, rec.Body)
	}
	// 用量 / 反馈 / 审计
	if rec := doAdmin(t, h, "GET", "/admin/api/usage", "", cookie); rec.Code != 200 ||
		!strings.Contains(rec.Body.String(), "gemini-2.5-flash") {
		t.Fatalf("usage 异常: %d %s", rec.Code, rec.Body)
	}
	rec = doAdmin(t, h, "GET", "/admin/api/feedback", "", cookie)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "晚餐提醒") {
		t.Fatalf("feedback 列表异常: %d %s", rec.Code, rec.Body)
	}
	if rec := doAdmin(t, h, "POST", "/admin/api/feedback/1/done", "", cookie); rec.Code != 200 {
		t.Fatalf("feedback done 状态 %d", rec.Code)
	}
	rec = doAdmin(t, h, "GET", "/admin/api/audit", "", cookie)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "config_update") ||
		!strings.Contains(rec.Body.String(), "user_disable") {
		t.Fatalf("audit 异常: %d %s", rec.Code, rec.Body)
	}
}

func TestPages(t *testing.T) {
	_, h := newTestServer(t)
	for path, want := range map[string]string{
		"/healthz": "ok",
		"/":        "拍卡记 SnapCal",
		"/privacy": "czk@workbao.net",
		"/admin":   "管理后台",
	} {
		rec := do(t, h, "GET", path, "", "")
		if rec.Code != 200 || !strings.Contains(rec.Body.String(), want) {
			t.Fatalf("GET %s 应 200 且含 %q，得到 %d", path, want, rec.Code)
		}
	}
}

func TestNormalizeAnalysis(t *testing.T) {
	res, err := normalizeAnalysis("```json\n" + fakeResult + "\n```")
	if err != nil || res.TotalCalories != 195 {
		t.Fatalf("围栏 JSON 解析失败: %v %+v", err, res)
	}
	if _, err := normalizeAnalysis(`{"items":[]}`); err == nil {
		t.Fatal("空 items 且无合计应报错")
	}
	res, err = normalizeAnalysis(`{"total_calories":500,"total_protein":30,"confidence":80}`)
	if err != nil || len(res.Items) != 1 || res.Confidence != 0.8 {
		t.Fatalf("合计兜底异常: %v %+v", err, res)
	}
}
