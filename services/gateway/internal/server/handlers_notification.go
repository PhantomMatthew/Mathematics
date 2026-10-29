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

type restQuietHours struct {
	Start    string `json:"start"`
	End      string `json:"end"`
	Timezone string `json:"timezone"`
}

type restNotificationPrefs struct {
	Categories map[string]bool `json:"categories"`
	QuietHours *restQuietHours `json:"quiet_hours"`
	UpdatedAt  *string         `json:"updated_at"`
}

func notificationPrefsDTO(p *notificationv1.NotificationPreferences) restNotificationPrefs {
	out := restNotificationPrefs{Categories: p.GetCategories()}
	if q := p.GetQuietHours(); q != nil {
		out.QuietHours = &restQuietHours{Start: q.Start, End: q.End, Timezone: q.Timezone}
	}
	if p.GetUpdatedAt() != nil {
		s := rfc3339(p.GetUpdatedAt())
		out.UpdatedAt = &s
	}
	return out
}

// GET /notifications/preferences
func (s *Server) handleGetNotificationPreferences(w http.ResponseWriter, r *http.Request) {
	resp, err := s.up.Notification.GetPreferences(upstream.Context(r), &notificationv1.GetPreferencesRequest{})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, notificationPrefsDTO(resp))
}

// PUT /notifications/preferences：整体替换；类别 / 时间 / 时区的详细校验在 notification-svc，
// 这里只拦截 JSON 类型错误并给出明确错误码。
func (s *Server) handleUpdateNotificationPreferences(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Categories map[string]any `json:"categories"`
		QuietHours *struct {
			Start    any `json:"start"`
			End      any `json:"end"`
			Timezone any `json:"timezone"`
		} `json:"quiet_hours"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	req := &notificationv1.UpdatePreferencesRequest{Categories: make(map[string]bool, len(body.Categories))}
	for k, v := range body.Categories {
		b, ok := v.(bool)
		if !ok {
			writeError(w, r, http.StatusBadRequest, "INVALID_CATEGORY_VALUE", "categories."+k+" 必须是布尔值")
			return
		}
		req.Categories[k] = b
	}
	if q := body.QuietHours; q != nil {
		var strs [3]string
		for i, f := range []struct {
			v           any
			code, field string
		}{
			{q.Start, "INVALID_QUIET_TIME", "start"},
			{q.End, "INVALID_QUIET_TIME", "end"},
			{q.Timezone, "INVALID_TIMEZONE", "timezone"},
		} {
			if f.v == nil {
				continue // 缺失字段交给服务端报 INVALID_QUIET_HOURS
			}
			s, ok := f.v.(string)
			if !ok {
				writeError(w, r, http.StatusBadRequest, f.code, "quiet_hours."+f.field+" 必须是字符串")
				return
			}
			strs[i] = s
		}
		req.QuietHours = &notificationv1.QuietHours{Start: strs[0], End: strs[1], Timezone: strs[2]}
	}
	resp, err := s.up.Notification.UpdatePreferences(upstream.Context(r), req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, notificationPrefsDTO(resp))
}
