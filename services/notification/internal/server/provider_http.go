package server

import (
	"context"
	"encoding/base64"
	"fmt"
	"os"
	"strconv"
	"strings"
)

type HTTPProvider struct {
	providers map[string]Provider
}

func NewHTTPProvider(providers ...Provider) (*HTTPProvider, error) {
	p := &HTTPProvider{providers: make(map[string]Provider, len(providers))}
	for _, provider := range providers {
		switch provider.Name() {
		case "apns":
			p.providers["ios"] = provider
			p.providers["macos"] = provider
		case "fcm":
			p.providers["android"] = provider
			p.providers["fcm_ios"] = provider
		default:
			return nil, fmt.Errorf("unknown push provider %q", provider.Name())
		}
	}
	if len(p.providers) == 0 {
		return nil, fmt.Errorf("no push providers configured")
	}
	return p, nil
}

func (p *HTTPProvider) Name() string { return "http" }

func (p *HTTPProvider) Send(ctx context.Context, msg PushMessage) error {
	provider := p.providers[msg.Platform]
	if provider == nil {
		return fmt.Errorf("push provider is not configured for platform %q", msg.Platform)
	}
	return provider.Send(ctx, msg)
}

func NewProviderFromEnv() (Provider, error) {
	mode := strings.ToLower(strings.TrimSpace(os.Getenv("PUSH_PROVIDER")))
	if mode == "" || mode == "mock" {
		return NewMockProvider(), nil
	}
	if mode != "http" {
		return nil, fmt.Errorf("PUSH_PROVIDER must be mock or http")
	}
	var providers []Provider
	if os.Getenv("APNS_PRIVATE_KEY") != "" || os.Getenv("APNS_PRIVATE_KEY_BASE64") != "" || os.Getenv("APNS_PRIVATE_KEY_FILE") != "" {
		key, err := secretFromEnv("APNS_PRIVATE_KEY")
		if err != nil {
			return nil, err
		}
		sandbox := false
		if raw := os.Getenv("APNS_SANDBOX"); raw != "" {
			sandbox, err = strconv.ParseBool(raw)
			if err != nil {
				return nil, fmt.Errorf("APNS_SANDBOX: %w", err)
			}
		}
		provider, err := NewAPNsProvider(APNsConfig{
			KeyID: os.Getenv("APNS_KEY_ID"), TeamID: os.Getenv("APNS_TEAM_ID"),
			BundleID: os.Getenv("APNS_BUNDLE_ID"), PrivateKeyPEM: key, Sandbox: sandbox,
		})
		if err != nil {
			return nil, err
		}
		providers = append(providers, provider)
	}
	if os.Getenv("FCM_SERVICE_ACCOUNT_JSON") != "" || os.Getenv("FCM_SERVICE_ACCOUNT_JSON_BASE64") != "" || os.Getenv("FCM_SERVICE_ACCOUNT_JSON_FILE") != "" {
		account, err := secretFromEnv("FCM_SERVICE_ACCOUNT_JSON")
		if err != nil {
			return nil, err
		}
		provider, err := NewFCMProvider(FCMConfig{ServiceAccountJSON: account})
		if err != nil {
			return nil, err
		}
		providers = append(providers, provider)
	}
	return NewHTTPProvider(providers...)
}

func secretFromEnv(name string) ([]byte, error) {
	if value := os.Getenv(name); value != "" {
		return []byte(value), nil
	}
	if encoded := os.Getenv(name + "_BASE64"); encoded != "" {
		value, err := base64.StdEncoding.DecodeString(encoded)
		if err != nil {
			return nil, fmt.Errorf("decode %s_BASE64: %w", name, err)
		}
		return value, nil
	}
	path := os.Getenv(name + "_FILE")
	if path == "" {
		return nil, fmt.Errorf("%s is required", name)
	}
	value, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read %s_FILE: %w", name, err)
	}
	return value, nil
}
