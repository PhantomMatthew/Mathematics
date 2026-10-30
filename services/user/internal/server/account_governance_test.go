package server

import (
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"

	"github.com/google/uuid"
)

func TestRecoveryCodeHashAndCaseSchemas(t *testing.T) {
	code := base64.RawURLEncoding.EncodeToString(make([]byte, 32))
	hash, ok := recoveryHash(code)
	if !ok || len(hash) != 32 || string(hash) == code {
		t.Fatal("invalid recovery digest")
	}
	for _, invalid := range []string{"", code + "=", "not a recovery code", strings.Repeat("a", 100)} {
		if _, ok := recoveryHash(invalid); ok {
			t.Fatal("accepted noncanonical code")
		}
	}
	base := map[string]any{"id": uuid.NewString(), "request_id": uuid.NewString(), "expected_revision": 1}
	payload, _ := json.Marshal(base)
	if _, err := decodeCaseMutation("case.operator.accept", payload); err != nil {
		t.Fatal(err)
	}
	for _, field := range []string{"reason", "decision", "external_reference", "tenant_id", "operator_id", "dispute_id"} {
		p := map[string]any{}
		for k, v := range base {
			p[k] = v
		}
		p[field] = "unexpected"
		payload, _ := json.Marshal(p)
		if _, err := decodeCaseMutation("case.operator.accept", payload); err == nil {
			t.Fatalf("accept accepted unrelated field %s", field)
		}
	}
	if familyCaseReason("\x00") || familyCaseReason(strings.Repeat("x", 2001)) || familyReferenceRE.MatchString("https://identity.example/document") {
		t.Fatal("accepted oversized reason, control or document URL")
	}
}

func TestCaseOperatorConfigurationFailsClosed(t *testing.T) {
	id := uuid.NewString()
	for _, value := range []string{"", id + ",not-a-uuid", strings.Repeat(id+",", 101)} {
		t.Setenv("FAMILY_CASE_OPERATOR_IDS", value)
		if len(configuredCaseOperators()) != 0 {
			t.Fatal("operator access did not fail closed")
		}
	}
	t.Setenv("FAMILY_CASE_OPERATOR_IDS", id)
	if !configuredCaseOperators()[uuid.MustParse(id)] {
		t.Fatal("valid explicit operator not loaded")
	}
}
