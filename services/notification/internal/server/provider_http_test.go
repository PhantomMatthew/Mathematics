package server

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/golang-jwt/jwt/v5"
)

func TestAPNsProviderSendsJWTAndAlertPayload(t *testing.T) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	statusCode := http.StatusOK
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/3/device/device-token" {
			t.Errorf("path = %s", r.URL.Path)
		}
		if r.Header.Get("apns-topic") != "com.example.app" || r.Header.Get("apns-push-type") != "alert" {
			t.Errorf("apns headers = %v", r.Header)
		}
		raw := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		claims := jwt.MapClaims{}
		token, _, parseErr := jwt.NewParser().ParseUnverified(raw, claims)
		if parseErr != nil || token == nil || token.Header["kid"] != "key-1" || claims["iss"] != "team-1" {
			t.Errorf("apns jwt claims=%v err=%v", claims, parseErr)
		}
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Error(err)
		}
		aps := body["aps"].(map[string]any)
		alert := aps["alert"].(map[string]any)
		if alert["title"] != "标题" || alert["body"] != "正文" || body["route"] != "/practice/s1" {
			t.Errorf("payload = %v", body)
		}
		w.WriteHeader(statusCode)
	}))
	defer srv.Close()
	provider, err := NewAPNsProvider(APNsConfig{
		KeyID: "key-1", TeamID: "team-1", BundleID: "com.example.app",
		PrivateKeyPEM: pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}),
		Endpoint:      srv.URL, Client: srv.Client(),
	})
	if err != nil {
		t.Fatal(err)
	}
	msg := PushMessage{Platform: "ios", Token: "device-token", Title: "标题", Body: "正文", Data: map[string]string{"route": "/practice/s1"}}
	if err := provider.Send(context.Background(), msg); err != nil {
		t.Fatalf("send: %v", err)
	}
	statusCode = http.StatusGone
	if err := provider.Send(context.Background(), msg); err == nil {
		t.Fatal("expected non-200 error")
	}
}

func TestFCMProviderOAuthAndMessagePayload(t *testing.T) {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	account, err := json.Marshal(map[string]string{
		"client_email": "push@example.iam.gserviceaccount.com",
		"project_id":   "math-test",
		"private_key":  string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})),
	})
	if err != nil {
		t.Fatal(err)
	}
	var oauthCalls int
	mux := http.NewServeMux()
	mux.HandleFunc("/token", func(w http.ResponseWriter, r *http.Request) {
		oauthCalls++
		if err := r.ParseForm(); err != nil {
			t.Error(err)
		}
		claims := jwt.MapClaims{}
		_, _, parseErr := jwt.NewParser().ParseUnverified(r.FormValue("assertion"), claims)
		if parseErr != nil || claims["scope"] != "https://www.googleapis.com/auth/firebase.messaging" || claims["iss"] != "push@example.iam.gserviceaccount.com" {
			t.Errorf("oauth claims=%v err=%v", claims, parseErr)
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"access_token":"oauth-token","expires_in":3600}`))
	})
	mux.HandleFunc("/send", func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer oauth-token" {
			t.Errorf("authorization = %s", r.Header.Get("Authorization"))
		}
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Error(err)
		}
		message := body["message"].(map[string]any)
		data := message["data"].(map[string]any)
		android := message["android"].(map[string]any)
		if message["token"] != "fcm-token" || data["title"] != "标题" || data["body"] != "正文" || data["route"] != "/review" {
			t.Errorf("payload = %v", body)
		}
		if message["notification"] != nil || android["priority"] != "HIGH" {
			t.Errorf("data-only payload = %v", body)
		}
		apns := message["apns"].(map[string]any)
		aps := apns["payload"].(map[string]any)["aps"].(map[string]any)
		if aps["content-available"] != float64(1) {
			t.Errorf("apns background payload = %v", body)
		}
		_, _ = w.Write([]byte(`{}`))
	})
	srv := httptest.NewServer(mux)
	defer srv.Close()
	provider, err := NewFCMProvider(FCMConfig{
		ServiceAccountJSON: account, TokenURI: srv.URL + "/token",
		SendEndpoint: srv.URL + "/send", Client: srv.Client(),
	})
	if err != nil {
		t.Fatal(err)
	}
	router, err := NewHTTPProvider(provider)
	if err != nil {
		t.Fatal(err)
	}
	msg := PushMessage{Platform: "android", Token: "fcm-token", Title: "标题", Body: "正文", Data: map[string]string{"route": "/review"}}
	if err := router.Send(context.Background(), msg); err != nil {
		t.Fatalf("send: %v", err)
	}
	msg.Platform = "fcm_ios"
	if err := router.Send(context.Background(), msg); err != nil {
		t.Fatalf("second send: %v", err)
	}
	if oauthCalls != 1 {
		t.Fatalf("oauth calls = %d, want cached token", oauthCalls)
	}
	if err := router.Send(context.Background(), PushMessage{Platform: "windows", Token: "other"}); err == nil {
		t.Fatal("expected unconfigured platform error")
	}
}
