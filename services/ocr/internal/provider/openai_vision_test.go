package provider_test

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/phantommatthew/mathematics/services/ocr/internal/provider"
)

var visionFakeImage = []byte("FAKE-PNG-BYTES")

func visionImageServer(t *testing.T) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(visionFakeImage)
	}))
	t.Cleanup(srv.Close)
	return srv
}

func TestOpenAIVisionRecognizeKimiAndGLM(t *testing.T) {
	tests := []struct {
		name        string
		keyEnv      string
		endpointEnv string
		modelEnv    string
		model       string
		reasoning   string
		newProvider func() *provider.OpenAIVisionProvider
	}{
		{
			name: "kimi", keyEnv: "MOONSHOT_API_KEY", endpointEnv: "KIMI_OCR_ENDPOINT",
			modelEnv: "KIMI_OCR_MODEL", model: "kimi-test-vision", reasoning: "low", newProvider: provider.NewKimiVisionProvider,
		},
		{
			name: "kimi-coding", keyEnv: "KIMI_CODING_API_KEY", endpointEnv: "KIMI_CODING_OCR_ENDPOINT",
			modelEnv: "KIMI_CODING_OCR_MODEL", model: "kimi-coding-test-vision", reasoning: "low", newProvider: provider.NewKimiCodingVisionProvider,
		},
		{
			name: "glm", keyEnv: "GLM_API_KEY", endpointEnv: "GLM_OCR_ENDPOINT",
			modelEnv: "GLM_OCR_MODEL", model: "glm-test-vision", newProvider: provider.NewGLMVisionProvider,
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			var gotAuth string
			var gotBody map[string]any
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				gotAuth = r.Header.Get("Authorization")
				raw, _ := io.ReadAll(r.Body)
				if err := json.Unmarshal(raw, &gotBody); err != nil {
					t.Errorf("请求 JSON: %v", err)
				}
				w.Header().Set("Content-Type", "application/json")
				_ = json.NewEncoder(w).Encode(map[string]any{
					"choices": []any{map[string]any{"message": map[string]any{
						"content": "```json\n{\"text\":\"求 f(x) 的零点\",\"latex\":\"$f(x)=x^{2}-2x-3$\",\"answer\":\"$x=-1$ 或 $x=3$\",\"analysis\":\"令 $f(x)=0$ 并因式分解。\",\"mistake_marks\":[\"circle\",\"red_pen\"],\"question_count\":2,\"questions\":[{\"text\":\"第一题\",\"latex\":\"$x=1$\",\"answer\":\"1\",\"analysis\":\"第一题解析\",\"mistake_marks\":[\"circle\"],\"llm_incorrect\":true,\"incorrect_reason\":\"验算结果不符\"},{\"text\":\"第二题\",\"latex\":\"$x=2$\",\"answer\":\"2\",\"analysis\":\"第二题解析\",\"mistake_marks\":[\"cross\",\"circle\",\"unknown\"]}]}\n```",
					}}},
				})
			}))
			defer srv.Close()
			t.Setenv("OBJECT_STORAGE", "")
			t.Setenv(tc.keyEnv, "test-vision-key")
			t.Setenv(tc.endpointEnv, srv.URL+"/v1/chat/completions")
			t.Setenv(tc.modelEnv, tc.model)

			res, err := tc.newProvider().Recognize(t.Context(), visionImageServer(t).URL+"/q.png")
			if err != nil {
				t.Fatalf("Recognize: %v", err)
			}
			if res.Text != "求 f(x) 的零点" || res.Latex != "$f(x)=x^{2}-2x-3$" ||
				res.Answer != "$x=-1$ 或 $x=3$" || res.Analysis != "令 $f(x)=0$ 并因式分解。" {
				t.Fatalf("结果错误: %+v", res)
			}
			if got := strings.Join(res.MistakeMarks, ","); got != "circle,red_pen,cross" {
				t.Fatalf("错题标记 = %q", got)
			}
			if res.QuestionCount != 2 {
				t.Fatalf("题目数量 = %d, want 2", res.QuestionCount)
			}
			if len(res.Questions) != 2 || res.Questions[0].Text != "第一题" || res.Questions[1].Text != "第二题" {
				t.Fatalf("逐题结果错误: %+v", res.Questions)
			}
			if got := strings.Join(res.Questions[0].MistakeMarks, ","); got != "circle" {
				t.Fatalf("第一题标记 = %q", got)
			}
			if got := strings.Join(res.Questions[1].MistakeMarks, ","); got != "cross,circle" {
				t.Fatalf("第二题标记 = %q", got)
			}
			if res.Questions[0].QuestionCount != 1 || len(res.Questions[0].Questions) != 0 {
				t.Fatalf("子题不应继续嵌套: %+v", res.Questions[0])
			}
			if res.Questions[0].LLMIncorrect == nil || !*res.Questions[0].LLMIncorrect || res.Questions[0].IncorrectReason != "验算结果不符" {
				t.Fatalf("逐题 LLM 判断错误: %+v", res.Questions[0])
			}
			if res.Questions[1].LLMIncorrect != nil {
				t.Fatalf("未判断不应变成判错: %+v", res.Questions[1].LLMIncorrect)
			}
			if res.LLMIncorrect == nil || !*res.LLMIncorrect || res.IncorrectReason != "验算结果不符" {
				t.Fatalf("顶层 LLM 判断未汇总: %+v", res)
			}
			if gotAuth != "Bearer test-vision-key" {
				t.Fatalf("Authorization = %q", gotAuth)
			}
			if gotBody["model"] != tc.model {
				t.Fatalf("model = %v, want %s", gotBody["model"], tc.model)
			}
			if _, ok := gotBody["temperature"]; ok {
				t.Fatal("视觉 OCR 不应固定 temperature")
			}
			if gotBody["max_tokens"] != float64(8192) {
				t.Fatalf("max_tokens = %v, want 8192", gotBody["max_tokens"])
			}
			if tc.reasoning == "" {
				if _, ok := gotBody["reasoning_effort"]; ok {
					t.Fatal("GLM 不应收到 reasoning_effort")
				}
			} else if gotBody["reasoning_effort"] != tc.reasoning {
				t.Fatalf("reasoning_effort = %v, want %s", gotBody["reasoning_effort"], tc.reasoning)
			}
			messages := gotBody["messages"].([]any)
			content := messages[0].(map[string]any)["content"].([]any)
			image := content[0].(map[string]any)["image_url"].(map[string]any)["url"].(string)
			wantImage := "data:image/png;base64," + base64.StdEncoding.EncodeToString(visionFakeImage)
			if image != wantImage {
				t.Fatalf("图片 data URL 错误: %s", image)
			}
		})
	}
}

func TestOpenAIVisionAPIKeyAliases(t *testing.T) {
	for _, tc := range []struct {
		name   string
		keyEnv string
		new    func() *provider.OpenAIVisionProvider
	}{
		{name: "kimi", keyEnv: "KIMI_API_KEY", new: provider.NewKimiVisionProvider},
		{name: "glm", keyEnv: "ZAI_API_KEY", new: provider.NewGLMVisionProvider},
	} {
		t.Run(tc.name, func(t *testing.T) {
			called := false
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				called = true
				if r.Header.Get("Authorization") != "Bearer alias-key" {
					t.Errorf("Authorization = %q", r.Header.Get("Authorization"))
				}
				_, _ = io.WriteString(w, `{"choices":[{"message":{"content":"{\"text\":\"x\",\"latex\":\"x\"}"}}]}`)
			}))
			defer srv.Close()
			t.Setenv("OBJECT_STORAGE", "")
			t.Setenv(tc.keyEnv, "alias-key")
			if tc.name == "kimi" {
				t.Setenv("MOONSHOT_API_KEY", "")
				t.Setenv("KIMI_OCR_ENDPOINT", srv.URL)
			} else {
				t.Setenv("GLM_API_KEY", "")
				t.Setenv("GLM_OCR_ENDPOINT", srv.URL)
			}
			if _, err := tc.new().Recognize(t.Context(), visionImageServer(t).URL+"/q.png"); err != nil {
				t.Fatal(err)
			}
			if !called {
				t.Fatal("未调用视觉端点")
			}
		})
	}
}

func TestOpenAIVisionStatusClassification(t *testing.T) {
	for _, tc := range []struct {
		status    int
		retryable bool
	}{
		{status: http.StatusBadRequest, retryable: false},
		{status: http.StatusTooManyRequests, retryable: true},
		{status: http.StatusInternalServerError, retryable: true},
	} {
		t.Run(fmt.Sprint(tc.status), func(t *testing.T) {
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				w.WriteHeader(tc.status)
				_, _ = io.WriteString(w, `{"error":{"message":"test error"}}`)
			}))
			defer srv.Close()
			p := provider.NewOpenAIVisionProvider("test", srv.URL, "key", "vision")
			_, err := p.Recognize(t.Context(), visionImageServer(t).URL+"/q.png")
			var retryable *provider.RetryableError
			if err == nil || errors.As(err, &retryable) != tc.retryable {
				t.Fatalf("status %d error = %v, retryable want %v", tc.status, err, tc.retryable)
			}
		})
	}
}

func TestOpenAIVisionRejectsInvalidResponse(t *testing.T) {
	for _, content := range []string{"", "没有 JSON", `{"text":"","latex":""}`} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_ = json.NewEncoder(w).Encode(map[string]any{
				"choices": []any{map[string]any{"message": map[string]any{"content": content}}},
			})
		}))
		p := provider.NewOpenAIVisionProvider("test", srv.URL, "key", "vision")
		_, err := p.Recognize(t.Context(), visionImageServer(t).URL+"/q.png")
		srv.Close()
		if err == nil || !strings.Contains(err.Error(), "视觉模型") {
			t.Fatalf("content %q error = %v", content, err)
		}
	}
}

func TestKimiDefaultModels(t *testing.T) {
	tests := []struct {
		name        string
		keyEnv      string
		endpointEnv string
		modelEnv    string
		want        string
		newProvider func() *provider.OpenAIVisionProvider
	}{
		{name: "standard", keyEnv: "MOONSHOT_API_KEY", endpointEnv: "KIMI_OCR_ENDPOINT", modelEnv: "KIMI_OCR_MODEL", want: "k3.1-pro-highspeed", newProvider: provider.NewKimiVisionProvider},
		{name: "coding", keyEnv: "KIMI_CODING_API_KEY", endpointEnv: "KIMI_CODING_OCR_ENDPOINT", modelEnv: "KIMI_CODING_OCR_MODEL", want: "k3.1-pro-highspeed", newProvider: provider.NewKimiCodingVisionProvider},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			var gotModel string
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				var body map[string]any
				_ = json.NewDecoder(r.Body).Decode(&body)
				gotModel = body["model"].(string)
				_, _ = io.WriteString(w, `{"choices":[{"message":{"content":"{\"text\":\"x\",\"latex\":\"x\"}"}}]}`)
			}))
			defer srv.Close()
			t.Setenv("OBJECT_STORAGE", "")
			t.Setenv(tc.keyEnv, "test-key")
			t.Setenv(tc.endpointEnv, srv.URL)
			t.Setenv(tc.modelEnv, "")
			if _, err := tc.newProvider().Recognize(t.Context(), visionImageServer(t).URL+"/q.png"); err != nil {
				t.Fatal(err)
			}
			if gotModel != tc.want {
				t.Fatalf("默认模型 = %q, want %s", gotModel, tc.want)
			}
		})
	}
}

func TestOpenAIVisionMissingAPIKey(t *testing.T) {
	t.Setenv("MOONSHOT_API_KEY", "")
	t.Setenv("KIMI_API_KEY", "")
	p := provider.NewKimiVisionProvider()
	if _, err := p.Recognize(t.Context(), "https://img.example.com/q.png"); err == nil {
		t.Fatal("缺少 API key 应返回错误")
	}
}

func TestOpenAIVisionObjectKeyWithoutS3(t *testing.T) {
	t.Setenv("OBJECT_STORAGE", "")
	p := provider.NewOpenAIVisionProvider("test", "https://api.example.com", "key", "vision")
	_, err := p.Recognize(t.Context(), "user-1/2026-10/abc.jpg")
	var retryable *provider.RetryableError
	if err == nil || errors.As(err, &retryable) {
		t.Fatalf("object_key 无 S3 配置应返回不可重试错误: %v", err)
	}
}
