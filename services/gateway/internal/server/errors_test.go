package server

// 错误映射测试（H3 内部错误收口）：
//   - Internal/Unknown/DataLoss 统一返回固定文案「服务内部错误」（HTTP 500），
//     原始 message（pgx SQL/表名/约束名等）不透传、只进网关日志（带 request_id）
//   - 带 "CODE: 消息" 前缀的业务错误（FailedPrecondition/InvalidArgument 等）原样透传
//   - 非 gRPC 错误同样收口
//   - 错误体 request_id 与 X-Request-Id 响应头一致

import (
	"bytes"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// callWriteRPCError 经 requestIDMiddleware 调 writeRPCError，返回响应与解码后的错误体。
func callWriteRPCError(t *testing.T, err error) (*httptest.ResponseRecorder, errorBody) {
	t.Helper()
	h := requestIDMiddleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		writeRPCError(w, r, err)
	}))
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/x", nil))
	var body errorBody
	if uerr := json.Unmarshal(rec.Body.Bytes(), &body); uerr != nil {
		t.Fatalf("decode error body: %v (raw %s)", uerr, rec.Body)
	}
	return rec, body
}

// Internal/Unknown/DataLoss：内部细节不透传客户端。
func TestWriteRPCErrorInternalRedacted(t *testing.T) {
	secret := `pq: relation "sms_codes" does not exist (SQLSTATE 42P01)`
	cases := []struct {
		grpcCode codes.Code
		wantName string
	}{
		{codes.Internal, "INTERNAL"},
		{codes.Unknown, "UNKNOWN"},
		{codes.DataLoss, "DATA_LOSS"},
	}
	for _, tc := range cases {
		rec, body := callWriteRPCError(t, status.Error(tc.grpcCode, secret))
		if rec.Code != http.StatusInternalServerError {
			t.Fatalf("%s: status = %d, want 500", tc.wantName, rec.Code)
		}
		if body.Code != tc.wantName || body.Message != "服务内部错误" {
			t.Fatalf("%s: 错误体不符: %+v", tc.wantName, body)
		}
		if strings.Contains(rec.Body.String(), secret) {
			t.Fatalf("%s: 响应体泄露内部细节: %s", tc.wantName, rec.Body)
		}
		if body.RequestID == "" || body.RequestID != rec.Header().Get("X-Request-Id") {
			t.Fatalf("%s: request_id 与 X-Request-Id 不一致: body=%q header=%q",
				tc.wantName, body.RequestID, rec.Header().Get("X-Request-Id"))
		}
	}
}

// Internal 即便带 CODE 前缀也收口（Internal 类不是可透传的业务错误）。
func TestWriteRPCErrorInternalWithCodePrefixRedacted(t *testing.T) {
	rec, body := callWriteRPCError(t, status.Error(codes.Internal, "SOME_CODE: pg: unique constraint users_phone_key"))
	if rec.Code != http.StatusInternalServerError {
		t.Fatalf("status = %d, want 500", rec.Code)
	}
	if body.Code != "INTERNAL" || body.Message != "服务内部错误" {
		t.Fatalf("带前缀的 Internal 也应收口: %+v", body)
	}
	if strings.Contains(rec.Body.String(), "users_phone_key") {
		t.Fatalf("响应体泄露约束名: %s", rec.Body)
	}
}

// 带 CODE 前缀的业务错误保持原样透传。
func TestWriteRPCErrorBusinessCodesPassthrough(t *testing.T) {
	cases := []struct {
		grpcCode codes.Code
		msg      string
		wantHTTP int
		wantCode string
		wantMsg  string
	}{
		{codes.InvalidArgument, "VALIDATION_FAILED: 参数错误", 400, "VALIDATION_FAILED", "参数错误"},
		{codes.FailedPrecondition, "ACCOUNT_COOLING: 注销冷静期内", 409, "ACCOUNT_COOLING", "注销冷静期内"},
		{codes.FailedPrecondition, "ASSIGNMENT_ANSWER_SHARE_REQUIRED: 学生尚未同意分享答案", 412, "ASSIGNMENT_ANSWER_SHARE_REQUIRED", "学生尚未同意分享答案"},
		{codes.ResourceExhausted, "QUOTA_EXCEEDED: 今日次数用尽", 402, "QUOTA_EXCEEDED", "今日次数用尽"},
	}
	for _, tc := range cases {
		rec, body := callWriteRPCError(t, status.Error(tc.grpcCode, tc.msg))
		if rec.Code != tc.wantHTTP {
			t.Fatalf("%s: status = %d, want %d", tc.msg, rec.Code, tc.wantHTTP)
		}
		if body.Code != tc.wantCode || body.Message != tc.wantMsg {
			t.Fatalf("%s: 业务错误应原样透传: %+v", tc.msg, body)
		}
	}
}

// 催交限流：429 + retry_after_s 字段 + Retry-After 头，消息里的内部标记被剥离。
func TestWriteRPCErrorNudgeTooSoon(t *testing.T) {
	rec, body := callWriteRPCError(t, status.Error(codes.ResourceExhausted, "NUDGE_TOO_SOON: 催交过于频繁 retry_after_s=120"))
	if rec.Code != 429 || body.Code != "NUDGE_TOO_SOON" || body.RetryAfterS == nil || *body.RetryAfterS != 120 {
		t.Fatalf("nudge: %d %+v", rec.Code, body)
	}
	if rec.Header().Get("Retry-After") != "120" || strings.Contains(body.Message, "retry_after_s") {
		t.Fatalf("header/message: %q %q", rec.Header().Get("Retry-After"), body.Message)
	}
}

// 退班冷却：409 + retry_after_s 字段 + Retry-After 头，消息里的内部标记被剥离。
func TestWriteRPCErrorRejoinCooldown(t *testing.T) {
	rec, body := callWriteRPCError(t, status.Error(codes.AlreadyExists, "REJOIN_COOLDOWN: 退班后需等待冷却期 retry_after_s=3600"))
	if rec.Code != 409 || body.Code != "REJOIN_COOLDOWN" || body.RetryAfterS == nil || *body.RetryAfterS != 3600 {
		t.Fatalf("cooldown: %d %+v", rec.Code, body)
	}
	if rec.Header().Get("Retry-After") != "3600" || strings.Contains(body.Message, "retry_after_s") {
		t.Fatalf("header/message: %q %q", rec.Header().Get("Retry-After"), body.Message)
	}
}

// 非 gRPC 错误（如网络错误）同样收口，err.Error() 不进响应体。
func TestWriteRPCErrorNonGRPCRedacted(t *testing.T) {
	rec, body := callWriteRPCError(t, errors.New("dial tcp 10.0.0.1:5432: connection refused"))
	if rec.Code != http.StatusInternalServerError {
		t.Fatalf("status = %d, want 500", rec.Code)
	}
	if body.Code != "INTERNAL" || body.Message != "服务内部错误" {
		t.Fatalf("非 gRPC 错误应收口: %+v", body)
	}
	if strings.Contains(rec.Body.String(), "10.0.0.1") {
		t.Fatalf("响应体泄露内部地址: %s", rec.Body)
	}
}

// 内部错误原文进网关日志，且带 request_id 关联。
func TestWriteRPCErrorInternalLoggedWithRequestID(t *testing.T) {
	var buf bytes.Buffer
	old := log.Writer()
	log.SetOutput(&buf)
	defer log.SetOutput(old)

	secret := `pq: duplicate key value violates unique constraint "users_phone_key"`
	rec, body := callWriteRPCError(t, status.Error(codes.Internal, secret))

	out := buf.String()
	if !strings.Contains(out, secret) {
		t.Fatalf("日志应含原始错误详情: %s", out)
	}
	if !strings.Contains(out, "request_id="+body.RequestID) {
		t.Fatalf("日志应带 request_id 关联（%q）: %s", body.RequestID, out)
	}
	if strings.Contains(rec.Body.String(), secret) {
		t.Fatalf("响应体不应含原始错误: %s", rec.Body)
	}
}
