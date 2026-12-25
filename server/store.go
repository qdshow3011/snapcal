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
CREATE TABLE IF NOT EXISTS sync_meals (
	user_id TEXT NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL,
	updated_at INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0,
	server_at INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(user_id,id)
);
CREATE INDEX IF NOT EXISTS idx_sync_meals_pull ON sync_meals(user_id, server_at);
CREATE TABLE IF NOT EXISTS sync_glucose (
	user_id TEXT NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL,
	updated_at INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0,
	server_at INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(user_id,id)
);
CREATE INDEX IF NOT EXISTS idx_sync_glucose_pull ON sync_glucose(user_id, server_at);
CREATE TABLE IF NOT EXISTS foods (
	id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL,
	kcal REAL NOT NULL DEFAULT 0, protein REAL NOT NULL DEFAULT 0,
	carb REAL NOT NULL DEFAULT 0, fat REAL NOT NULL DEFAULT 0,
	gi REAL NOT NULL DEFAULT 0, note TEXT NOT NULL DEFAULT '',
	created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS products (
	id TEXT PRIMARY KEY, name TEXT NOT NULL, price_cents INTEGER NOT NULL,
	membership_days INTEGER NOT NULL DEFAULT 0, credits INTEGER NOT NULL DEFAULT 0,
	enabled INTEGER NOT NULL DEFAULT 1, sort INTEGER NOT NULL DEFAULT 0,
	created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS orders (
	id TEXT PRIMARY KEY, user_id TEXT NOT NULL, product_id TEXT NOT NULL,
	product_name TEXT NOT NULL DEFAULT '', amount_cents INTEGER NOT NULL,
	status TEXT NOT NULL DEFAULT 'pending', pay_type TEXT NOT NULL DEFAULT 'alipay',
	kepay_trade_no TEXT NOT NULL DEFAULT '', channel_trade_no TEXT NOT NULL DEFAULT '',
	membership_days INTEGER NOT NULL DEFAULT 0, credits INTEGER NOT NULL DEFAULT 0,
	granted INTEGER NOT NULL DEFAULT 0, notify_count INTEGER NOT NULL DEFAULT 0,
	last_notify_at TEXT NOT NULL DEFAULT '', reconcile_note TEXT NOT NULL DEFAULT '',
	created_at TEXT NOT NULL, paid_at TEXT NOT NULL DEFAULT '',
	updated_at TEXT NOT NULL, expires_at TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_orders_user ON orders(user_id, created_at);
CREATE INDEX IF NOT EXISTS idx_orders_status ON orders(status, created_at);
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
	"vision_provider":       "ad3011-gateway",
	"vision_model":          "qwen/qwen4-35b-a3b",
	"daily_free_quota":      "5",
	"rate_limit_per_minute": "10",
	"maintenance_mode":      "false",
	"min_app_version":       "",
	"announcement":          "",
	"feature_diabetes":      "true",
	"feature_glucose":       "true",
	"feature_weekly_report": "true",
	"billing_enabled":       "false",
	"member_daily_quota":    "200",
	"vision_temperature":    "0.2",
	"kepay_type":            "alipay",
	"landing_headline":      "拍一张，记一餐",
	"landing_subheadline":   "拍照识别热量与营养，糖尿病碳水管理、血糖记录与周报，陪你把每一餐吃明白。",
	"landing_ios_note":      "iOS 版通过 TestFlight 内测分发：安装 TestFlight 后凭邀请链接加入即可体验。",
	"landing_android_url":   "/downloads/SnapCal-Android-1.1.3.apk",
	"landing_windows_url":   "/downloads/SnapCal-Windows-1.1.3-Setup.exe",
	"model_prices":          `{"qwen/qwen4-35b-a3b":{"input_per_1m":0.024,"output_per_1m":0.144},"openai/gpt-6-luna":{"input_per_1m":0.10,"output_per_1m":0.50},"google/gemini-3.8-flash":{"input_per_1m":0.825,"output_per_1m":4.125},"meta-llama/llama-4-scout":{"input_per_1m":0.10,"output_per_1m":0.30}}`,
}

func migrate(db *sql.DB) error {
	if _, err := db.Exec(schema); err != nil {
		return err
	}
	// v1.1 增量列（兼容 v1.0 现有库，只加列不丢数据）。
	for _, col := range []struct{ name, ddl string }{
		{"nickname", "TEXT NOT NULL DEFAULT ''"},
		{"profile_json", "TEXT NOT NULL DEFAULT ''"},
		{"profile_updated_at", "INTEGER NOT NULL DEFAULT 0"},
		{"profile_server_at", "INTEGER NOT NULL DEFAULT 0"},
		{"settings_json", "TEXT NOT NULL DEFAULT ''"},
		{"settings_updated_at", "INTEGER NOT NULL DEFAULT 0"},
		{"settings_server_at", "INTEGER NOT NULL DEFAULT 0"},
		{"last_sync_at", "INTEGER NOT NULL DEFAULT 0"},
		{"membership_until", "TEXT NOT NULL DEFAULT ''"},
		{"credits", "INTEGER NOT NULL DEFAULT 0"},
	} {
		if err := addColumnIfMissing(db, "users", col.name, col.ddl); err != nil {
			return err
		}
	}
	now := time.Now().UTC().Format(time.RFC3339)
	// v1.1 免费配额改 5 次/日：仅当仍是系统种子值 30 且未被后台改过时迁移。
	_, _ = db.Exec(`UPDATE app_config SET value='5',updated_at=? WHERE key='daily_free_quota' AND value='30' AND updated_by='system'`, now)
	for k, v := range defaultConfig {
		if _, err := db.Exec(
			`INSERT OR IGNORE INTO app_config(key,value,updated_at,updated_by) VALUES(?,?,?,?)`,
			k, v, now, "system"); err != nil {
			return err
		}
	}
	if err := seedFoods(db, now); err != nil {
		return err
	}
	return seedProducts(db, now)
}

func addColumnIfMissing(db *sql.DB, table, column, ddl string) error {
	rows, err := db.Query(`SELECT name FROM pragma_table_info(?)`, table)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var name string
		if rows.Scan(&name) == nil && name == column {
			return nil
		}
	}
	_, err = db.Exec(`ALTER TABLE ` + table + ` ADD COLUMN ` + column + ` ` + ddl)
	return err
}

// seedFoods 预置常见食物营养库（每 100g，GI 为升糖指数），后台可增删改。
func seedFoods(db *sql.DB, now string) error {
	var n int
	if err := db.QueryRow(`SELECT COUNT(*) FROM foods`).Scan(&n); err != nil || n > 0 {
		return err
	}
	foods := []struct {
		name                         string
		kcal, protein, carb, fat, gi float64
		note                         string
	}{
		{"白米饭", 116, 2.6, 25.9, 0.3, 83, "高GI主食，糖尿病慎控份量"},
		{"白粥", 46, 1.1, 9.9, 0.2, 69, "熬煮越烂GI越高"},
		{"馒头", 223, 7.0, 47.0, 1.1, 88, "高GI主食"},
		{"面条（煮）", 110, 3.5, 22.0, 0.5, 55, ""},
		{"全麦面包", 246, 9.0, 41.0, 3.4, 69, ""},
		{"燕麦片", 389, 16.9, 66.3, 6.9, 55, "干重"},
		{"红薯", 86, 1.6, 20.1, 0.1, 54, ""},
		{"土豆", 77, 2.0, 17.2, 0.1, 78, "高GI，计入主食"},
		{"玉米", 112, 4.0, 22.8, 1.2, 55, ""},
		{"可乐", 43, 0, 10.6, 0, 63, "含糖饮料，每100ml"},
		{"橙汁", 45, 0.7, 10.4, 0.2, 50, "含糖饮料，每100ml"},
		{"奶茶（全糖）", 65, 1.0, 11.0, 1.8, 65, "含糖饮料，每100ml，估算"},
		{"西瓜", 30, 0.6, 7.6, 0.2, 76, "高GI水果，控量"},
		{"香蕉", 89, 1.1, 22.8, 0.3, 51, ""},
		{"苹果", 52, 0.3, 13.8, 0.2, 36, ""},
		{"鸡蛋", 144, 13.3, 2.8, 8.8, 0, ""},
		{"牛奶", 54, 3.0, 3.4, 3.2, 27, "每100ml"},
		{"鸡胸肉", 133, 24.6, 0.6, 5.0, 0, ""},
		{"豆腐", 82, 8.1, 4.2, 3.7, 15, ""},
		{"花生", 574, 24.8, 21.7, 44.3, 14, "高热量，控量"},
	}
	for _, f := range foods {
		if _, err := db.Exec(`INSERT INTO foods(name,kcal,protein,carb,fat,gi,note,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?)`,
			f.name, f.kcal, f.protein, f.carb, f.fat, f.gi, f.note, now, now); err != nil {
			return err
		}
	}
	return nil
}

// seedProducts 预置会员商品（价格后台可改）：月卡 ¥18/30天，年卡 ¥128/365天。
func seedProducts(db *sql.DB, now string) error {
	for _, pr := range []struct {
		id, name          string
		cents, days, sort int
	}{
		{"member_month", "会员月卡", 1800, 30, 1},
		{"member_year", "会员年卡", 12800, 365, 2},
	} {
		if _, err := db.Exec(`INSERT OR IGNORE INTO products(id,name,price_cents,membership_days,credits,enabled,sort,created_at,updated_at)
			VALUES(?,?,?,?,0,1,?,?,?)`, pr.id, pr.name, pr.cents, pr.days, pr.sort, now, now); err != nil {
			return err
		}
	}
	return nil
}

type appConfig struct {
	Provider         string
	Model            string
	DailyFreeQuota   int
	RateLimitPerMin  int
	Maintenance      bool
	MinAppVersion    string
	Announcement     string
	Prices           map[string]modelPrice
	Features         map[string]bool
	BillingEnabled   bool
	MemberDailyQuota int
	Temperature      float64
	KepayType        string
	Raw              map[string]string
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
		Provider:         strings.ToLower(strings.TrimSpace(raw["vision_provider"])),
		Model:            strings.TrimSpace(raw["vision_model"]),
		MinAppVersion:    strings.TrimSpace(raw["min_app_version"]),
		Announcement:     raw["announcement"],
		Raw:              raw,
		DailyFreeQuota:   5,
		RateLimitPerMin:  10,
		MemberDailyQuota: 200,
		Temperature:      0.2,
		KepayType:        "alipay",
	}
	// 识别统一走 ad3011 管理后台 AI 网关（产品开发规则①），不再直连模型厂商。
	cfg.Provider = "ad3011-gateway"
	if n, err := strconv.Atoi(strings.TrimSpace(raw["daily_free_quota"])); err == nil && n >= 0 {
		cfg.DailyFreeQuota = n
	}
	if n, err := strconv.Atoi(strings.TrimSpace(raw["rate_limit_per_minute"])); err == nil && n > 0 {
		cfg.RateLimitPerMin = n
	}
	cfg.Maintenance = raw["maintenance_mode"] == "true" || raw["maintenance_mode"] == "1"
	cfg.BillingEnabled = raw["billing_enabled"] == "true" || raw["billing_enabled"] == "1"
	cfg.Features = map[string]bool{
		"diabetes":      raw["feature_diabetes"] != "false" && raw["feature_diabetes"] != "0",
		"glucose":       raw["feature_glucose"] != "false" && raw["feature_glucose"] != "0",
		"weekly_report": raw["feature_weekly_report"] != "false" && raw["feature_weekly_report"] != "0",
		"cloud_sync":    true,
	}
	if n, err := strconv.Atoi(strings.TrimSpace(raw["member_daily_quota"])); err == nil && n >= 0 {
		cfg.MemberDailyQuota = n
	}
	if f, err := strconv.ParseFloat(strings.TrimSpace(raw["vision_temperature"]), 64); err == nil && f >= 0 && f <= 2 {
		cfg.Temperature = f
	}
	if t := strings.TrimSpace(raw["kepay_type"]); t != "" {
		cfg.KepayType = t
	}
	// 旧直连模型名（无厂商前缀，如 gemini-2.5-flash / gpt-4o-mini）不在网关目录中，
	// 自动迁移到默认网关视觉模型；后台改成目录内模型名（带厂商前缀）即生效。
	if cfg.Model == "" || !strings.Contains(cfg.Model, "/") {
		cfg.Model = defaultConfig["vision_model"]
	}
	// Raw 同步归一化，后台配置中心显示的与实际生效一致。
	raw["vision_provider"] = cfg.Provider
	raw["vision_model"] = cfg.Model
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
	ID              string
	Platform        string
	AppVersion      string
	Disabled        bool
	DailyQuota      sql.NullInt64
	CreatedAt       string
	LastSeenAt      string
	Nickname        string
	MembershipUntil string
	Credits         int
}

// isMember 会员是否在有效期内（到期自动降级免费版）。
func (u *user) isMember(now time.Time) bool {
	if u.MembershipUntil == "" {
		return false
	}
	t, err := time.Parse(time.RFC3339, u.MembershipUntil)
	return err == nil && t.After(now)
}

// quotaFor 返回用户今日识别配额：用户级覆盖 > 会员公平使用上限 > 免费配额。
func (u *user) quotaFor(cfg appConfig, now time.Time) int {
	if u.DailyQuota.Valid {
		return int(u.DailyQuota.Int64)
	}
	if u.isMember(now) {
		return cfg.MemberDailyQuota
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
	r := u.quotaFor(cfg, s.now()) - s.usedToday(u.ID)
	if r < 0 {
		r = 0
	}
	return r + u.Credits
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
