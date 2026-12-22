package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// upstreamFunc 调用视觉模型，返回模型输出文本与 token 用量。测试时注入 fake。
type upstreamFunc func(ctx context.Context, provider, model, prompt, imageBase64, mimeType string) (text string, inTok, outTok int, err error)

var errNoUpstreamKey = errors.New("服务端未配置模型 Key")

func (s *server) callUpstream(ctx context.Context, provider, model, prompt, imageBase64, mimeType string) (string, int, int, error) {
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	if provider == "openai" {
		if s.openaiKey == "" {
			return "", 0, 0, fmt.Errorf("%w（OPENAI_API_KEY），请联系管理员", errNoUpstreamKey)
		}
		return callOpenAI(ctx, s.openaiKey, model, prompt, imageBase64, mimeType, s.loadConfig().Temperature)
	}
	if s.geminiKey == "" {
		return "", 0, 0, fmt.Errorf("%w（GEMINI_API_KEY），请联系管理员", errNoUpstreamKey)
	}
	return callGemini(ctx, s.geminiKey, model, prompt, imageBase64, mimeType, s.loadConfig().Temperature)
}

var httpClient = &http.Client{}

func postJSON(ctx context.Context, url string, headers map[string]string, payload any) ([]byte, int, error) {
	body, err := json.Marshal(payload)
	if err != nil {
		return nil, 0, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return nil, 0, err
	}
	req.Header.Set("Content-Type", "application/json")
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := httpClient.Do(req)
	if err != nil {
		return nil, 0, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	return data, resp.StatusCode, err
}

func upstreamErrMsg(data []byte) string {
	var parsed struct {
		Error any `json:"error"`
	}
	if json.Unmarshal(data, &parsed) == nil {
		if m, ok := parsed.Error.(map[string]any); ok {
			if msg, ok := m["message"].(string); ok && msg != "" {
				return msg
			}
		}
		if str, ok := parsed.Error.(string); ok && str != "" {
			return str
		}
	}
	text := strings.TrimSpace(string(data))
	if len(text) > 200 {
		text = text[:200]
	}
	if text == "" {
		text = "未知错误"
	}
	return text
}

func callGemini(ctx context.Context, apiKey, model, prompt, imageBase64, mimeType string, temperature float64) (string, int, int, error) {
	parts := []map[string]any{{"text": prompt}}
	if imageBase64 != "" {
		parts = append(parts, map[string]any{
			"inline_data": map[string]any{"mime_type": mimeType, "data": imageBase64},
		})
	}
	payload := map[string]any{
		"contents": []map[string]any{{"role": "user", "parts": parts}},
		"generationConfig": map[string]any{
			"temperature":      temperature,
			"maxOutputTokens":  4096,
			"responseMimeType": "application/json",
		},
	}
	url := "https://generativelanguage.googleapis.com/v1beta/models/" + model + ":generateContent"
	data, status, err := postJSON(ctx, url, map[string]string{"x-goog-api-key": apiKey}, payload)
	if err != nil {
		return "", 0, 0, fmt.Errorf("Gemini 请求失败：%v", err)
	}
	if status != http.StatusOK {
		return "", 0, 0, fmt.Errorf("Gemini 请求失败（%d）：%s", status, upstreamErrMsg(data))
	}
	var resp struct {
		Candidates []struct {
			Content struct {
				Parts []struct {
					Text string `json:"text"`
				} `json:"parts"`
			} `json:"content"`
		} `json:"candidates"`
		PromptFeedback struct {
			BlockReason string `json:"blockReason"`
		} `json:"promptFeedback"`
		UsageMetadata struct {
			PromptTokenCount     int `json:"promptTokenCount"`
			CandidatesTokenCount int `json:"candidatesTokenCount"`
		} `json:"usageMetadata"`
	}
	if err := json.Unmarshal(data, &resp); err != nil {
		return "", 0, 0, errors.New("Gemini 返回了无法解析的响应")
	}
	if resp.PromptFeedback.BlockReason != "" {
		return "", resp.UsageMetadata.PromptTokenCount, resp.UsageMetadata.CandidatesTokenCount,
			fmt.Errorf("图片或请求被 Gemini 安全策略拦截（%s）", resp.PromptFeedback.BlockReason)
	}
	var sb strings.Builder
	if len(resp.Candidates) > 0 {
		for _, p := range resp.Candidates[0].Content.Parts {
			sb.WriteString(p.Text)
		}
	}
	out := sb.String()
	if strings.TrimSpace(out) == "" {
		return "", resp.UsageMetadata.PromptTokenCount, resp.UsageMetadata.CandidatesTokenCount,
			errors.New("Gemini 没有返回任何内容，请重试")
	}
	return out, resp.UsageMetadata.PromptTokenCount, resp.UsageMetadata.CandidatesTokenCount, nil
}

func callOpenAI(ctx context.Context, apiKey, model, prompt, imageBase64, mimeType string, temperature float64) (string, int, int, error) {
	content := []map[string]any{{"type": "text", "text": prompt}}
	if imageBase64 != "" {
		content = append(content, map[string]any{
			"type":      "image_url",
			"image_url": map[string]any{"url": "data:" + mimeType + ";base64," + imageBase64},
		})
	}
	payload := map[string]any{
		"model":           model,
		"temperature":     temperature,
		"max_tokens":      4096,
		"response_format": map[string]any{"type": "json_object"},
		"messages": []map[string]any{
			{"role": "system", "content": "你是一位严谨的营养师兼图像识别专家，只输出符合要求字段的 JSON。"},
			{"role": "user", "content": content},
		},
	}
	data, status, err := postJSON(ctx, "https://api.openai.com/v1/chat/completions",
		map[string]string{"Authorization": "Bearer " + apiKey}, payload)
	if err != nil {
		return "", 0, 0, fmt.Errorf("OpenAI 请求失败：%v", err)
	}
	if status != http.StatusOK {
		return "", 0, 0, fmt.Errorf("OpenAI 请求失败（%d）：%s", status, upstreamErrMsg(data))
	}
	var resp struct {
		Choices []struct {
			Message struct {
				Content string `json:"content"`
			} `json:"message"`
		} `json:"choices"`
		Usage struct {
			PromptTokens     int `json:"prompt_tokens"`
			CompletionTokens int `json:"completion_tokens"`
		} `json:"usage"`
	}
	if err := json.Unmarshal(data, &resp); err != nil {
		return "", 0, 0, errors.New("OpenAI 返回了无法解析的响应")
	}
	out := ""
	if len(resp.Choices) > 0 {
		out = resp.Choices[0].Message.Content
	}
	if strings.TrimSpace(out) == "" {
		return "", resp.Usage.PromptTokens, resp.Usage.CompletionTokens,
			errors.New("OpenAI 没有返回任何内容，请重试")
	}
	return out, resp.Usage.PromptTokens, resp.Usage.CompletionTokens, nil
}

// ---- 模型输出归一化（与 Edge Function normalizeAnalysis 一致）----

type foodItem struct {
	Name         string  `json:"name"`
	PortionGrams float64 `json:"portion_grams"`
	Calories     float64 `json:"calories"`
	Protein      float64 `json:"protein"`
	Carbs        float64 `json:"carbs"`
	Fat          float64 `json:"fat"`
	Confidence   float64 `json:"confidence"`
}

type analysisResult struct {
	Items         []foodItem `json:"items"`
	TotalCalories float64    `json:"total_calories"`
	TotalProtein  float64    `json:"total_protein"`
	TotalCarbs    float64    `json:"total_carbs"`
	TotalFat      float64    `json:"total_fat"`
	Confidence    float64    `json:"confidence"`
	HealthTip     string     `json:"health_tip"`
	Note          string     `json:"note"`
}

var fenceRe = regexp.MustCompile("(?s)```(?:json|JSON)?\\s*(.*?)\\s*```")

func extractJSONObject(raw string) string {
	text := strings.TrimSpace(raw)
	for _, m := range fenceRe.FindAllStringSubmatch(text, -1) {
		if strings.Contains(m[1], "{") {
			text = strings.TrimSpace(m[1])
			break
		}
	}
	start := strings.Index(text, "{")
	end := strings.LastIndex(text, "}")
	if start >= 0 && end > start {
		return text[start : end+1]
	}
	return text
}

func toNumber(v any, fallback float64) float64 {
	switch n := v.(type) {
	case float64:
		if !math.IsNaN(n) && !math.IsInf(n, 0) {
			return n
		}
	case string:
		cleaned := regexp.MustCompile(`[^0-9eE+\-.]`).ReplaceAllString(n, "")
		if f, err := strconv.ParseFloat(cleaned, 64); err == nil {
			return f
		}
	}
	return fallback
}

func firstVal(m map[string]any, keys ...string) (any, bool) {
	for _, k := range keys {
		if v, ok := m[k]; ok && v != nil {
			return v, true
		}
	}
	return nil, false
}

func numField(m map[string]any, fallback float64, keys ...string) float64 {
	if v, ok := firstVal(m, keys...); ok {
		return toNumber(v, fallback)
	}
	return fallback
}

func strField(m map[string]any, keys ...string) string {
	if v, ok := firstVal(m, keys...); ok {
		if s, ok := v.(string); ok {
			return strings.TrimSpace(s)
		}
	}
	return ""
}

func roundTo(v float64, digits int) float64 {
	f := math.Pow(10, float64(digits))
	return math.Round(v*f) / f
}

func normalizeConfidence(v any, fallback float64) float64 {
	n := toNumber(v, fallback)
	if n > 100 {
		n = 100
	}
	if n > 1 {
		n = n / 100
	}
	if n < 0 {
		n = 0
	}
	if n > 1 {
		n = 1
	}
	return roundTo(n, 2)
}

func truncateRunes(s string, max int) string {
	r := []rune(s)
	if len(r) > max {
		return string(r[:max])
	}
	return s
}

func normalizeAnalysis(rawText string) (*analysisResult, error) {
	cleaned := extractJSONObject(rawText)
	if cleaned == "" {
		return nil, errors.New("模型返回为空")
	}
	var raw map[string]any
	if err := json.Unmarshal([]byte(cleaned), &raw); err != nil {
		return nil, errors.New("模型返回的内容不是有效的 JSON")
	}

	items := []foodItem{}
	if rawItems, ok := raw["items"].([]any); ok {
		for _, entry := range rawItems {
			obj, ok := entry.(map[string]any)
			if !ok {
				continue
			}
			name := strField(obj, "name", "food", "dish")
			if name == "" {
				continue
			}
			protein := roundTo(math.Max(0, numField(obj, 0, "protein")), 1)
			carbs := roundTo(math.Max(0, numField(obj, 0, "carbs", "carbohydrates")), 1)
			fat := roundTo(math.Max(0, numField(obj, 0, "fat")), 1)
			var calories float64
			if v, ok := firstVal(obj, "calories", "kcal", "energy"); ok {
				calories = math.Round(math.Max(0, toNumber(v, 0)))
			} else {
				calories = math.Round(protein*4 + carbs*4 + fat*9)
			}
			items = append(items, foodItem{
				Name:         truncateRunes(name, 60),
				PortionGrams: roundTo(math.Max(0, numField(obj, 0, "portion_grams", "portionGrams", "grams")), 1),
				Calories:     calories,
				Protein:      protein,
				Carbs:        carbs,
				Fat:          fat,
				Confidence:   normalizeConfidence(obj["confidence"], 0.8),
			})
		}
	}

	if len(items) == 0 {
		fallbackCal := numField(raw, 0, "total_calories", "totalCalories")
		if fallbackCal <= 0 {
			return nil, errors.New("模型未返回有效的菜品数据")
		}
		items = append(items, foodItem{
			Name:       "综合估算",
			Calories:   math.Round(fallbackCal),
			Protein:    roundTo(math.Max(0, numField(raw, 0, "total_protein", "totalProtein")), 1),
			Carbs:      roundTo(math.Max(0, numField(raw, 0, "total_carbs", "totalCarbs")), 1),
			Fat:        roundTo(math.Max(0, numField(raw, 0, "total_fat", "totalFat")), 1),
			Confidence: normalizeConfidence(raw["confidence"], 0.6),
		})
	}

	res := &analysisResult{
		Items:      items,
		Confidence: normalizeConfidence(raw["confidence"], 0.75),
		HealthTip:  truncateRunes(strField(raw, "health_tip", "healthTip", "tip", "advice"), 80),
		Note:       truncateRunes(strField(raw, "note", "remark"), 160),
	}
	for _, it := range items {
		res.TotalCalories += it.Calories
		res.TotalProtein += it.Protein
		res.TotalCarbs += it.Carbs
		res.TotalFat += it.Fat
	}
	res.TotalCalories = math.Round(res.TotalCalories)
	res.TotalProtein = roundTo(res.TotalProtein, 1)
	res.TotalCarbs = roundTo(res.TotalCarbs, 1)
	res.TotalFat = roundTo(res.TotalFat, 1)
	return res, nil
}
