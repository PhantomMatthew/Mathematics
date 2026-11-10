package server

import (
	"errors"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
)

// ---------- uploads（dev 对象存储，网关自实现，不调后端） ----------
//
// 生产路径是真实 OSS STS（openapi /uploads/sts 的 credential 是厂商临时凭证结构）；
// dev 实现：credential = {method: PUT, url}，客户端直传到网关自身的 /uploads/dev/{key...}。
// 鉴权 = Bearer JWT 验签后 sub（pkg/auth，与上游同一 JWT_SECRET）；
// X-User-Id 回退仅 AUTH_DEV_MODE 开发模式，见 uploads.CallerUserID。

// callerUserID 取验签后的调用者身份。
func (s *Server) callerUserID(r *http.Request) (string, error) {
	return uploads.CallerUserID(r, s.authMgr, s.devMode)
}

// POST /uploads/sts：签发 dev 直传凭证。
func (s *Server) handleUploadSTS(w http.ResponseWriter, r *http.Request) {
	userID, err := s.callerUserID(r)
	if err != nil {
		writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "缺少身份信息（Bearer JWT 或 X-User-Id）")
		return
	}
	var body struct {
		Purpose string `json:"purpose"`
		FileExt string `json:"file_ext"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	switch body.Purpose {
	case "mistake_image", "note_image", "avatar", "content_image":
	default:
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "purpose 必须是 mistake_image/note_image/avatar/content_image")
		return
	}
	// 头像：avatars/<user_id>/<uuid>.<jpg|png|webp>，≤1MB（PATCH /users/me 时由 user-svc 经 Stat 复核）
	var key string
	switch body.Purpose {
	case "avatar":
		key, err = storage.NewAvatarKey(userID, body.FileExt)
	case "content_image":
		key, err = uploads.NewContentObjectKey(userID, body.FileExt)
	default:
		key, err = uploads.NewObjectKey(userID, body.FileExt)
	}
	if err != nil {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", err.Error())
		return
	}
	// S3 模式：credential.url 为预签名 PUT（15min，离线 HMAC 签名），客户端直传对象存储；
	// endpoint 取对外形态（S3_PUBLIC_ENDPOINT 覆盖，缺省 S3_ENDPOINT），bucket 为真实桶名。
	if s.s3 != nil {
		presigned, err := s.s3.PresignPut(r.Context(), key, 15*time.Minute)
		if err != nil {
			writeError(w, r, http.StatusInternalServerError, "INTERNAL", "生成预签名 URL 失败")
			return
		}
		writeSTS(w, s.s3.PublicEndpoint(), s.s3.Bucket(), key, presigned, body.Purpose)
		return
	}
	endpoint := s.uploads.Endpoint()
	writeSTS(w, endpoint, "dev", key, endpoint+"/"+key, body.Purpose)
}

func writeSTS(w http.ResponseWriter, endpoint, bucket, key, putURL, purpose string) {
	resp := struct {
		Endpoint   string `json:"endpoint"`
		Bucket     string `json:"bucket"`
		ObjectKey  string `json:"object_key"`
		Credential struct {
			Method string `json:"method"`
			URL    string `json:"url"`
		} `json:"credential"`
		ExpiresAt   string `json:"expires_at"`
		MaxBytes    int64  `json:"max_bytes,omitempty"`
		ContentType string `json:"content_type,omitempty"`
	}{
		Endpoint:  endpoint,
		Bucket:    bucket,
		ObjectKey: key,
		ExpiresAt: time.Now().Add(15 * time.Minute).UTC().Format(time.RFC3339Nano),
	}
	resp.Credential.Method = "PUT"
	resp.Credential.URL = putURL
	if purpose == "avatar" {
		resp.MaxBytes = storage.MaxAvatarBytes
		resp.ContentType = storage.AvatarKeyContentType(key)
	}
	writeJSON(w, http.StatusOK, resp)
}

// PUT /uploads/dev/{key...}：落盘（10MB 上限、扩展名白名单、路径穿越与跨用户防护）。
// S3 模式下客户端应直传预签名 URL，本端点拒绝并提示（409 防误用）。
func (s *Server) handleUploadPut(w http.ResponseWriter, r *http.Request) {
	userID, err := s.callerUserID(r)
	if err != nil {
		writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "缺少身份信息（Bearer JWT 或 X-User-Id）")
		return
	}
	if s.s3 != nil {
		writeError(w, r, http.StatusConflict, "CONFLICT", "S3 模式请直传预签名 URL（POST /uploads/sts 返回的 credential.url）")
		return
	}
	key := r.PathValue("key")
	err = s.uploads.Write(userID, key, r.Body, r.ContentLength)
	switch {
	case err == nil:
		writeJSON(w, http.StatusOK, struct {
			ObjectKey string `json:"object_key"`
		}{ObjectKey: key})
	case errors.Is(err, uploads.ErrTooLarge):
		writeError(w, r, http.StatusRequestEntityTooLarge, "FILE_TOO_LARGE", "文件超过 10MB 上限")
	case strings.Contains(err.Error(), "首段"):
		writeError(w, r, http.StatusForbidden, "FORBIDDEN", err.Error())
	default:
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", err.Error())
	}
}

// GET /uploads/dev/{key...}：读取（客户端展示图用），Content-Type 按扩展名。
// S3 模式下由网关代理：鉴权 + 首段隔离校验不变，s3.Get 后流式回写。
func (s *Server) handleUploadGet(w http.ResponseWriter, r *http.Request) {
	userID, err := s.callerUserID(r)
	if err != nil {
		writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "缺少身份信息（Bearer JWT 或 X-User-Id）")
		return
	}
	key := r.PathValue("key")
	if strings.HasPrefix(key, "content/") {
		writeError(w, r, http.StatusNotFound, "NOT_FOUND", "content images are not served from /uploads/dev")
		return
	}
	if s.s3 != nil {
		s.proxyUploadGet(w, r, userID, key)
		return
	}
	data, ct, err := s.uploads.Read(userID, key)
	switch {
	case err == nil:
		w.Header().Set("Content-Type", ct)
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(data)
	case errors.Is(err, uploads.ErrNotFound):
		writeError(w, r, http.StatusNotFound, "NOT_FOUND", "对象不存在")
	case strings.Contains(err.Error(), "首段"):
		writeError(w, r, http.StatusForbidden, "FORBIDDEN", err.Error())
	default:
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", err.Error())
	}
}

// proxyUploadGet S3 模式的读取代理：首段隔离校验（与 local 同一套 ValidateKey），
// 命中后 s3.Get 流式回写。Content-Type 按 key 扩展名白名单推导（不透传对象元数据，
// 防直传时写入 text/html 造成同源 XSS），并加 nosniff 禁浏览器嗅探。
func (s *Server) proxyUploadGet(w http.ResponseWriter, r *http.Request, userID, key string) {
	if err := uploads.ValidateKey(userID, key); err != nil {
		if strings.Contains(err.Error(), "首段") {
			writeError(w, r, http.StatusForbidden, "FORBIDDEN", err.Error())
		} else {
			writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", err.Error())
		}
		return
	}
	rc, size, _, err := s.s3.Get(r.Context(), key)
	if err != nil {
		if storage.IsNotFound(err) {
			writeError(w, r, http.StatusNotFound, "NOT_FOUND", "对象不存在")
		} else {
			writeError(w, r, http.StatusBadGateway, "UPSTREAM_ERROR", "对象存储读取失败")
		}
		return
	}
	defer rc.Close()
	w.Header().Set("Content-Type", uploads.ContentTypeForKey(key))
	w.Header().Set("X-Content-Type-Options", "nosniff")
	if size >= 0 {
		w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	}
	w.WriteHeader(http.StatusOK)
	_, _ = io.Copy(w, rc)
}
