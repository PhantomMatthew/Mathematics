package server

import (
	"net/http"

	notificationv1 "github.com/phantommatthew/mathematics/gen/notification/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

var pushPlatforms = map[string]bool{
	"ios": true, "android": true, "macos": true, "windows": true, "fcm_ios": true,
}

func (s *Server) handleRegisterPushToken(w http.ResponseWriter, r *http.Request) {
	var body struct {
		DeviceID string `json:"device_id"`
		Platform string `json:"platform"`
		Token    string `json:"token"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if body.DeviceID == "" || body.Token == "" || !pushPlatforms[body.Platform] {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "device_id、platform、token 无效")
		return
	}
	_, err := s.up.Notification.RegisterPushToken(upstream.Context(r), &notificationv1.RegisterPushTokenRequest{
		DeviceId: body.DeviceID,
		Platform: body.Platform,
		Token:    body.Token,
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) handleUnregisterPushToken(w http.ResponseWriter, r *http.Request) {
	deviceID := r.URL.Query().Get("device_id")
	platform := r.URL.Query().Get("platform")
	if deviceID == "" || !pushPlatforms[platform] {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "device_id、platform 无效")
		return
	}
	_, err := s.up.Notification.UnregisterPushToken(upstream.Context(r), &notificationv1.UnregisterPushTokenRequest{
		DeviceId: deviceID,
		Platform: platform,
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
