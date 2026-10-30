package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc"
)

type analyticsGatewayRPC struct {
	mistakev1.MistakeServiceClient
	operation string
	body      map[string]any
	calls     int
}

func (c *analyticsGatewayRPC) Notebook(_ context.Context, req *mistakev1.NotebookRequest, _ ...grpc.CallOption) (*mistakev1.NotebookResponse, error) {
	c.operation, c.calls = req.Operation, c.calls+1
	if err := json.Unmarshal(req.Payload, &c.body); err != nil {
		return nil, err
	}
	return &mistakev1.NotebookResponse{Payload: []byte(`{"status":"ok"}`)}, nil
}

func TestLearningGatewayAuthenticatesAndPreservesPrivacyContracts(t *testing.T) {
	manager := auth.NewManager(captureTestSecret, "mistake-app")
	token, _, _, err := manager.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	reportID, requestID, deviceID := uuid.NewString(), uuid.NewString(), uuid.NewString()
	for _, test := range []struct {
		name, method, path, body, operation string
		auth                                bool
		want                                int
		fields                              map[string]any
	}{
		{"anonymous", "GET", "/learning/analytics/preferences", "", "", false, 401, nil},
		{"tutor creation", "POST", "/learning/tutor/sessions", `{"id":"` + reportID + `","opt_in":true,"sources":[]}`, "learning.tutor.create", true, 200, map[string]any{"id": reportID, "opt_in": true}},
		{"tutor path overrides body", "POST", "/learning/tutor/sessions/" + reportID + "/messages", `{"id":"` + deviceID + `","request_id":"` + requestID + `","message":"hint"}`, "learning.tutor.send", true, 200, map[string]any{"id": reportID, "request_id": requestID}},
		{"assessment transcript", "POST", "/learning/assessments/" + reportID + "/transcription", `{"text":"step","confirmed":true}`, "learning.assessment.transcription", true, 200, map[string]any{"id": reportID, "confirmed": true}},
		{"delete assisted data", "DELETE", "/learning/assessments", "", "learning.assessment.delete-all", true, 200, nil},
		{"anonymous session", "GET", "/learning/sessions/current", "", "", false, 401, nil},
		{"current session", "GET", "/learning/sessions/current", "", "learning.session.current", true, 200, nil},
		{"start session", "POST", "/learning/sessions", `{"id":"` + reportID + `","device_id":"` + deviceID + `","goal":"Review","work_minutes":25,"break_minutes":5,"reminders_enabled":true,"time_zone":"UTC"}`, "learning.session.start", true, 200, map[string]any{"id": reportID, "device_id": deviceID, "work_minutes": float64(25), "reminders_enabled": true}},
		{"session view", "GET", "/learning/sessions/" + reportID, "", "learning.session.get", true, 200, map[string]any{"id": reportID}},
		{"heartbeat", "POST", "/learning/sessions/" + reportID + "/heartbeat", `{"device_id":"` + deviceID + `","expected_revision":2}`, "learning.session.heartbeat", true, 200, map[string]any{"id": reportID, "device_id": deviceID, "expected_revision": float64(2)}},
		{"session command path", "POST", "/learning/sessions/" + reportID + "/commands", `{"id":"` + uuid.NewString() + `","request_id":"` + requestID + `","action":"pause","expected_revision":3,"device_id":"` + deviceID + `"}`, "learning.session.command", true, 200, map[string]any{"id": reportID, "request_id": requestID, "action": "pause", "expected_revision": float64(3)}},
		{"delete sessions", "DELETE", "/learning/sessions/data", "{}", "learning.session.delete", true, 200, nil},
		{"preferences", "GET", "/learning/analytics/preferences", "", "learning.analytics.preferences.get", true, 200, nil},
		{"enable", "PUT", "/learning/analytics/preferences", `{"enabled":true,"expected_revision":0}`, "learning.analytics.preferences.update", true, 200, map[string]any{"enabled": true, "expected_revision": float64(0)}},
		{"event-purpose consent", "PUT", "/learning/analytics/preferences", `{"enabled":true,"expected_revision":1,"events_policy_version":"material-open-v1"}`, "learning.analytics.preferences.update", true, 200, map[string]any{"events_policy_version": "material-open-v1"}},
		{"anonymous events", "POST", "/learning/analytics/events", `{}`, "", false, 401, nil},
		{"event batch", "POST", "/learning/analytics/events", `{"device_id":"` + deviceID + `","consent_revision":2,"events":[]}`, "learning.analytics.events.record", true, 200, map[string]any{"device_id": deviceID, "consent_revision": float64(2)}},
		{"event export", "GET", "/learning/analytics/events?limit=20&cursor=" + requestID, "", "learning.analytics.events.list", true, 200, map[string]any{"limit": float64(20), "cursor": requestID}},
		{"event forged owner", "GET", "/learning/analytics/events?user_id=" + reportID, "", "", true, 400, nil},
		{"window", "GET", "/learning/analytics?days=30", "", "learning.analytics.get", true, 200, map[string]any{"days": float64(30)}},
		{"duplicate window", "GET", "/learning/analytics?days=7&days=30", "", "", true, 400, nil},
		{"forged owner", "GET", "/learning/analytics?user_id=" + uuid.NewString(), "", "", true, 400, nil},
		{"feedback", "POST", "/learning/analytics/recommendations/feedback", `{"id":"` + requestID + `","recommendation_id":"rule-source","response":"dismiss"}`, "learning.analytics.feedback", true, 200, map[string]any{"id": requestID, "response": "dismiss"}},
		{"feedback export", "GET", "/learning/analytics/recommendations/feedback?limit=20", "", "learning.analytics.feedback.list", true, 200, map[string]any{"limit": float64(20)}},
		{"delete derived", "DELETE", "/learning/analytics/data", "{}", "learning.analytics.delete", true, 200, nil},
		{"subscription", "GET", "/learning/reports/subscription", "", "learning.report.subscription.get", true, 200, nil},
		{"subscribe", "PUT", "/learning/reports/subscription", `{"weekly":true,"monthly":false,"time_zone":"Asia/Shanghai","expected_revision":2}`, "learning.report.subscription.update", true, 200, map[string]any{"weekly": true, "monthly": false, "expected_revision": float64(2)}},
		{"reports", "GET", "/learning/reports?limit=20&cursor=" + reportID, "", "learning.report.list", true, 200, map[string]any{"limit": float64(20), "cursor": reportID}},
		{"report path", "GET", "/learning/reports/" + reportID, `{"id":"` + uuid.NewString() + `"}`, "learning.report.get", true, 200, map[string]any{"id": reportID}},
	} {
		t.Run(test.name, func(t *testing.T) {
			rpc := &analyticsGatewayRPC{}
			s := &Server{up: &upstream.Clients{Mistake: rpc}, authMgr: manager, mux: http.NewServeMux()}
			s.registerLearningCoordinationRoutes()
			req := httptest.NewRequest(test.method, test.path, strings.NewReader(test.body))
			if test.auth {
				req.Header.Set("Authorization", "Bearer "+token)
			}
			rec := httptest.NewRecorder()
			s.Handler().ServeHTTP(rec, req)
			if rec.Code != test.want || rec.Header().Get("Cache-Control") != "no-store" {
				t.Fatalf("status/cache: %d %v %s", rec.Code, rec.Header(), rec.Body)
			}
			if test.want != http.StatusOK {
				if rpc.calls != 0 {
					t.Fatal("invalid request reached analysis backend")
				}
				return
			}
			if rpc.operation != test.operation || rpc.calls != 1 {
				t.Fatalf("wrong operation: %q, calls=%d", rpc.operation, rpc.calls)
			}
			for key, want := range test.fields {
				if rpc.body[key] != want {
					t.Fatalf("field %s: got %v, want %v", key, rpc.body[key], want)
				}
			}
		})
	}
}
