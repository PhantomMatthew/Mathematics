package invite

import (
	"testing"
	"time"
)

func TestStatusLifecycle(t *testing.T) {
	now := time.Now()
	rev := now.Add(-time.Minute)
	cases := []struct {
		name string
		c    Code
		want string
	}{
		{"active", Code{ExpiresAt: now.Add(time.Hour), MaxUses: 5, UseCount: 1}, StatusActive},
		{"expired", Code{ExpiresAt: now.Add(-time.Second), MaxUses: 5}, StatusExpired},
		{"expires exactly now", Code{ExpiresAt: now, MaxUses: 5}, StatusExpired},
		{"exhausted", Code{ExpiresAt: now.Add(time.Hour), MaxUses: 2, UseCount: 2}, StatusExhausted},
		{"revoked", Code{ExpiresAt: now.Add(time.Hour), MaxUses: 5, RevokedAt: &rev}, StatusRevoked},
		{"revoked beats expired", Code{ExpiresAt: now.Add(-time.Hour), MaxUses: 5, RevokedAt: &rev}, StatusRevoked},
		{"expired beats exhausted", Code{ExpiresAt: now.Add(-time.Hour), MaxUses: 1, UseCount: 1}, StatusExpired},
	}
	for _, c := range cases {
		if got := c.c.StatusAt(now); got != c.want {
			t.Errorf("%s: got %s want %s", c.name, got, c.want)
		}
	}
}

func TestLimits(t *testing.T) {
	uses, ttl := Limits("STUDENT", 0, 0)
	if uses != DefaultStudentUses || ttl != DefaultExpiryHours*time.Hour {
		t.Errorf("student defaults: %d %v", uses, ttl)
	}
	if uses, _ := Limits("TEACHER", 0, 0); uses != DefaultTeacherUses {
		t.Errorf("teacher default uses: %d", uses)
	}
	uses, ttl = Limits("STUDENT", 99999, 99999)
	if uses != MaxUses || ttl != MaxExpiryHours*time.Hour {
		t.Errorf("caps: %d %v", uses, ttl)
	}
	if uses, ttl := Limits("STUDENT", 3, 2); uses != 3 || ttl != 2*time.Hour {
		t.Errorf("explicit: %d %v", uses, ttl)
	}
}

func TestGenerateAndNormalize(t *testing.T) {
	seen := map[string]bool{}
	for i := 0; i < 200; i++ {
		c, err := Generate()
		if err != nil {
			t.Fatal(err)
		}
		if len(c) != codeLen {
			t.Fatalf("len %d", len(c))
		}
		for _, r := range c {
			if !containsRune(alphabet, r) {
				t.Fatalf("char %q outside alphabet", r)
			}
		}
		seen[c] = true
	}
	if len(seen) < 190 {
		t.Errorf("codes not random enough: %d unique of 200", len(seen))
	}
	if Normalize("  ab3k9x2m \n") != "AB3K9X2M" {
		t.Error("normalize")
	}
}

func containsRune(s string, r rune) bool {
	for _, c := range s {
		if c == r {
			return true
		}
	}
	return false
}
