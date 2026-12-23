package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// 识别必须走 ad3011 网关 OpenAI 兼容接口：POST /v1/chat/completions + Bearer bh-sk-。
func TestCallGateway(t *testing.T) {
	var gotPath, gotAuth string
	var gotBody map[string]any
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		gotAuth = r.Header.Get("Authorization")
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"content":"{\"items\":[]}"}}],"usage":{"prompt_tokens":11,"completion_tokens":7}}`))
	}))
	defer srv.Close()

	text, inTok, outTok, err := callGateway(context.Background(), srv.URL+"/v1", "bh-sk-test",
		"qwen/qwen4-35b-a3b", "识别", "aGVsbG8=", "image/jpeg", 0.2)
	if err != nil {
		t.Fatalf("callGateway 失败: %v", err)
	}
	if gotPath != "/v1/chat/completions" || gotAuth != "Bearer bh-sk-test" {
		t.Fatalf("路径/鉴权不对: %s %s", gotPath, gotAuth)
	}
	if gotBody["model"] != "qwen/qwen4-35b-a3b" {
		t.Fatalf("model 不对: %v", gotBody["model"])
	}
	raw, _ := json.Marshal(gotBody)
	if !strings.Contains(string(raw), "data:image/jpeg;base64,aGVsbG8=") {
		t.Fatalf("图片 data URL 未透传: %s", raw)
	}
	if text != `{"items":[]}` || inTok != 11 || outTok != 7 {
		t.Fatalf("解析不对: %q %d %d", text, inTok, outTok)
	}
}

func TestContentTextArray(t *testing.T) {
	got := contentText(json.RawMessage(`[{"type":"text","text":"{\"a\":"},{"type":"text","text":"1}"}]`))
	if got != `{"a":1}` {
		t.Fatalf("数组 content 拼接不对: %q", got)
	}
}
