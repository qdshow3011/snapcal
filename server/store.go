package main

import (
	"database/sql"
	"encoding/json"
	"strconv"
	"strings"
	"time"
)

const schema = `
CREATE TABLE IF NOT EXISTS users (
	id TEXT PRIMARY KEY,
	token_hash TEXT NOT NULL UNIQUE,
	platform TEXT NOT NULL DEFAULT '',
	app_version TEXT NOT NULL DEFAULT '',
	is_disabled INTEGER NOT NULL DEFAULT 0,
	daily_quota INTEGER,
	created_at TEXT NOT NULL,
	last_seen_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS usage_events (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	user_id TEXT NOT NULL,
	model TEXT NOT NULL DEFAULT '',
	mode TEXT NOT NULL DEFAULT 'analyze',
	status TEXT NOT NULL,
	error_code TEXT NOT NULL DEFAULT '',
	counted INTEGER NOT NULL DEFAULT 0,
	latency_ms INTEGER NOT NULL DEFAULT 0,
	input_tokens INTEGER NOT NULL DEFAULT 0,
	output_tokens INTEGER NOT NULL DEFAULT 0,
	est_cost_usd REAL NOT NULL DEFAULT 0,
	created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_usage_user_time ON usage_events(user_id, created_at);
CREATE INDEX IF NOT EXISTS idx_usage_time ON usage_events(created_at);
CREATE TABLE IF NOT EXISTS app_config (
	key TEXT PRIMARY KEY,
	value TEXT NOT NULL,
	updated_at TEXT NOT NULL,
	updated_by TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS feedback (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	user_id TEXT NOT NULL,
	app_version TEXT NOT NULL DEFAULT '',
	content TEXT NOT NULL,
	status TEXT NOT NULL DEFAULT 'open',
	created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS admin_audit_log (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	admin TEXT NOT NULL,
	action TEXT NOT NULL,
	target TEXT NOT NULL DEFAULT '',
	detail TEXT NOT NULL DEFAULT '',
	created_at TEXT NOT NULL
);
`

var defaultConfig = map[string]string{
	"vision_provider":       "gemini",
	"vision_model":          "gemini-2.5-flash",
	"daily_free_quota":      "30",
	"rate_limit_per_minute": "10",
	"maintenance_mode":      "false",
	"min_app_version":       "",
	"announcement":          "",
	"model_prices":          `{"gemini-2.5-flash":{"input_per_1m":0.30,"output_per_1m":2.50},"gpt-4o-mini":{"input_per_1m":0.15,"output_per_1m":0.60}}`,
}

func migrate(db *sql.DB) error {
	if _, err := db.Exec(schema); err != nil {
		return err
	}
	now := time.Now().UTC().Format(time.RFC3339)
	for k, v := range defaultConfig {
		if _, err := db.Exec(
			`INSERT OR IGNORE INTO app_config(key,value,updated_at,updated_by) VALUES(?,?,?,?)`,
			k, v, now, "system"); err != nil {
			return err
		}
	}
	return nil
}

type appConfig struct {
	Provider        string
	Model           string
	DailyFreeQuota  int
	RateLimitPerMin int
	Maintenance     bool
	MinAppVersion   string
	Announcement    string
	Prices          map[string]modelPrice
	Raw             map[string]string
}

type modelPrice struct {
	InputPer1M  float64 `json:"input_per_1m"`
	OutputPer1M float64 `json:"output_per_1m"`
}

func (s *server) loadConfig() appConfig {
	raw := map[string]string{}
	for k, v := range defaultConfig {
		raw[k] = v
	}
	rows, err := s.db.Query(`SELECT key,value FROM app_config`)
	if err == nil {
		defer rows.Close()
		for rows.Next() {
			var k, v string
			if rows.Scan(&k, &v) == nil {
				raw[k] = v
			}
		}
	}
	cfg := appConfig{
		Provider:        strings.ToLower(strings.TrimSpace(raw["vision_provider"])),
		Model:           strings.TrimSpace(raw["vision_model"]),
		MinAppVersion:   strings.TrimSpace(raw["min_app_version"]),
		Announcement:    raw["announcement"],
		Raw:             raw,
		DailyFreeQuota:  30,
		RateLimitPerMin: 10,
	}
	if cfg.Provider != "openai" {
		cfg.Provider = "gemini"
	}
	if n, err := strconv.Atoi(strings.TrimSpace(raw["daily_free_quota"])); err == nil && n >= 0 {
		cfg.DailyFreeQuota = n
	}
	if n, err := strconv.Atoi(strings.TrimSpace(raw["rate_limit_per_minute"])); err == nil && n > 0 {
		cfg.RateLimitPerMin = n
	}
	cfg.Maintenance = raw["maintenance_mode"] == "true" || raw["maintenance_mode"] == "1"
	// provider 与 model 不匹配时回退到该 provider 的默认模型，避免切 provider 忘改 model 直接报错。
	if cfg.Provider == "openai" && (cfg.Model == "" || strings.HasPrefix(cfg.Model, "gemini")) {
		cfg.Model = "gpt-4o-mini"
	}
	if cfg.Provider == "gemini" && (cfg.Model == "" || strings.HasPrefix(cfg.Model, "gpt")) {
		cfg.Model = "gemini-2.5-flash"
	}
	cfg.Prices = map[string]modelPrice{}
	_ = json.Unmarshal([]byte(raw["model_prices"]), &cfg.Prices)
	return cfg
}

func (c appConfig) estCost(model string, inTok, outTok int) float64 {
	p, ok := c.Prices[model]
	if !ok {
		return 0
	}
	return float64(inTok)/1e6*p.InputPer1M + float64(outTok)/1e6*p.OutputPer1M
}

type user struct {
	ID         string
	Platform   string
	AppVersion string
	Disabled   bool
	DailyQuota sql.NullInt64
	CreatedAt  string
	LastSeenAt string
}

// quotaFor 返回用户今日配额（用户级覆盖优先）。
func (u *user) quotaFor(cfg appConfig) int {
	if u.DailyQuota.Valid {
		return int(u.DailyQuota.Int64)
	}
	return cfg.DailyFreeQuota
}

// dayStartUTC 返回北京时间今日零点对应的 UTC 时刻。
func (s *server) dayStartUTC() time.Time {
	nowBJ := s.now().In(beijing)
	startBJ := time.Date(nowBJ.Year(), nowBJ.Month(), nowBJ.Day(), 0, 0, 0, 0, beijing)
	return startBJ.UTC()
}

// usedToday 今日已计数（已发出上游调用）的识别次数。
func (s *server) usedToday(userID string) int {
	var n int
	err := s.db.QueryRow(
		`SELECT COUNT(*) FROM usage_events WHERE user_id=? AND counted=1 AND created_at>=?`,
		userID, s.dayStartUTC().Format(time.RFC3339)).Scan(&n)
	if err != nil {
		return 0
	}
	return n
}

func (s *server) remainingToday(u *user, cfg appConfig) int {
	r := u.quotaFor(cfg) - s.usedToday(u.ID)
	if r < 0 {
		r = 0
	}
	return r
}

func (s *server) recordUsage(userID, model, mode, status, errCode string, counted bool, latencyMs int64, inTok, outTok int, cost float64) {
	c := 0
	if counted {
		c = 1
	}
	_, _ = s.db.Exec(
		`INSERT INTO usage_events(user_id,model,mode,status,error_code,counted,latency_ms,input_tokens,output_tokens,est_cost_usd,created_at)
		 VALUES(?,?,?,?,?,?,?,?,?,?,?)`,
		userID, model, mode, status, errCode, c, latencyMs, inTok, outTok, cost,
		s.now().UTC().Format(time.RFC3339))
}

func (s *server) audit(admin, action, target, detail string) {
	_, _ = s.db.Exec(
		`INSERT INTO admin_audit_log(admin,action,target,detail,created_at) VALUES(?,?,?,?,?)`,
		admin, action, target, detail, s.now().UTC().Format(time.RFC3339))
}
