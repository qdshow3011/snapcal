package main

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// ---- 管理后台扩展（v1.1）：看板 / 用户详情 / 食物库 / 商品订单 / 系统 ----

func (s *server) handleAdminDashboard(w http.ResponseWriter, r *http.Request) {
	today := s.dayStartUTC()
	var totalUsers, todayNew, diabetesUsers, memberUsers int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&totalUsers)
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM users WHERE created_at>=?`, today.Format(time.RFC3339)).Scan(&todayNew)
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM users WHERE membership_until>?`, s.now().UTC().Format(time.RFC3339)).Scan(&memberUsers)
	// 糖尿病模式用户数：profile/settings 整包里 diabetes 开关开启计数。
	if rows, err := s.db.Query(`SELECT profile_json,settings_json FROM users WHERE profile_json<>'' OR settings_json<>''`); err == nil {
		for rows.Next() {
			var pj, sj string
			if rows.Scan(&pj, &sj) != nil {
				continue
			}
			on := false
			for _, raw := range []string{pj, sj} {
				var obj map[string]any
				if raw != "" && json.Unmarshal([]byte(raw), &obj) == nil && diabetesOn(obj) {
					on = true
				}
			}
			if on {
				diabetesUsers++
			}
		}
		rows.Close()
	}
	// 活跃用户（7 日内有用量或同步）。
	weekAgo := today.AddDate(0, 0, -6)
	var active7 int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM users u WHERE u.last_sync_at>=?
		OR EXISTS(SELECT 1 FROM usage_events e WHERE e.user_id=u.id AND e.counted=1 AND e.created_at>=?)`,
		weekAgo.UnixMilli(), weekAgo.Format(time.RFC3339)).Scan(&active7)
	// 近 14 日趋势（注册/调用/成功/费用/收入），补齐无数据日期。
	type dayRow struct {
		Date     string  `json:"date"`
		NewUsers int     `json:"new_users"`
		Calls    int     `json:"calls"`
		Success  int     `json:"success"`
		CostUSD  float64 `json:"cost_usd"`
		Revenue  int     `json:"revenue_cents"`
	}
	days := map[string]*dayRow{}
	order14 := []string{}
	for i := 13; i >= 0; i-- {
		d := today.AddDate(0, 0, -i).In(beijing).Format("2006-01-02")
		days[d] = &dayRow{Date: d}
		order14 = append(order14, d)
	}
	since14 := today.AddDate(0, 0, -13).Format(time.RFC3339)
	if rows, err := s.db.Query(`SELECT date(created_at,'+8 hours'),COUNT(*) FROM users WHERE created_at>=? GROUP BY 1`, since14); err == nil {
		for rows.Next() {
			var d string
			var n int
			if rows.Scan(&d, &n) == nil && days[d] != nil {
				days[d].NewUsers = n
			}
		}
		rows.Close()
	}
	if rows, err := s.db.Query(`SELECT date(created_at,'+8 hours'),COUNT(*),COALESCE(SUM(status='success'),0),COALESCE(SUM(est_cost_usd),0)
		FROM usage_events WHERE counted=1 AND created_at>=? GROUP BY 1`, since14); err == nil {
		for rows.Next() {
			var d string
			var calls, success int
			var cost float64
			if rows.Scan(&d, &calls, &success, &cost) == nil && days[d] != nil {
				days[d].Calls, days[d].Success, days[d].CostUSD = calls, success, roundTo(cost, 4)
			}
		}
		rows.Close()
	}
	if rows, err := s.db.Query(`SELECT date(paid_at,'+8 hours'),COALESCE(SUM(amount_cents),0) FROM orders
		WHERE status='paid' AND paid_at>=? GROUP BY 1`, since14); err == nil {
		for rows.Next() {
			var d string
			var cents int
			if rows.Scan(&d, &cents) == nil && days[d] != nil {
				days[d].Revenue = cents
			}
		}
		rows.Close()
	}
	trend := []dayRow{}
	for _, d := range order14 {
		trend = append(trend, *days[d])
	}
	// 收入统计：今日/本月/累计（已支付）。
	monthStart := time.Date(s.now().In(beijing).Year(), s.now().In(beijing).Month(), 1, 0, 0, 0, 0, beijing).UTC()
	revenue := func(since time.Time) int {
		var cents int
		_ = s.db.QueryRow(`SELECT COALESCE(SUM(amount_cents),0) FROM orders WHERE status='paid' AND paid_at>=?`,
			since.Format(time.RFC3339)).Scan(&cents)
		return cents
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"today":               s.statsSince(today),
		"last_7_days":         s.statsSince(weekAgo),
		"total_users":         totalUsers,
		"today_new_users":     todayNew,
		"active_users_7d":     active7,
		"diabetes_users":      diabetesUsers,
		"member_users":        memberUsers,
		"trend_14d":           trend,
		"revenue_today_cents": revenue(today),
		"revenue_month_cents": revenue(monthStart),
		"revenue_total_cents": revenue(time.Unix(0, 0)),
		"billing_enabled":     s.loadConfig().BillingEnabled,
	})
}

// handleAdminUserDetail 用户详情：资料、餐食记录、血糖、用量、订单。
func (s *server) handleAdminUserDetail(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var platform, appVersion, createdAt, lastSeen, nickname, profileJSON, settingsJSON, membershipUntil string
	var disabled, credits int
	var quota sql.NullInt64
	var lastSync int64
	err := s.db.QueryRow(`SELECT platform,app_version,is_disabled,daily_quota,created_at,last_seen_at,
		nickname,profile_json,settings_json,last_sync_at,membership_until,credits FROM users WHERE id=?`, id).
		Scan(&platform, &appVersion, &disabled, &quota, &createdAt, &lastSeen,
			&nickname, &profileJSON, &settingsJSON, &lastSync, &membershipUntil, &credits)
	if err == sql.ErrNoRows {
		writeError(w, http.StatusNotFound, "bad_request", "用户不存在")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "查询失败")
		return
	}
	var quotaVal any
	if quota.Valid {
		quotaVal = quota.Int64
	}
	var profile, settings any
	if profileJSON != "" {
		profile = json.RawMessage(profileJSON)
	}
	if settingsJSON != "" {
		settings = json.RawMessage(settingsJSON)
	}
	meals := s.pullSyncItems("sync_meals", id, 0)
	if len(meals) > 100 {
		meals = meals[len(meals)-100:]
	}
	glucose := s.pullSyncItems("sync_glucose", id, 0)
	if len(glucose) > 100 {
		glucose = glucose[len(glucose)-100:]
	}
	var todayUsed, totalCalls int
	var totalCost float64
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM usage_events WHERE user_id=? AND counted=1 AND created_at>=?`,
		id, s.dayStartUTC().Format(time.RFC3339)).Scan(&todayUsed)
	_ = s.db.QueryRow(`SELECT COUNT(*),COALESCE(SUM(est_cost_usd),0) FROM usage_events WHERE user_id=? AND counted=1`, id).
		Scan(&totalCalls, &totalCost)
	orders := []order{}
	if rows, err := s.db.Query(orderSelect+` WHERE user_id=? ORDER BY created_at DESC LIMIT 50`, id); err == nil {
		for rows.Next() {
			if o, err := scanOrder(rows); err == nil {
				orders = append(orders, *o)
			}
		}
		rows.Close()
	}
	u := &user{ID: id, MembershipUntil: membershipUntil, Credits: credits, DailyQuota: quota}
	cfg := s.loadConfig()
	writeJSON(w, http.StatusOK, map[string]any{
		"user": map[string]any{
			"id": id, "nickname": nickname, "platform": platform, "app_version": appVersion,
			"is_disabled": disabled != 0, "daily_quota": quotaVal,
			"effective_quota": u.quotaFor(cfg, s.now()),
			"created_at":      createdAt, "last_seen_at": lastSeen, "last_sync_at": lastSync,
			"is_member": u.isMember(s.now()), "membership_until": membershipUntil,
			"credits": credits, "today_used": todayUsed, "total_calls": totalCalls,
			"total_cost_usd": roundTo(totalCost, 4),
		},
		"profile": profile, "settings": settings,
		"meals": meals, "glucose": glucose, "orders": orders,
	})
}

// handleAdminUserResetToken 作废旧令牌并签发新令牌（仅此一次返回给管理员转交用户）。
func (s *server) handleAdminUserResetToken(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	token := randomHex(32)
	res, err := s.db.Exec(`UPDATE users SET token_hash=? WHERE id=?`, hashToken(token), id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "操作失败")
		return
	}
	if n, _ := res.RowsAffected(); n == 0 {
		writeError(w, http.StatusNotFound, "bad_request", "用户不存在")
		return
	}
	s.audit(s.adminUser, "user_reset_token", id, "")
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "token": token})
}

// ---- 食物营养库 CRUD ----

type foodInput struct {
	Name    string  `json:"name"`
	Kcal    float64 `json:"kcal"`
	Protein float64 `json:"protein"`
	Carb    float64 `json:"carb"`
	Fat     float64 `json:"fat"`
	GI      float64 `json:"gi"`
	Note    string  `json:"note"`
}

func (s *server) handleAdminFoodsList(w http.ResponseWriter, r *http.Request) {
	s.handleFoods(w, r)
}

func (s *server) handleAdminFoodCreate(w http.ResponseWriter, r *http.Request) {
	var in foodInput
	if !decodeBody(w, r, &in) {
		return
	}
	in.Name = truncateRunes(strings.TrimSpace(in.Name), 64)
	if in.Name == "" {
		writeError(w, http.StatusBadRequest, "bad_request", "食物名称必填")
		return
	}
	now := s.now().UTC().Format(time.RFC3339)
	res, err := s.db.Exec(`INSERT INTO foods(name,kcal,protein,carb,fat,gi,note,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?)`,
		in.Name, in.Kcal, in.Protein, in.Carb, in.Fat, in.GI, truncateRunes(strings.TrimSpace(in.Note), 200), now, now)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "保存失败")
		return
	}
	id, _ := res.LastInsertId()
	s.audit(s.adminUser, "food_create", strconv.FormatInt(id, 10), in.Name)
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "id": id})
}

func (s *server) handleAdminFoodUpdate(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var in foodInput
	if !decodeBody(w, r, &in) {
		return
	}
	in.Name = truncateRunes(strings.TrimSpace(in.Name), 64)
	if in.Name == "" {
		writeError(w, http.StatusBadRequest, "bad_request", "食物名称必填")
		return
	}
	res, err := s.db.Exec(`UPDATE foods SET name=?,kcal=?,protein=?,carb=?,fat=?,gi=?,note=?,updated_at=? WHERE id=?`,
		in.Name, in.Kcal, in.Protein, in.Carb, in.Fat, in.GI, truncateRunes(strings.TrimSpace(in.Note), 200),
		s.now().UTC().Format(time.RFC3339), id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "保存失败")
		return
	}
	if n, _ := res.RowsAffected(); n == 0 {
		writeError(w, http.StatusNotFound, "bad_request", "食物不存在")
		return
	}
	s.audit(s.adminUser, "food_update", id, in.Name)
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *server) handleAdminFoodDelete(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	res, err := s.db.Exec(`DELETE FROM foods WHERE id=?`, id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "删除失败")
		return
	}
	if n, _ := res.RowsAffected(); n == 0 {
		writeError(w, http.StatusNotFound, "bad_request", "食物不存在")
		return
	}
	s.audit(s.adminUser, "food_delete", id, "")
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

// ---- 商品与订单后台 ----

func (s *server) handleAdminProductsList(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"products":        s.listProducts(false),
		"billing_enabled": s.loadConfig().BillingEnabled,
	})
}

func (s *server) handleAdminProductUpsert(w http.ResponseWriter, r *http.Request) {
	var in product
	if !decodeBody(w, r, &in) {
		return
	}
	in.ID = strings.TrimSpace(in.ID)
	in.Name = truncateRunes(strings.TrimSpace(in.Name), 64)
	if in.ID == "" || len(in.ID) > 64 || in.Name == "" || in.PriceCents < 0 || in.PriceCents > 10000000 ||
		in.MembershipDays < 0 || in.Credits < 0 {
		writeError(w, http.StatusBadRequest, "bad_request", "商品字段不合法")
		return
	}
	now := s.now().UTC().Format(time.RFC3339)
	if _, err := s.db.Exec(`INSERT INTO products(id,name,price_cents,membership_days,credits,enabled,sort,created_at,updated_at)
		VALUES(?,?,?,?,?,?,?,?,?)
		ON CONFLICT(id) DO UPDATE SET name=excluded.name,price_cents=excluded.price_cents,
		  membership_days=excluded.membership_days,credits=excluded.credits,enabled=excluded.enabled,
		  sort=excluded.sort,updated_at=excluded.updated_at`,
		in.ID, in.Name, in.PriceCents, in.MembershipDays, in.Credits, boolToInt(in.Enabled), in.Sort, now, now); err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "保存失败")
		return
	}
	s.audit(s.adminUser, "product_upsert", in.ID, in.Name+" "+strconv.Itoa(in.PriceCents)+"分")
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "products": s.listProducts(false)})
}

func (s *server) handleAdminOrders(w http.ResponseWriter, r *http.Request) {
	s.expireStaleOrders()
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	status := strings.TrimSpace(r.URL.Query().Get("status"))
	page, _ := strconv.Atoi(r.URL.Query().Get("page"))
	if page < 1 {
		page = 1
	}
	const pageSize = 20
	where := []string{}
	args := []any{}
	if q != "" {
		where = append(where, `(id LIKE ? OR user_id LIKE ? OR kepay_trade_no LIKE ?)`)
		args = append(args, "%"+q+"%", "%"+q+"%", "%"+q+"%")
	}
	if status != "" {
		where = append(where, `status=?`)
		args = append(args, status)
	}
	whereSQL := ""
	if len(where) > 0 {
		whereSQL = " WHERE " + strings.Join(where, " AND ")
	}
	var total int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM orders`+whereSQL, args...).Scan(&total)
	rows, err := s.db.Query(orderSelect+whereSQL+` ORDER BY created_at DESC LIMIT ? OFFSET ?`,
		append(args, pageSize, (page-1)*pageSize)...)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "查询失败")
		return
	}
	defer rows.Close()
	orders := []order{}
	for rows.Next() {
		if o, err := scanOrder(rows); err == nil {
			orders = append(orders, *o)
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"orders": orders, "total": total, "page": page, "page_size": pageSize,
	})
}

// handleAdminOrderSync 手动补单：向 KEpay 查单确认后开通（留审计）。
func (s *server) handleAdminOrderSync(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if s.kepayPID == "" || s.kepayKey == "" {
		writeError(w, http.StatusServiceUnavailable, "billing_disabled", "KEpay 商户未配置，无法查单补单")
		return
	}
	status, err := s.syncOrderFromKepay(id, "admin_manual")
	s.audit(s.adminUser, "order_manual_sync", id, status)
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]any{"ok": false, "status": status, "message": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": status == "paid", "status": status})
}

// ---- 系统状态 ----

func (s *server) handleAdminSystem(w http.ResponseWriter, r *http.Request) {
	// DB 健康
	dbOK := s.db.Ping() == nil
	var dbSize int64
	if s.dbPath != "" {
		if fi, err := os.Stat(s.dbPath); err == nil {
			dbSize = fi.Size()
		}
	}
	// 磁盘（DB 所在目录）
	var diskTotal, diskFree uint64
	dir := "."
	if s.dbPath != "" {
		dir = filepath.Dir(s.dbPath)
	}
	var stat syscall.Statfs_t
	if syscall.Statfs(dir, &stat) == nil {
		diskTotal = stat.Blocks * uint64(stat.Bsize)
		diskFree = stat.Bavail * uint64(stat.Bsize)
	}
	// 备份状态：备份目录最新文件
	backupDir := envOr("SNAPCAL_BACKUP_DIR", "/var/backups/snapcal")
	backup := map[string]any{"dir": backupDir, "latest_file": nil, "latest_at": nil, "count": 0}
	if entries, err := os.ReadDir(backupDir); err == nil {
		type bf struct {
			name string
			mod  time.Time
		}
		files := []bf{}
		for _, e := range entries {
			if e.IsDir() {
				continue
			}
			if fi, err := e.Info(); err == nil {
				files = append(files, bf{e.Name(), fi.ModTime()})
			}
		}
		sort.Slice(files, func(i, j int) bool { return files[i].mod.After(files[j].mod) })
		backup["count"] = len(files)
		if len(files) > 0 {
			backup["latest_file"] = files[0].name
			backup["latest_at"] = files[0].mod.UTC().Format(time.RFC3339)
		}
	}
	// 最近事件：审计日志 + 最近识别失败（应用内事件，有限行）。
	events := []map[string]any{}
	if rows, err := s.db.Query(`SELECT admin,action,target,detail,created_at FROM admin_audit_log ORDER BY id DESC LIMIT 30`); err == nil {
		for rows.Next() {
			var admin, action, target, detail, created string
			if rows.Scan(&admin, &action, &target, &detail, &created) == nil {
				events = append(events, map[string]any{
					"time": created, "source": "audit",
					"text": admin + " " + action + " " + target + " " + detail,
				})
			}
		}
		rows.Close()
	}
	if rows, err := s.db.Query(`SELECT model,mode,error_code,created_at FROM usage_events
		WHERE status='failed' AND error_code<>'' ORDER BY id DESC LIMIT 20`); err == nil {
		for rows.Next() {
			var model, mode, code, created string
			if rows.Scan(&model, &mode, &code, &created) == nil {
				events = append(events, map[string]any{
					"time": created, "source": "usage",
					"text": mode + " " + model + " 失败 " + code,
				})
			}
		}
		rows.Close()
	}
	sort.Slice(events, func(i, j int) bool { return events[i]["time"].(string) > events[j]["time"].(string) })
	if len(events) > 50 {
		events = events[:50]
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"version":          version,
		"started_at":       s.startedAt.UTC().Format(time.RFC3339),
		"db_ok":            dbOK,
		"db_size_bytes":    dbSize,
		"disk_total_bytes": diskTotal,
		"disk_free_bytes":  diskFree,
		"backup":           backup,
		"keys": map[string]bool{
			"ai_gateway": s.aiGatewayKey != "",
			"kepay":      s.kepayPID != "" && s.kepayKey != "",
		},
		"ai_gateway_base": s.aiGatewayBase,
		"billing_enabled": s.loadConfig().BillingEnabled,
		"events":          events,
	})
}
