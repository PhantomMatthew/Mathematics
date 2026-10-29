package server

import (
	"bytes"
	"context"
	"crypto/rsa"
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

type FCMConfig struct {
	ServiceAccountJSON []byte
	TokenURI           string
	SendEndpoint       string
	Client             *http.Client
}

type fcmServiceAccount struct {
	ClientEmail string `json:"client_email"`
	PrivateKey  string `json:"private_key"`
	ProjectID   string `json:"project_id"`
	TokenURI    string `json:"token_uri"`
}

type FCMProvider struct {
	account  fcmServiceAccount
	key      *rsa.PrivateKey
	tokenURI string
	endpoint string
	client   *http.Client
	mu       sync.Mutex
	token    string
	expires  time.Time
}

func NewFCMProvider(cfg FCMConfig) (*FCMProvider, error) {
	var account fcmServiceAccount
	if err := json.Unmarshal(cfg.ServiceAccountJSON, &account); err != nil {
		return nil, fmt.Errorf("parse fcm service account: %w", err)
	}
	if account.ClientEmail == "" || account.ProjectID == "" || account.PrivateKey == "" {
		return nil, fmt.Errorf("fcm service account requires client_email, project_id and private_key")
	}
	block, _ := pem.Decode([]byte(account.PrivateKey))
	if block == nil {
		return nil, fmt.Errorf("fcm private key is not PEM")
	}
	var key *rsa.PrivateKey
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err == nil {
		key, _ = parsed.(*rsa.PrivateKey)
	}
	if key == nil {
		key, err = x509.ParsePKCS1PrivateKey(block.Bytes)
	}
	if err != nil || key == nil {
		return nil, fmt.Errorf("fcm private key must be RSA")
	}
	tokenURI := cfg.TokenURI
	if tokenURI == "" {
		tokenURI = account.TokenURI
	}
	if tokenURI == "" {
		tokenURI = "https://oauth2.googleapis.com/token"
	}
	endpoint := cfg.SendEndpoint
	if endpoint == "" {
		endpoint = "https://fcm.googleapis.com/v1/projects/" + url.PathEscape(account.ProjectID) + "/messages:send"
	}
	client := cfg.Client
	if client == nil {
		client = &http.Client{Timeout: 10 * time.Second}
	}
	return &FCMProvider{account: account, key: key, tokenURI: tokenURI, endpoint: endpoint, client: client}, nil
}

func (p *FCMProvider) Name() string { return "fcm" }

func (p *FCMProvider) Send(ctx context.Context, msg PushMessage) error {
	if msg.Token == "" {
		return fmt.Errorf("fcm device token is required")
	}
	accessToken, err := p.accessToken(ctx)
	if err != nil {
		return err
	}
	data := map[string]string{"title": msg.Title, "body": msg.Body}
	for key, value := range msg.Data {
		data[key] = value
	}
	// data-only 保证后台消息也进入客户端 Service，由客户端统一展示并触发同步。
	payload := map[string]any{
		"message": map[string]any{
			"token":   msg.Token,
			"data":    data,
			"android": map[string]string{"priority": "HIGH"},
			"apns": map[string]any{
				"payload": map[string]any{"aps": map[string]int{"content-available": 1}},
			},
		},
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return fmt.Errorf("encode fcm payload: %w", err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, p.endpoint, bytes.NewReader(body))
	if err != nil {
		return fmt.Errorf("create fcm request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+accessToken)
	resp, err := p.client.Do(req)
	if err != nil {
		return fmt.Errorf("send fcm request: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		detail, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		return fmt.Errorf("fcm returned %s: %s", resp.Status, strings.TrimSpace(string(detail)))
	}
	return nil
}

func (p *FCMProvider) accessToken(ctx context.Context) (string, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.token != "" && time.Now().Before(p.expires) {
		return p.token, nil
	}
	now := time.Now()
	assertion := jwt.NewWithClaims(jwt.SigningMethodRS256, jwt.MapClaims{
		"iss":   p.account.ClientEmail,
		"scope": "https://www.googleapis.com/auth/firebase.messaging",
		"aud":   p.tokenURI,
		"iat":   now.Unix(),
		"exp":   now.Add(time.Hour).Unix(),
	})
	assertion.Header["typ"] = "JWT"
	signed, err := assertion.SignedString(p.key)
	if err != nil {
		return "", fmt.Errorf("sign fcm oauth jwt: %w", err)
	}
	form := url.Values{
		"grant_type": {"urn:ietf:params:oauth:grant-type:jwt-bearer"},
		"assertion":  {signed},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, p.tokenURI, strings.NewReader(form.Encode()))
	if err != nil {
		return "", fmt.Errorf("create fcm oauth request: %w", err)
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := p.client.Do(req)
	if err != nil {
		return "", fmt.Errorf("request fcm access token: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		detail, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		return "", fmt.Errorf("fcm oauth returned %s: %s", resp.Status, strings.TrimSpace(string(detail)))
	}
	var token struct {
		AccessToken string `json:"access_token"`
		ExpiresIn   int64  `json:"expires_in"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&token); err != nil {
		return "", fmt.Errorf("decode fcm access token: %w", err)
	}
	if token.AccessToken == "" {
		return "", fmt.Errorf("fcm oauth response has no access token")
	}
	p.token = token.AccessToken
	p.expires = now.Add(time.Duration(token.ExpiresIn)*time.Second - time.Minute)
	return p.token, nil
}
