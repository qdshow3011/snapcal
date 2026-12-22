package main

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const (
	maxImageBase64Len = 8 << 20 // 8MB
	maxTextRunes      = 500
	maxPreviousBytes  = 64 << 10
	maxBodyBytes      = 12 << 20
)

func (s *server) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.handleHealthz)
	mux.HandleFunc("GET /{$}", s.handleLanding)
	mux.HandleFunc("GET /privacy", s.handlePrivacy)
	mux.HandleFunc("POST /api/v1/register", s.handleRegister)
	mux.HandleFunc("POST /api/v1/analyze", s.handleAnalyze)
	mux.HandleFunc("POST /api/v1/refine", s.handleRefine)
	mux.HandleFunc("GET /api/v1/config", s.handleConfig)
	mux.HandleFunc("POST /api/v1/feedback", s.handleFeedback)
	mux.HandleFunc("POST /api/v1/sync/push", s.handleSyncPush)
	mux.HandleFunc("GET /api/v1/sync/pull", s.handleSyncPull)
	mux.HandleFunc("GET /api/v1/foods", s.handleFoods)
	mux.HandleFunc("GET /api/v1/products", s.handleProducts)
	mux.HandleFunc("POST /api/v1/orders", s.handleCreateOrder)
	mux.HandleFunc("GET /api/v1/orders", s.handleMyOrders)
	mux.HandleFunc("GET /api/v1/me", s.handleMe)
	mux.HandleFunc("GET /api/v1/pay/notify", s.handlePayNotify)
	mux.HandleFunc("POST /api/v1/pay/notify", s.handlePayNotify)
	mux.HandleFunc("GET /pay/return", s.handlePayReturn)
	mux.HandleFunc("GET /admin", s.handleAdminPage)
	mux.HandleFunc("POST /admin/api/login", s.handleAdminLogin)
	mux.HandleFunc("POST /admin/api/logout", s.adminAuth(s.handleAdminLogout))
	mux.HandleFunc("GET /admin/api/overview", s.adminAuth(s.handleAdminDashboard))
	mux.HandleFunc("GET /admin/api/users", s.adminAuth(s.handleAdminUsers))
	mux.HandleFunc("POST /admin/api/users/{id}/disable", s.adminAuth(s.handleAdminUserDisable))
	mux.HandleFunc("POST /admin/api/users/{id}/enable", s.adminAuth(s.handleAdminUserEnable))
	mux.HandleFunc("POST /admin/api/users/{id}/quota", s.adminAuth(s.handleAdminUserQuota))
	mux.HandleFunc("GET /admin/api/usage", s.adminAuth(s.handleAdminUsage))
	mux.HandleFunc("GET /admin/api/config", s.adminAuth(s.handleAdminConfigGet))
	mux.HandleFunc("PUT /admin/api/config", s.adminAuth(s.handleAdminConfigPut))
	mux.HandleFunc("GET /admin/api/feedback", s.adminAuth(s.handleAdminFeedbackList))
	mux.HandleFunc("POST /admin/api/feedback/{id}/done", s.adminAuth(s.handleAdminFeedbackDone))
	mux.HandleFunc("GET /admin/api/audit", s.adminAuth(s.handleAdminAudit))
	mux.HandleFunc("GET /admin/api/users/{id}", s.adminAuth(s.handleAdminUserDetail))
	mux.HandleFunc("POST /admin/api/users/{id}/reset-token", s.adminAuth(s.handleAdminUserResetToken))
	mux.HandleFunc("GET /admin/api/foods", s.adminAuth(s.handleAdminFoodsList))
	mux.HandleFunc("POST /admin/api/foods", s.adminAuth(s.handleAdminFoodCreate))
	mux.HandleFunc("PUT /admin/api/foods/{id}", s.adminAuth(s.handleAdminFoodUpdate))
	mux.HandleFunc("DELETE /admin/api/foods/{id}", s.adminAuth(s.handleAdminFoodDelete))
	mux.HandleFunc("GET /admin/api/products", s.adminAuth(s.handleAdminProductsList))
	mux.HandleFunc("POST /admin/api/products", s.adminAuth(s.handleAdminProductUpsert))
	mux.HandleFunc("GET /admin/api/orders", s.adminAuth(s.handleAdminOrders))
	mux.HandleFunc("POST /admin/api/orders/{id}/sync", s.adminAuth(s.handleAdminOrderSync))
	mux.HandleFunc("GET /admin/api/system", s.adminAuth(s.handleAdminSystem))
	return mux
}

func writeJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(payload)
}

func writeError(w http.ResponseWriter, status int, code, message string) {
	writeJSON(w, status, map[string]any{
		"error": map[string]any{"code": code, "message": message},
	})
}

func decodeBody(w http.ResponseWriter, r *http.Request, dst any) bool {
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBodyBytes))
	if err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", "请求体过大或读取失败")
		return false
	}
	if len(body) == 0 {
		return true
	}
	if err := json.Unmarshal(body, dst); err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", "请求体不是有效的 JSON")
		return false
	}
	return true
}

func (s *server) handleHealthz(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "version": version})
}

// ---- 限流（内存滑动窗口）----

type rateLimiter struct {
	mu   sync.Mutex
	hits map[string][]time.Time
}

func newRateLimiter() *rateLimiter { return &rateLimiter{hits: map[string][]time.Time{}} }

// allow 记录一次命中并判断窗口内是否超限。
func (rl *rateLimiter) allow(key string, limit int, window time.Duration, now time.Time) bool {
	rl.mu.Lock()
	defer rl.mu.Unlock()
	cutoff := now.Add(-window)
	kept := rl.hits[key][:0]
	for _, t := range rl.hits[key] {
		if t.After(cutoff) {
			kept = append(kept, t)
		}
	}
	if len(kept) >= limit {
		rl.hits[key] = kept
		return false
	}
	rl.hits[key] = append(kept, now)
	return true
}

// count 返回窗口内已有命中数（不记录）。
func (rl *rateLimiter) count(key string, window time.Duration, now time.Time) int {
	rl.mu.Lock()
	defer rl.mu.Unlock()
	cutoff := now.Add(-window)
	n := 0
	for _, t := range rl.hits[key] {
		if t.After(cutoff) {
			n++
		}
	}
	return n
}

// ---- 鉴权 ----

func hashToken(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

func randomHex(n int) string {
	b := make([]byte, n)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func newUserID() string {
	h := randomHex(16)
	return fmt.Sprintf("%s-%s-%s-%s-%s", h[0:8], h[8:12], h[12:16], h[16:20], h[20:32])
}

// authUser 校验 Bearer token；失败时已写响应并返回 nil。
func (s *server) authUser(w http.ResponseWriter, r *http.Request) *user {
	auth := r.Header.Get("Authorization")
	token := strings.TrimSpace(strings.TrimPrefix(auth, "Bearer "))
	if token == "" || token == auth {
		writeError(w, http.StatusUnauthorized, "unauthorized", "缺少登录令牌，请重新打开 App")
		return nil
	}
	var u user
	var disabled int
	err := s.db.QueryRow(
		`SELECT id,platform,app_version,is_disabled,daily_quota,created_at,last_seen_at,nickname,membership_until,credits
		 FROM users WHERE token_hash=?`, hashToken(token)).
		Scan(&u.ID, &u.Platform, &u.AppVersion, &disabled, &u.DailyQuota, &u.CreatedAt, &u.LastSeenAt, &u.Nickname, &u.MembershipUntil, &u.Credits)
	if err == sql.ErrNoRows {
		writeError(w, http.StatusUnauthorized, "unauthorized", "登录令牌无效，请重新打开 App")
		return nil
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "服务器内部错误")
		return nil
	}
	u.Disabled = disabled != 0
	_, _ = s.db.Exec(`UPDATE users SET last_seen_at=? WHERE id=?`,
		s.now().UTC().Format(time.RFC3339), u.ID)
	return &u
}

// optionalUser 有 token 时返回用户（无效 token 视为无），不写响应。
func (s *server) optionalUser(r *http.Request) *user {
	auth := r.Header.Get("Authorization")
	token := strings.TrimSpace(strings.TrimPrefix(auth, "Bearer "))
	if token == "" || token == auth {
		return nil
	}
	var u user
	var disabled int
	err := s.db.QueryRow(
		`SELECT id,platform,app_version,is_disabled,daily_quota,created_at,last_seen_at,nickname,membership_until,credits
		 FROM users WHERE token_hash=?`, hashToken(token)).
		Scan(&u.ID, &u.Platform, &u.AppVersion, &disabled, &u.DailyQuota, &u.CreatedAt, &u.LastSeenAt, &u.Nickname, &u.MembershipUntil, &u.Credits)
	if err != nil {
		return nil
	}
	u.Disabled = disabled != 0
	return &u
}

// versionTooOld 比较语义版本（x.y.z），current < min 返回 true；任一为空返回 false。
func versionTooOld(current, min string) bool {
	if current == "" || min == "" {
		return false
	}
	parse := func(v string) []int {
		v = strings.TrimPrefix(strings.TrimSpace(v), "v")
		if i := strings.IndexAny(v, "+-"); i >= 0 {
			v = v[:i]
		}
		parts := strings.Split(v, ".")
		out := make([]int, 3)
		for i := 0; i < len(parts) && i < 3; i++ {
			out[i], _ = strconv.Atoi(parts[i])
		}
		return out
	}
	c, m := parse(current), parse(min)
	for i := 0; i < 3; i++ {
		if c[i] != m[i] {
			return c[i] < m[i]
		}
	}
	return false
}

// ---- 客户端 API ----

func (s *server) handleRegister(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Platform   string `json:"platform"`
		AppVersion string `json:"app_version"`
	}
	if !decodeBody(w, r, &req) {
		return
	}
	platform := truncateRunes(strings.TrimSpace(req.Platform), 32)
	appVersion := truncateRunes(strings.TrimSpace(req.AppVersion), 32)
	id := newUserID()
	token := randomHex(32)
	now := s.now().UTC().Format(time.RFC3339)
	if _, err := s.db.Exec(
		`INSERT INTO users(id,token_hash,platform,app_version,created_at,last_seen_at) VALUES(?,?,?,?,?,?)`,
		id, hashToken(token), platform, appVersion, now, now); err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "注册失败，请重试")
		return
	}
	cfg := s.loadConfig()
	writeJSON(w, http.StatusOK, map[string]any{
		"user_id":         id,
		"token":           token,
		"daily_quota":     cfg.DailyFreeQuota,
		"remaining_today": cfg.DailyFreeQuota,
	})
}

func (s *server) handleConfig(w http.ResponseWriter, r *http.Request) {
	cfg := s.loadConfig()
	u := s.optionalUser(r)
	resp := map[string]any{
		"announcement":     cfg.Announcement,
		"min_version":      cfg.MinAppVersion,
		"min_app_version":  cfg.MinAppVersion,
		"maintenance_mode": cfg.Maintenance,
		"daily_free_quota": cfg.DailyFreeQuota,
		"daily_quota":      cfg.DailyFreeQuota,
		"default_model":    cfg.Model,
		"billing_enabled":  cfg.BillingEnabled,
		"features":         s.effectiveFeatures(u, cfg),
		"feature_switches": cfg.Features,
		"is_member":        false,
		"membership_until": nil,
		"credits":          0,
		"remaining_today":  nil,
		"server_time":      s.serverTimeMs(),
	}
	if u != nil {
		resp["remaining_today"] = s.remainingToday(u, cfg)
		resp["daily_quota"] = u.quotaFor(cfg, s.now())
		resp["is_member"] = u.isMember(s.now())
		resp["credits"] = u.Credits
		if u.MembershipUntil != "" {
			resp["membership_until"] = u.MembershipUntil
		}
	}
	writeJSON(w, http.StatusOK, resp)
}

func (s *server) handleFeedback(w http.ResponseWriter, r *http.Request) {
	u := s.authUser(w, r)
	if u == nil {
		return
	}
	if u.Disabled {
		writeError(w, http.StatusForbidden, "disabled", "账号已被停用，如有疑问请联系我们")
		return
	}
	var req struct {
		Content    string `json:"content"`
		AppVersion string `json:"app_version"`
	}
	if !decodeBody(w, r, &req) {
		return
	}
	content := strings.TrimSpace(req.Content)
	if content == "" {
		writeError(w, http.StatusBadRequest, "bad_request", "反馈内容不能为空")
		return
	}
	if utf8.RuneCountInString(content) > 2000 {
		writeError(w, http.StatusBadRequest, "bad_request", "反馈内容过长（最多 2000 字）")
		return
	}
	if _, err := s.db.Exec(
		`INSERT INTO feedback(user_id,app_version,content,created_at) VALUES(?,?,?,?)`,
		u.ID, truncateRunes(strings.TrimSpace(req.AppVersion), 32), content,
		s.now().UTC().Format(time.RFC3339)); err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "提交失败，请重试")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

type analyzeRequest struct {
	ImageBase64   string          `json:"image_base64"`
	MimeType      string          `json:"mime_type"`
	MealType      string          `json:"meal_type"`
	MealTypeLabel string          `json:"meal_type_label"`
	Note          string          `json:"note"`
	Instruction   string          `json:"instruction"`
	Previous      json.RawMessage `json:"previous"`
	AppVersion    string          `json:"app_version"`
}

var dataURLPrefix = regexp.MustCompile(`^data:image/[a-zA-Z0-9.+-]+;base64,`)

var mealLabels = map[string]string{
	"breakfast": "早餐", "lunch": "午餐", "dinner": "晚餐", "snack": "加餐",
}

func (s *server) handleAnalyze(w http.ResponseWriter, r *http.Request) {
	s.handleVision(w, r, "analyze")
}

func (s *server) handleRefine(w http.ResponseWriter, r *http.Request) {
	s.handleVision(w, r, "refine")
}

func (s *server) handleVision(w http.ResponseWriter, r *http.Request, mode string) {
	start := s.now()
	u := s.authUser(w, r)
	if u == nil {
		return
	}
	cfg := s.loadConfig()
	fail := func(status int, code, msg string) {
		s.recordUsage(u.ID, cfg.Model, mode, "failed", code, false,
			s.now().Sub(start).Milliseconds(), 0, 0, 0)
		w.Header().Set("X-Quota-Remaining", strconv.Itoa(s.remainingToday(u, cfg)))
		writeError(w, status, code, msg)
	}

	if u.Disabled {
		fail(http.StatusForbidden, "disabled", "账号已被停用，如有疑问请联系我们")
		return
	}

	var req analyzeRequest
	if !decodeBody(w, r, &req) {
		return
	}

	appVersion := strings.TrimSpace(req.AppVersion)
	if appVersion == "" {
		appVersion = strings.TrimSpace(r.Header.Get("X-App-Version"))
	}
	if versionTooOld(appVersion, cfg.MinAppVersion) {
		fail(http.StatusUpgradeRequired, "version_too_old", "当前版本过低，请升级到最新版本后再使用")
		return
	}
	if cfg.Maintenance {
		fail(http.StatusServiceUnavailable, "maintenance", "服务维护中，请稍后再试")
		return
	}

	imageBase64 := dataURLPrefix.ReplaceAllString(strings.TrimSpace(req.ImageBase64), "")
	mimeType := strings.TrimSpace(req.MimeType)
	if mimeType == "" {
		mimeType = "image/jpeg"
	}
	if !strings.HasPrefix(mimeType, "image/") || len(mimeType) > 64 {
		fail(http.StatusBadRequest, "bad_request", "图片类型不正确")
		return
	}
	note := strings.TrimSpace(req.Note)
	instruction := strings.TrimSpace(req.Instruction)
	if utf8.RuneCountInString(note) > maxTextRunes || utf8.RuneCountInString(instruction) > maxTextRunes {
		fail(http.StatusBadRequest, "bad_request", "补充文字过长（最多 500 字）")
		return
	}
	if len(imageBase64) > maxImageBase64Len {
		fail(http.StatusBadRequest, "bad_request", "图片过大，请压缩后重试")
		return
	}
	if mode == "analyze" && imageBase64 == "" {
		fail(http.StatusBadRequest, "bad_request", "缺少图片数据")
		return
	}
	if mode == "refine" {
		if instruction == "" {
			fail(http.StatusBadRequest, "bad_request", "缺少补充说明")
			return
		}
		if len(req.Previous) > maxPreviousBytes {
			fail(http.StatusBadRequest, "bad_request", "上一版结果数据过大")
			return
		}
	}

	mealLabel := strings.TrimSpace(req.MealTypeLabel)
	if mealLabel == "" {
		mealLabel = mealLabels[strings.ToLower(strings.TrimSpace(req.MealType))]
	}
	if mealLabel == "" {
		mealLabel = "一餐"
	}
	mealLabel = truncateRunes(mealLabel, 16)

	if !s.limiter.allow(u.ID, cfg.RateLimitPerMin, time.Minute, s.now()) {
		fail(http.StatusTooManyRequests, "rate_limited", "请求太频繁，请稍后再试")
		return
	}
	usedBefore := s.usedToday(u.ID)
	quota := u.quotaFor(cfg, s.now())
	if usedBefore >= quota && u.Credits <= 0 {
		msg := "今日免费识别次数已用完，明天再来"
		if u.isMember(s.now()) {
			msg = "今日识别次数已达公平使用上限，明天再来"
		}
		fail(http.StatusTooManyRequests, "quota_exceeded", msg)
		return
	}
	// 超出当日配额时用次数包余额抵扣（计数口径与 recordUsage 一致）。
	deductCredit := func(counted bool) {
		if counted && usedBefore >= quota && u.Credits > 0 {
			_, _ = s.db.Exec(`UPDATE users SET credits=MAX(0,credits-1) WHERE id=?`, u.ID)
			u.Credits--
		}
	}

	var prompt string
	if mode == "refine" {
		prev := "{}"
		if len(req.Previous) > 0 {
			var pretty any
			if json.Unmarshal(req.Previous, &pretty) == nil {
				if b, err := json.MarshalIndent(pretty, "", "  "); err == nil {
					prev = string(b)
				}
			}
		}
		prompt = buildRefinePrompt(mealLabel, prev, instruction, note)
	} else {
		prompt = buildAnalyzePrompt(mealLabel, note)
	}

	text, inTok, outTok, err := s.upstream(r.Context(), cfg.Provider, cfg.Model, prompt, imageBase64, mimeType)
	latency := s.now().Sub(start).Milliseconds()
	cost := cfg.estCost(cfg.Model, inTok, outTok)
	if err != nil {
		// 无 Key 时未真正发出上游调用，不计数；其余失败已发出调用，计数防薅。
		counted := !errors.Is(err, errNoUpstreamKey)
		s.recordUsage(u.ID, cfg.Model, mode, "failed", "upstream_error", counted, latency, inTok, outTok, cost)
		deductCredit(counted)
		w.Header().Set("X-Quota-Remaining", strconv.Itoa(s.remainingToday(u, cfg)))
		writeError(w, http.StatusBadGateway, "upstream_error", "识别服务暂时不可用："+err.Error())
		return
	}

	result, err := normalizeAnalysis(text)
	if err != nil {
		s.recordUsage(u.ID, cfg.Model, mode, "failed", "upstream_error", true, latency, inTok, outTok, cost)
		deductCredit(true)
		w.Header().Set("X-Quota-Remaining", strconv.Itoa(s.remainingToday(u, cfg)))
		writeError(w, http.StatusBadGateway, "upstream_error", "识别失败："+err.Error()+"，请重试")
		return
	}

	s.recordUsage(u.ID, cfg.Model, mode, "success", "", true, latency, inTok, outTok, cost)
	deductCredit(true)
	w.Header().Set("X-Quota-Remaining", strconv.Itoa(s.remainingToday(u, cfg)))
	writeJSON(w, http.StatusOK, result)
}
