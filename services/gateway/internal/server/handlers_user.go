package server

import (
	"net/http"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// ---------- auth（登录类端点：上游鉴权白名单，不要求 Authorization） ----------

// POST /auth/sms-code → user.SendSmsCode；204。
func (s *Server) handleSendSmsCode(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Phone string `json:"phone"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if _, err := s.up.User.SendSmsCode(upstream.Context(r), &userv1.SendSmsCodeRequest{Phone: body.Phone}); err != nil {
		writeRPCError(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// POST /auth/login → user.Login；200 TokenPair。
// 注销冷静期内返回 409 ACCOUNT_COOLING（可恢复信号，验证码未被消费），
// 客户端确认后以同一验证码带 confirm_restore=true 重试。
func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Phone          string `json:"phone"`
		Code           string `json:"code"`
		DeviceID       string `json:"device_id"`
		ConfirmRestore bool   `json:"confirm_restore"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	resp, err := s.up.User.Login(upstream.Context(r), &userv1.LoginRequest{
		Phone:          body.Phone,
		Code:           body.Code,
		DeviceId:       body.DeviceID,
		ConfirmRestore: body.ConfirmRestore,
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, tokenPairDTO(resp))
}

// POST /auth/refresh → user.RefreshToken（refresh token 轮换）；200 TokenPair。
func (s *Server) handleRefresh(w http.ResponseWriter, r *http.Request) {
	var body struct {
		RefreshToken string `json:"refresh_token"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	resp, err := s.up.User.RefreshToken(upstream.Context(r), &userv1.RefreshTokenRequest{RefreshToken: body.RefreshToken})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, tokenPairDTO(resp))
}

// POST /auth/logout → user.Logout；204。
func (s *Server) handleLogout(w http.ResponseWriter, r *http.Request) {
	if _, err := s.up.User.Logout(upstream.Context(r), &userv1.LogoutRequest{}); err != nil {
		writeRPCError(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// ---------- users ----------

// GET /users/me → user.GetMe；200 User（protojson 直出，字段全标量，snake_case）。
func (s *Server) handleGetMe(w http.ResponseWriter, r *http.Request) {
	resp, err := s.up.User.GetMe(upstream.Context(r), &userv1.GetMeRequest{})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, pjRaw(resp))
}

// PATCH /users/me → user.UpdateMe（昵称/年级/头像，字段缺省即不改）。
func (s *Server) handleUpdateMe(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Nickname  *string `json:"nickname"`
		Grade     *int32  `json:"grade"`
		AvatarURL *string `json:"avatar_url"` // 已废弃：user-svc 拒绝新写入（400），仅为返回明确错误而透传
		AvatarKey *string `json:"avatar_key"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	resp, err := s.up.User.UpdateMe(upstream.Context(r), &userv1.UpdateMeRequest{
		Nickname:  body.Nickname,
		Grade:     body.Grade,
		AvatarUrl: body.AvatarURL,
		AvatarKey: body.AvatarKey,
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, pjRaw(resp))
}
