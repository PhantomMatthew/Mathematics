package server

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/color"
	"image/draw"
	"image/png"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/google/uuid"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/capture"
)

const captureTestSecret = "capture-test-secret-0123456789abcdef"

func captureHandler(t *testing.T, dev bool) (http.Handler, string) {
	t.Helper()
	mgr := auth.NewManager(captureTestSecret, "mistake-app")
	tok, _, _, err := mgr.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	s := &Server{authMgr: mgr, devMode: dev, mux: http.NewServeMux()}
	s.registerCaptureRoutes()
	return s.Handler(), tok
}

func captureImage(t *testing.T) string {
	t.Helper()
	m := image.NewRGBA(image.Rect(0, 0, 80, 40))
	draw.Draw(m, m.Bounds(), image.NewUniform(color.White), image.Point{}, draw.Src)
	draw.Draw(m, image.Rect(0, 0, 40, 40), image.NewUniform(color.Black), image.Point{}, draw.Src)
	var b bytes.Buffer
	if err := png.Encode(&b, m); err != nil {
		t.Fatal(err)
	}
	return base64.StdEncoding.EncodeToString(b.Bytes())
}

func captureRequest(h http.Handler, body, token, forgedID string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(http.MethodPost, "/captures/segment", strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json")
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	if forgedID != "" {
		r.Header.Set("X-User-Id", forgedID)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func checkCaptureError(t *testing.T, w *httptest.ResponseRecorder, status int) {
	t.Helper()
	if w.Code != status {
		t.Fatalf("status=%d expected=%d body=%s", w.Code, status, w.Body.String())
	}
	var body errorBody
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body.Code == "" || body.RequestID == "" || body.RequestID != w.Header().Get("X-Request-Id") {
		t.Fatalf("expected standard error and request ID: %s", w.Body.String())
	}
}

func TestCaptureVerifiedIdentityAndDevFallback(t *testing.T) {
	h, token := captureHandler(t, false)
	body := `{"image_base64":"` + captureImage(t) + `"}`
	checkCaptureError(t, captureRequest(h, body, "", ""), http.StatusUnauthorized)
	checkCaptureError(t, captureRequest(h, body, "", uuid.NewString()), http.StatusUnauthorized)
	attacker := auth.NewManager("wrong-secret-0123456789abcdef01234567", "mistake-app")
	badToken, _, _, err := attacker.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	checkCaptureError(t, captureRequest(h, body, badToken, uuid.NewString()), http.StatusUnauthorized)
	if w := captureRequest(h, body, token, uuid.NewString()); w.Code != http.StatusOK {
		t.Fatalf("verified identity rejected: %d %s", w.Code, w.Body.String())
	}
	dev, _ := captureHandler(t, true)
	if w := captureRequest(dev, body, "", uuid.NewString()); w.Code != http.StatusOK {
		t.Fatalf("development identity rejected: %d %s", w.Code, w.Body.String())
	}
}

func TestCaptureHTTPRotationManualRegionsAndReview(t *testing.T) {
	h, token := captureHandler(t, false)
	body := `{"image_base64":"` + captureImage(t) + `","rotation":90,"auto_split":true,"regions":[{"x":0,"y":0.5,"width":1,"height":0.5},{"x":0,"y":0,"width":1,"height":0.5}]}`
	w := captureRequest(h, body, token, "")
	if w.Code != http.StatusOK {
		t.Fatalf("status %d: %s", w.Code, w.Body.String())
	}
	var resp capture.Response
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.Width != 40 || resp.Height != 80 || resp.Rotation != 90 || !resp.NeedsReview ||
		len(resp.Regions) != 2 || resp.Regions[0].Y != 0.5 || resp.Regions[1].Y != 0 ||
		resp.Regions[0].ImageBase64 == "" || resp.Warnings == nil || w.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("incorrect preview response: %+v", resp)
	}
}

func TestCaptureHTTPValidationAndLimits(t *testing.T) {
	h, token := captureHandler(t, false)
	img := captureImage(t)
	for _, body := range []string{
		`{`, `null`, `[]`, `{}`,
		`{"image_base64":"` + img + `"} {}`,
		`{"image_base64":"` + img + `","image_url":"https://example.invalid/a"}`,
		`{"image_base64":"` + img + `","deskew_degrees":1e999}`,
		`{"image_base64":"` + img + `","deskew_degrees":"NaN"}`,
		`{"image_base64":"` + img + `","regions":[{"x":0,"y":0,"width":0,"height":1}]}`,
		`{"image_base64":"` + img + `","regions":[null]}`,
		`{"image_base64":"` + img + `","regions":[{"x":null,"y":0,"width":1,"height":1}]}`,
		`{"image_base64":"` + img + `","regions":[{"width":1,"height":1}]}`,
		`{"image_base64":"` + img + `","regions":[{"x":0,"y":0,"width":1,"height":1,"url":"https://example.invalid"}]}`,
		`{"image_base64":"` + img + `","regions":[{"x":0.9,"y":0,"width":0.2,"height":1}]}`,
	} {
		checkCaptureError(t, captureRequest(h, body, token, ""), http.StatusBadRequest)
	}
	regions := make([]capture.Rect, 21)
	b, err := json.Marshal(capture.Request{ImageBase64: img, Regions: regions})
	if err != nil {
		t.Fatal(err)
	}
	checkCaptureError(t, captureRequest(h, string(b), token, ""), http.StatusRequestEntityTooLarge)
	// A lying or chunked Content-Length must still hit MaxBytesReader.
	r := httptest.NewRequest(http.MethodPost, "/captures/segment", strings.NewReader(strings.Repeat(" ", capture.MaxRequestBytes+1)))
	r.ContentLength = -1
	r.Header.Set("Authorization", "Bearer "+token)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	checkCaptureError(t, w, http.StatusRequestEntityTooLarge)
	r = httptest.NewRequest(http.MethodPost, "/captures/segment", strings.NewReader(`{}`))
	r.ContentLength = capture.MaxRequestBytes + 1
	r.Header.Set("Authorization", "Bearer "+token)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, r)
	checkCaptureError(t, w, http.StatusRequestEntityTooLarge)
}

func TestCaptureNeverFetchesURLs(t *testing.T) {
	var calls atomic.Int32
	external := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer external.Close()
	h, token := captureHandler(t, false)
	for _, body := range []string{
		`{"image_base64":"` + external.URL + `/image.png"}`,
		`{"image_url":"` + external.URL + `/image.png"}`,
		`{"image_base64":"` + base64.StdEncoding.EncodeToString([]byte(external.URL)) + `"}`,
	} {
		checkCaptureError(t, captureRequest(h, body, token, ""), http.StatusBadRequest)
	}
	if calls.Load() != 0 {
		t.Fatal("capture preview must never fetch external resources")
	}
}

func TestCaptureBusyBoundsConcurrency(t *testing.T) {
	h, token := captureHandler(t, false)
	captureSlots <- struct{}{}
	defer func() { <-captureSlots }()
	w := captureRequest(h, `{}`, token, "")
	checkCaptureError(t, w, http.StatusTooManyRequests)
	if w.Header().Get("Retry-After") != "1" {
		t.Fatal("busy preview must advertise retry")
	}
}
