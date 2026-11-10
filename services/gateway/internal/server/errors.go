package server

import (
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"regexp"
	"strconv"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// internalErrorMessage 内部错误（Internal/Unknown/DataLoss 及非 gRPC 错误）的统一对外文案：
// 不透传 pgx SQL/表名/约束名等内部细节，原始 message 只进网关日志（带 request_id 关联）。
const internalErrorMessage = "服务内部错误"

// errorBody 统一错误体（openapi.yaml: Error，扁平结构）。
// 注意：虽然任务约定提到过 {"error":{...}} 包络，但 openapi Error schema 本身是扁平的
// {code, message, request_id}，且两端客户端都按扁平解析（iOS ErrorBody / Android ApiError），
// 410 还要求顶层带 min_available_seq（SYNC_PROTOCOL.md §8.2）——以客户端为准，用扁平结构。
type errorBody struct {
	Code            string `json:"code"`
	Message         string `json:"message"`
	RequestID       string `json:"request_id"`
	MinAvailableSeq *int64 `json:"min_available_seq,omitempty"`
	// RetryAfterS 仅 409 REJOIN_COOLDOWN：距可重新入班的剩余秒数（同时设 Retry-After 头）。
	RetryAfterS *int64 `json:"retry_after_s,omitempty"`
}

var retryAfterRe = regexp.MustCompile(`\s*retry_after_s=(\d+)`)

var minSeqRe = regexp.MustCompile(`min_available_seq=(\d+)`)
var codePrefixRe = regexp.MustCompile(`^([A-Z][A-Z0-9_]+)(?::\s*|\s+)(.*)$`)

// splitPrefix 解析服务端错误消息约定前缀："CODE: 人类可读消息"
// （例 services/user 的 "CODE_INVALID: 验证码错误"）；也有空格分隔形式
// "CURSOR_EXPIRED min_available_seq=N"。无前缀时 code 为空。
func splitPrefix(msg string) (code, text string) {
	if m := codePrefixRe.FindStringSubmatch(msg); m != nil {
		return m[1], m[2]
	}
	return "", msg
}

// writeError 输出统一错误体。
func writeError(w http.ResponseWriter, r *http.Request, httpStatus int, code, message string) {
	writeJSON(w, httpStatus, errorBody{Code: code, Message: message, RequestID: requestID(r)})
}

// writeCursorExpired 410：游标过期（SYNC_PROTOCOL.md §8.2），body 带 min_available_seq
// （iOS APIError.cursorExpired / Android CursorExpiredException 都按顶层字段解析）。
func writeCursorExpired(w http.ResponseWriter, r *http.Request, minSeq int64) {
	writeJSON(w, http.StatusGone, errorBody{
		Code:            "CURSOR_EXPIRED",
		Message:         "游标过期，需全量重建",
		RequestID:       requestID(r),
		MinAvailableSeq: &minSeq,
	})
}

// writeRPCError gRPC status → HTTP + 统一错误体（映射表见 ARCHITECTURE/openapi 约定）。
// Internal/Unknown/DataLoss 统一收口为固定文案（细节只进日志）；带 "CODE: 消息" 前缀的
// 业务错误（FailedPrecondition/InvalidArgument 等）保持原样透传。
func writeRPCError(w http.ResponseWriter, r *http.Request, err error) {
	st, ok := status.FromError(err)
	if !ok {
		log.Printf("gateway non-gRPC error (request_id=%s): %v", requestID(r), err)
		writeError(w, r, http.StatusInternalServerError, "INTERNAL", internalErrorMessage)
		return
	}
	code, msg := splitPrefix(st.Message())
	if code == "" {
		code = grpcCodeName(st.Code()) // 无前缀时用 gRPC code 名（如 "INTERNAL"、"NOT_FOUND"）
	}
	if msg == "" {
		msg = code
	}

	switch st.Code() {
	case codes.InvalidArgument:
		writeError(w, r, http.StatusBadRequest, code, msg)
	case codes.Unauthenticated:
		writeError(w, r, http.StatusUnauthorized, code, msg)
	case codes.PermissionDenied:
		writeError(w, r, http.StatusForbidden, code, msg)
	case codes.NotFound:
		writeError(w, r, http.StatusNotFound, code, msg)
	case codes.FailedPrecondition, codes.OutOfRange:
		// mistake/review/practice 的 SyncPull 游标过期：实际实现用 FailedPrecondition
		// 携带 "CURSOR_EXPIRED min_available_seq=N"（保留 OutOfRange 分支兼容未来实现）。
		if code == "CURSOR_EXPIRED" {
			writeCursorExpired(w, r, parseMinSeq(st.Message()))
			return
		}
		if code == "ASSIGNMENT_ANSWER_SHARE_REQUIRED" {
			writeError(w, r, http.StatusPreconditionFailed, code, msg)
			return
		}
		writeError(w, r, http.StatusConflict, code, msg)
	case codes.AlreadyExists, codes.Aborted:
		if m := retryAfterRe.FindStringSubmatch(msg); m != nil {
			secs, _ := strconv.ParseInt(m[1], 10, 64)
			w.Header().Set("Retry-After", m[1])
			writeJSON(w, http.StatusConflict, errorBody{Code: code, Message: retryAfterRe.ReplaceAllString(msg, ""), RequestID: requestID(r), RetryAfterS: &secs})
			return
		}
		writeError(w, r, http.StatusConflict, code, msg)
	case codes.ResourceExhausted:
		switch code {
		case "BATCH_TOO_LARGE":
			writeError(w, r, http.StatusRequestEntityTooLarge, code, msg)
		case "QUOTA_EXCEEDED":
			// 402 = 配额超限（iOS APIError.quotaExceeded）
			writeError(w, r, http.StatusPaymentRequired, code, msg)
		default:
			if m := retryAfterRe.FindStringSubmatch(msg); m != nil {
				secs, _ := strconv.ParseInt(m[1], 10, 64)
				w.Header().Set("Retry-After", m[1])
				writeJSON(w, http.StatusTooManyRequests, errorBody{Code: code, Message: retryAfterRe.ReplaceAllString(msg, ""), RequestID: requestID(r), RetryAfterS: &secs})
				return
			}
			writeError(w, r, http.StatusTooManyRequests, code, msg)
		}
	case codes.Unavailable:
		writeError(w, r, http.StatusServiceUnavailable, code, msg)
	case codes.DeadlineExceeded:
		writeError(w, r, http.StatusGatewayTimeout, code, msg)
	case codes.Internal, codes.Unknown, codes.DataLoss:
		// 内部错误收口：固定文案对外（即便 message 带 CODE 前缀也不透传），原文进日志。
		log.Printf("gateway upstream internal error (request_id=%s, grpc_code=%s): %s",
			requestID(r), st.Code(), st.Message())
		writeError(w, r, http.StatusInternalServerError, grpcCodeName(st.Code()), internalErrorMessage)
	default: // Unimplemented / Canceled ...
		writeError(w, r, http.StatusInternalServerError, code, msg)
	}
}

// grpcCodeName 返回带下划线的规范 gRPC code 名（codes.Code.String() 是 "NotFound" 驼峰，
// 客户端/协议约定用 "NOT_FOUND"）。
func grpcCodeName(c codes.Code) string {
	switch c {
	case codes.Canceled:
		return "CANCELED"
	case codes.Unknown:
		return "UNKNOWN"
	case codes.InvalidArgument:
		return "INVALID_ARGUMENT"
	case codes.DeadlineExceeded:
		return "DEADLINE_EXCEEDED"
	case codes.NotFound:
		return "NOT_FOUND"
	case codes.AlreadyExists:
		return "ALREADY_EXISTS"
	case codes.PermissionDenied:
		return "PERMISSION_DENIED"
	case codes.ResourceExhausted:
		return "RESOURCE_EXHAUSTED"
	case codes.FailedPrecondition:
		return "FAILED_PRECONDITION"
	case codes.Aborted:
		return "ABORTED"
	case codes.OutOfRange:
		return "OUT_OF_RANGE"
	case codes.Unimplemented:
		return "UNIMPLEMENTED"
	case codes.Internal:
		return "INTERNAL"
	case codes.Unavailable:
		return "UNAVAILABLE"
	case codes.DataLoss:
		return "DATA_LOSS"
	case codes.Unauthenticated:
		return "UNAUTHENTICATED"
	default:
		return "UNKNOWN"
	}
}

// parseMinSeq 从 "CURSOR_EXPIRED min_available_seq=8842" 提取序号。
func parseMinSeq(msg string) int64 {
	if m := minSeqRe.FindStringSubmatch(msg); m != nil {
		if n, err := strconv.ParseInt(m[1], 10, 64); err == nil {
			return n
		}
	}
	return 0
}

// decodeJSON 解析请求体（限制 1MB；uploads 端点不走这里）。失败已写 400 响应。
func decodeJSON(w http.ResponseWriter, r *http.Request, v any) bool {
	if r.Body == nil {
		return true
	}
	defer r.Body.Close()
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20))
	if err := dec.Decode(v); err != nil && !errors.Is(err, io.EOF) {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "请求体不是合法 JSON: "+err.Error())
		return false
	}
	return true
}
