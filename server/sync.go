package main

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// ---- 云同步（v1.1）----
// 餐食/血糖整包 JSON 存储，字段名与客户端 lib/models toJson 一致，服务器不改字段；
// 仅规范化 updated_at（unix 毫秒整数）与 deleted（布尔）两个同步字段。
// 冲突按 updated_at 后写胜出（LWW）；pull 按服务器单调戳 server_at 过滤，
// 避免客户端时钟偏差导致漏拉。server_time 为 unix 毫秒。

const (
	maxSyncItems    = 1000
	maxSyncItemSize = 256 << 10
)

// nextServerStamp 返回单调递增的服务器毫秒戳。
func (s *server) nextServerStamp() int64 {
	s.stampMu.Lock()
	defer s.stampMu.Unlock()
	now := s.now().UnixMilli()
	if now <= s.lastStamp {
		now = s.lastStamp + 1
	}
	s.lastStamp = now
	return now
}

func (s *server) serverTimeMs() int64 {
	s.stampMu.Lock()
	defer s.stampMu.Unlock()
	now := s.now().UnixMilli()
	if s.lastStamp > now {
		return s.lastStamp
	}
	return now
}

// parseUpdatedAt 接受 unix 毫秒/秒整数或 ISO8601 字符串，返回毫秒；无法解析返回 0。
func parseUpdatedAt(v any) int64 {
	switch t := v.(type) {
	case float64:
		n := int64(t)
		if n > 0 && n < 1e12 { // 秒级时间戳
			return n * 1000
		}
		return n
	case string:
		t = strings.TrimSpace(t)
		if n, err := strconv.ParseInt(t, 10, 64); err == nil {
			if n > 0 && n < 1e12 {
				return n * 1000
			}
			return n
		}
		for _, layout := range []string{time.RFC3339Nano, time.RFC3339, "2006-01-02T15:04:05", "2006-01-02 15:04:05"} {
			if parsed, err := time.Parse(layout, t); err == nil {
				return parsed.UnixMilli()
			}
		}
	}
	return 0
}

func jsonBool(v any) bool {
	b, _ := v.(bool)
	return b
}

// upsertSyncItems 把一批整包 JSON 按 id upsert 到指定同步表，返回实际接受数。
func (s *server) upsertSyncItems(tx *sql.Tx, table, userID string, items []json.RawMessage, validate func(map[string]any) bool) (int, error) {
	accepted := 0
	for _, raw := range items {
		if len(raw) > maxSyncItemSize {
			continue
		}
		var obj map[string]any
		if json.Unmarshal(raw, &obj) != nil {
			continue
		}
		id, _ := obj["id"].(string)
		id = strings.TrimSpace(id)
		if id == "" || len(id) > 128 {
			continue
		}
		if validate != nil && !validate(obj) {
			continue
		}
		updatedAt := parseUpdatedAt(obj["updated_at"])
		if updatedAt == 0 {
			updatedAt = parseUpdatedAt(obj["created_at"])
		}
		if updatedAt == 0 {
			updatedAt = s.now().UnixMilli()
		}
		deleted := jsonBool(obj["deleted"])
		obj["id"] = id
		obj["updated_at"] = updatedAt
		obj["deleted"] = deleted
		data, err := json.Marshal(obj)
		if err != nil {
			continue
		}
		// 后写胜出：仅当新 updated_at >= 已存时才覆盖（相等时以本次为准，保证墓碑可达）。
		res, err := tx.Exec(`INSERT INTO `+table+`(user_id,id,data,updated_at,deleted,server_at) VALUES(?,?,?,?,?,?)
			ON CONFLICT(user_id,id) DO UPDATE SET data=excluded.data,updated_at=excluded.updated_at,
			  deleted=excluded.deleted,server_at=excluded.server_at
			WHERE excluded.updated_at >= `+table+`.updated_at`,
			userID, id, string(data), updatedAt, boolToInt(deleted), s.nextServerStamp())
		if err != nil {
			return accepted, err
		}
		if n, _ := res.RowsAffected(); n > 0 {
			accepted++
		}
	}
	return accepted, nil
}

var glucoseKinds = map[string]bool{"fasting": true, "postmeal": true, "random": true}

func validateGlucose(obj map[string]any) bool {
	if kind, ok := obj["kind"].(string); ok && kind != "" && !glucoseKinds[kind] {
		return false
	}
	if v, ok := obj["value_mmol"]; ok {
		f, isNum := v.(float64)
		if !isNum || f < 0 || f > 60 {
			return false
		}
	}
	return true
}

// extractNickname / diabetesOn 从 profile/settings 整包 JSON 里取昵称与糖尿病开关。
func profileString(obj map[string]any, keys ...string) string {
	for _, k := range keys {
		if v, ok := obj[k].(string); ok && strings.TrimSpace(v) != "" {
			return truncateRunes(strings.TrimSpace(v), 64)
		}
	}
	return ""
}

func diabetesOn(obj map[string]any) bool {
	for _, k := range []string{"diabetes", "diabetes_mode", "has_diabetes", "diabetic"} {
		if jsonBool(obj[k]) {
			return true
		}
	}
	if nested, ok := obj["profile"].(map[string]any); ok {
		return diabetesOn(nested)
	}
	return false
}

// upsertUserJSON profile/settings 整包存用户行，同样 LWW。返回是否接受。
func (s *server) upsertUserJSON(tx *sql.Tx, userID, kind string, raw json.RawMessage) (bool, error) {
	if len(raw) == 0 || string(raw) == "null" {
		return false, nil
	}
	if len(raw) > maxSyncItemSize {
		return false, nil
	}
	var obj map[string]any
	if json.Unmarshal(raw, &obj) != nil {
		return false, nil
	}
	updatedAt := parseUpdatedAt(obj["updated_at"])
	if updatedAt == 0 {
		updatedAt = s.now().UnixMilli()
	}
	obj["updated_at"] = updatedAt
	data, err := json.Marshal(obj)
	if err != nil {
		return false, nil
	}
	col, updCol, srvCol := "profile_json", "profile_updated_at", "profile_server_at"
	if kind == "settings" {
		col, updCol, srvCol = "settings_json", "settings_updated_at", "settings_server_at"
	}
	res, err := tx.Exec(`UPDATE users SET `+col+`=?,`+updCol+`=?,`+srvCol+`=? WHERE id=? AND ? >= `+updCol,
		string(data), updatedAt, s.nextServerStamp(), userID, updatedAt)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	if n > 0 {
		if nick := profileString(obj, "nickname", "name", "nick_name"); nick != "" {
			_, _ = tx.Exec(`UPDATE users SET nickname=? WHERE id=?`, nick, userID)
		}
	}
	return n > 0, nil
}

func (s *server) handleSyncPush(w http.ResponseWriter, r *http.Request) {
	u := s.authUser(w, r)
	if u == nil {
		return
	}
	if u.Disabled {
		writeError(w, http.StatusForbidden, "disabled", "账号已被停用，如有疑问请联系我们")
		return
	}
	var req struct {
		Meals    []json.RawMessage `json:"meals"`
		Profile  json.RawMessage   `json:"profile"`
		Settings json.RawMessage   `json:"settings"`
		Glucose  []json.RawMessage `json:"glucose"`
	}
	if !decodeBody(w, r, &req) {
		return
	}
	if len(req.Meals)+len(req.Glucose) > maxSyncItems {
		writeError(w, http.StatusBadRequest, "bad_request", "单次同步记录过多，请分批")
		return
	}
	tx, err := s.db.Begin()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "同步失败，请重试")
		return
	}
	defer tx.Rollback()
	accepted := 0
	n, err := s.upsertSyncItems(tx, "sync_meals", u.ID, req.Meals, nil)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "同步失败，请重试")
		return
	}
	accepted += n
	n, err = s.upsertSyncItems(tx, "sync_glucose", u.ID, req.Glucose, validateGlucose)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "同步失败，请重试")
		return
	}
	accepted += n
	for _, kv := range []struct {
		kind string
		raw  json.RawMessage
	}{{"profile", req.Profile}, {"settings", req.Settings}} {
		ok, err := s.upsertUserJSON(tx, u.ID, kv.kind, kv.raw)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "upstream_error", "同步失败，请重试")
			return
		}
		if ok {
			accepted++
		}
	}
	_, _ = tx.Exec(`UPDATE users SET last_sync_at=? WHERE id=?`, s.now().UnixMilli(), u.ID)
	if err := tx.Commit(); err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "同步失败，请重试")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"server_time": s.serverTimeMs(),
		"accepted":    accepted,
	})
}

func (s *server) pullSyncItems(table, userID string, since int64) []json.RawMessage {
	rows, err := s.db.Query(`SELECT data FROM `+table+` WHERE user_id=? AND server_at>? ORDER BY server_at ASC LIMIT 5000`, userID, since)
	if err != nil {
		return []json.RawMessage{}
	}
	defer rows.Close()
	out := []json.RawMessage{}
	for rows.Next() {
		var data string
		if rows.Scan(&data) == nil {
			out = append(out, json.RawMessage(data))
		}
	}
	return out
}

func (s *server) handleSyncPull(w http.ResponseWriter, r *http.Request) {
	u := s.authUser(w, r)
	if u == nil {
		return
	}
	if u.Disabled {
		writeError(w, http.StatusForbidden, "disabled", "账号已被停用，如有疑问请联系我们")
		return
	}
	since, _ := strconv.ParseInt(strings.TrimSpace(r.URL.Query().Get("since")), 10, 64)
	if since < 0 {
		since = 0
	}
	var profileJSON, settingsJSON string
	var profileServerAt, settingsServerAt int64
	_ = s.db.QueryRow(`SELECT profile_json,profile_server_at,settings_json,settings_server_at FROM users WHERE id=?`, u.ID).
		Scan(&profileJSON, &profileServerAt, &settingsJSON, &settingsServerAt)
	var profile, settings any
	if profileJSON != "" && profileServerAt > since {
		profile = json.RawMessage(profileJSON)
	}
	if settingsJSON != "" && settingsServerAt > since {
		settings = json.RawMessage(settingsJSON)
	}
	_, _ = s.db.Exec(`UPDATE users SET last_sync_at=? WHERE id=?`, s.now().UnixMilli(), u.ID)
	writeJSON(w, http.StatusOK, map[string]any{
		"meals":       s.pullSyncItems("sync_meals", u.ID, since),
		"profile":     profile,
		"settings":    settings,
		"glucose":     s.pullSyncItems("sync_glucose", u.ID, since),
		"server_time": s.serverTimeMs(),
	})
}

// handleFoods 食物营养库下发（客户端 GI 提示用），公开只读。
func (s *server) handleFoods(w http.ResponseWriter, r *http.Request) {
	rows, err := s.db.Query(`SELECT id,name,kcal,protein,carb,fat,gi,note FROM foods ORDER BY gi DESC, name ASC`)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upstream_error", "查询失败")
		return
	}
	defer rows.Close()
	foods := []map[string]any{}
	for rows.Next() {
		var id int64
		var name, note string
		var kcal, protein, carb, fat, gi float64
		if rows.Scan(&id, &name, &kcal, &protein, &carb, &fat, &gi, &note) == nil {
			foods = append(foods, map[string]any{
				"id": id, "name": name, "kcal": kcal, "protein": protein,
				"carb": carb, "fat": fat, "gi": gi, "note": note,
			})
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"foods": foods})
}
