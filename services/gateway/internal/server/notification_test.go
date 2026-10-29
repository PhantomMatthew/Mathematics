package server_test

import (
	"context"
	"net/http"
	"strings"
	"sync"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"

	notificationv1 "github.com/phantommatthew/mathematics/gen/notification/v1"
)

type fakeNotificationSvc struct {
	notificationv1.UnimplementedNotificationServiceServer
	mu            sync.Mutex
	registerReq   *notificationv1.RegisterPushTokenRequest
	unregisterReq *notificationv1.UnregisterPushTokenRequest
	lastMD        metadata.MD
	unregisterErr error
	prefsReq      *notificationv1.UpdatePreferencesRequest
	prefsErr      error
}

func (f *fakeNotificationSvc) GetPreferences(ctx context.Context, _ *notificationv1.GetPreferencesRequest) (*notificationv1.NotificationPreferences, error) {
	return &notificationv1.NotificationPreferences{
		Categories: map[string]bool{"review": true, "assignment": true, "system": true},
	}, nil
}

func (f *fakeNotificationSvc) UpdatePreferences(ctx context.Context, req *notificationv1.UpdatePreferencesRequest) (*notificationv1.NotificationPreferences, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.prefsReq = req
	if f.prefsErr != nil {
		return nil, f.prefsErr
	}
	return &notificationv1.NotificationPreferences{Categories: req.Categories, QuietHours: req.QuietHours}, nil
}

func (f *fakeNotificationSvc) RegisterPushToken(ctx context.Context, req *notificationv1.RegisterPushTokenRequest) (*notificationv1.RegisterPushTokenResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.registerReq = req
	f.lastMD, _ = metadata.FromIncomingContext(ctx)
	return &notificationv1.RegisterPushTokenResponse{}, nil
}

func (f *fakeNotificationSvc) UnregisterPushToken(ctx context.Context, req *notificationv1.UnregisterPushTokenRequest) (*notificationv1.UnregisterPushTokenResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.unregisterReq = req
	f.lastMD, _ = metadata.FromIncomingContext(ctx)
	if f.unregisterErr != nil {
		return nil, f.unregisterErr
	}
	return &notificationv1.UnregisterPushTokenResponse{}, nil
}

func newNotificationGateway(t *testing.T, svc *fakeNotificationSvc) http.Handler {
	t.Helper()
	return newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{}, svc)
}

func TestRegisterPushTokenForwardsFieldsAndIdentity(t *testing.T) {
	svc := &fakeNotificationSvc{}
	h := newNotificationGateway(t, svc)
	deviceID := "018f3c2a-0000-7000-8000-0000000000d1"

	rec := doReq(t, h, http.MethodPut, "/notifications/push-token",
		[]byte(`{"device_id":"`+deviceID+`","platform":"ios","token":"apns-token"}`), syncHeaders)

	if rec.Code != http.StatusNoContent {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if svc.registerReq.GetDeviceId() != deviceID || svc.registerReq.GetPlatform() != "ios" || svc.registerReq.GetToken() != "apns-token" {
		t.Fatalf("register request = %+v", svc.registerReq)
	}
	if got := svc.lastMD.Get("authorization"); len(got) != 1 || got[0] != "Bearer test-token" {
		t.Fatalf("authorization metadata = %v", got)
	}
	if got := svc.lastMD.Get("x-user-id"); len(got) != 1 || got[0] != syncHeaders["X-User-Id"] {
		t.Fatalf("x-user-id metadata = %v", got)
	}
}

func TestRegisterFlutterIOSPushToken(t *testing.T) {
	svc := &fakeNotificationSvc{}
	h := newNotificationGateway(t, svc)
	deviceID := "018f3c2a-0000-7000-8000-0000000000d2"
	rec := doReq(t, h, http.MethodPut, "/notifications/push-token",
		[]byte(`{"device_id":"`+deviceID+`","platform":"fcm_ios","token":"fcm-token"}`), syncHeaders)
	if rec.Code != http.StatusNoContent || svc.registerReq.GetPlatform() != "fcm_ios" {
		t.Fatalf("status = %d, request = %+v", rec.Code, svc.registerReq)
	}
}

func TestRegisterPushTokenRejectsInvalidInputWithoutRPC(t *testing.T) {
	svc := &fakeNotificationSvc{}
	h := newNotificationGateway(t, svc)
	for _, body := range []string{
		`{"device_id":"","platform":"ios","token":"token"}`,
		`{"device_id":"018f3c2a-0000-7000-8000-0000000000d1","platform":"desktop","token":"token"}`,
		`{"device_id":"018f3c2a-0000-7000-8000-0000000000d1","platform":"ios","token":""}`,
	} {
		rec := doReq(t, h, http.MethodPut, "/notifications/push-token", []byte(body), syncHeaders)
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("status = %d for %s", rec.Code, body)
		}
	}
	if svc.registerReq != nil {
		t.Fatalf("invalid input reached RPC: %+v", svc.registerReq)
	}
}

func TestUnregisterPushTokenAndNotFoundMapping(t *testing.T) {
	svc := &fakeNotificationSvc{}
	h := newNotificationGateway(t, svc)
	deviceID := "018f3c2a-0000-7000-8000-0000000000d1"
	path := "/notifications/push-token?device_id=" + deviceID + "&platform=ios"

	rec := doReq(t, h, http.MethodDelete, path, nil, syncHeaders)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if svc.unregisterReq.GetDeviceId() != deviceID || svc.unregisterReq.GetPlatform() != "ios" {
		t.Fatalf("unregister request = %+v", svc.unregisterReq)
	}

	svc.unregisterErr = status.Error(codes.NotFound, "push token not found")
	rec = doReq(t, h, http.MethodDelete, path, nil, syncHeaders)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("not found status = %d, body = %s", rec.Code, rec.Body.String())
	}

	rec = doReq(t, h, http.MethodDelete, "/notifications/push-token?device_id=&platform=unknown", nil, syncHeaders)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("invalid query status = %d", rec.Code)
	}
}

func TestNotificationPreferencesRoundTrip(t *testing.T) {
	svc := &fakeNotificationSvc{}
	h := newNotificationGateway(t, svc)

	rec := doReq(t, h, http.MethodGet, "/notifications/preferences", nil, syncHeaders)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"quiet_hours":null`) {
		t.Fatalf("get: %d %s", rec.Code, rec.Body.String())
	}

	rec = doReq(t, h, http.MethodPut, "/notifications/preferences",
		[]byte(`{"categories":{"review":false},"quiet_hours":{"start":"22:00","end":"07:00","timezone":"Asia/Shanghai"}}`), syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("put: %d %s", rec.Code, rec.Body.String())
	}
	if svc.prefsReq.Categories["review"] || svc.prefsReq.QuietHours.GetTimezone() != "Asia/Shanghai" {
		t.Fatalf("forwarded = %+v", svc.prefsReq)
	}
	if !strings.Contains(rec.Body.String(), `"timezone":"Asia/Shanghai"`) {
		t.Fatalf("body = %s", rec.Body.String())
	}
}

func TestNotificationPreferencesRejectsBadTypesAndMapsServiceCodes(t *testing.T) {
	svc := &fakeNotificationSvc{}
	h := newNotificationGateway(t, svc)
	for body, code := range map[string]string{
		`{"categories":{"review":"yes"}}`:                               "INVALID_CATEGORY_VALUE",
		`{"quiet_hours":{"start":2200,"end":"07:00","timezone":"UTC"}}`: "INVALID_QUIET_TIME",
		`{"quiet_hours":{"start":"22:00","end":"07:00","timezone":8}}`:  "INVALID_TIMEZONE",
		`{"categories":[]}`: "BAD_REQUEST",
	} {
		rec := doReq(t, h, http.MethodPut, "/notifications/preferences", []byte(body), syncHeaders)
		if rec.Code != http.StatusBadRequest || !strings.Contains(rec.Body.String(), `"code":"`+code+`"`) {
			t.Errorf("%s: %d %s", body, rec.Code, rec.Body.String())
		}
	}
	if svc.prefsReq != nil {
		t.Fatalf("invalid input reached RPC: %+v", svc.prefsReq)
	}

	svc.prefsErr = status.Error(codes.InvalidArgument, "INVALID_TIMEZONE: timezone \"X\" 不是合法 IANA 时区")
	rec := doReq(t, h, http.MethodPut, "/notifications/preferences",
		[]byte(`{"quiet_hours":{"start":"22:00","end":"07:00","timezone":"X"}}`), syncHeaders)
	if rec.Code != http.StatusBadRequest || !strings.Contains(rec.Body.String(), `"code":"INVALID_TIMEZONE"`) {
		t.Fatalf("service error: %d %s", rec.Code, rec.Body.String())
	}
}
