package server

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

type APNsConfig struct {
	KeyID         string
	TeamID        string
	BundleID      string
	PrivateKeyPEM []byte
	Sandbox       bool
	Endpoint      string
	Client        *http.Client
}

type APNsProvider struct {
	keyID    string
	teamID   string
	bundleID string
	key      *ecdsa.PrivateKey
	endpoint string
	client   *http.Client
	mu       sync.Mutex
	token    string
	tokenAt  time.Time
}

func NewAPNsProvider(cfg APNsConfig) (*APNsProvider, error) {
	if cfg.KeyID == "" || cfg.TeamID == "" || cfg.BundleID == "" {
		return nil, fmt.Errorf("apns key id, team id and bundle id are required")
	}
	block, _ := pem.Decode(cfg.PrivateKeyPEM)
	if block == nil {
		return nil, fmt.Errorf("apns private key is not PEM")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("parse apns private key: %w", err)
	}
	key, ok := parsed.(*ecdsa.PrivateKey)
	if !ok || key.Curve.Params().BitSize != 256 {
		return nil, fmt.Errorf("apns private key must be P-256 ECDSA")
	}
	endpoint := cfg.Endpoint
	if endpoint == "" {
		endpoint = "https://api.push.apple.com"
		if cfg.Sandbox {
			endpoint = "https://api.development.push.apple.com"
		}
	}
	client := cfg.Client
	if client == nil {
		client = &http.Client{Timeout: 10 * time.Second}
	}
	return &APNsProvider{
		keyID: cfg.KeyID, teamID: cfg.TeamID, bundleID: cfg.BundleID, key: key,
		endpoint: strings.TrimRight(endpoint, "/"), client: client,
	}, nil
}

func (p *APNsProvider) Name() string { return "apns" }

func (p *APNsProvider) Send(ctx context.Context, msg PushMessage) error {
	if msg.Token == "" {
		return fmt.Errorf("apns device token is required")
	}
	token, err := p.authToken()
	if err != nil {
		return err
	}
	payload := map[string]any{
		"aps": map[string]any{
			"alert": map[string]string{"title": msg.Title, "body": msg.Body},
			"sound": "default",
		},
	}
	for key, value := range msg.Data {
		payload[key] = value
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return fmt.Errorf("encode apns payload: %w", err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost,
		p.endpoint+"/3/device/"+url.PathEscape(msg.Token), bytes.NewReader(body))
	if err != nil {
		return fmt.Errorf("create apns request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("apns-topic", p.bundleID)
	req.Header.Set("apns-push-type", "alert")
	req.Header.Set("apns-priority", "10")
	resp, err := p.client.Do(req)
	if err != nil {
		return fmt.Errorf("send apns request: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		detail, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		return fmt.Errorf("apns returned %s: %s", resp.Status, strings.TrimSpace(string(detail)))
	}
	return nil
}

func (p *APNsProvider) authToken() (string, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	now := time.Now()
	if p.token != "" && now.Sub(p.tokenAt) < 50*time.Minute {
		return p.token, nil
	}
	claims := jwt.RegisteredClaims{Issuer: p.teamID, IssuedAt: jwt.NewNumericDate(now)}
	token := jwt.NewWithClaims(jwt.SigningMethodES256, claims)
	token.Header["kid"] = p.keyID
	signed, err := token.SignedString(p.key)
	if err != nil {
		return "", fmt.Errorf("sign apns jwt: %w", err)
	}
	p.token, p.tokenAt = signed, now
	return signed, nil
}
