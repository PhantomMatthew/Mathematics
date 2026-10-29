package syncretention

import (
	"testing"
	"time"
)

func TestEnvDefaultsAndOverrides(t *testing.T) {
	t.Setenv("SYNC_RETENTION_DAYS", "")
	if got := RetentionFromEnv(); got != 90*24*time.Hour {
		t.Fatalf("default retention = %s", got)
	}
	t.Setenv("SYNC_RETENTION_DAYS", "30")
	if got := RetentionFromEnv(); got != 30*24*time.Hour {
		t.Fatalf("override retention = %s", got)
	}
	for _, bad := range []string{"0", "-5", "abc"} {
		t.Setenv("SYNC_RETENTION_DAYS", bad)
		if got := RetentionFromEnv(); got != 90*24*time.Hour {
			t.Fatalf("invalid %q must fall back to 90d, got %s", bad, got)
		}
	}
	t.Setenv("SYNC_CLEANUP_INTERVAL", "1h")
	if IntervalFromEnv() != time.Hour {
		t.Fatal("interval override")
	}
	t.Setenv("SYNC_CLEANUP_INTERVAL", "garbage")
	if IntervalFromEnv() != DefaultInterval {
		t.Fatal("interval fallback")
	}
	t.Setenv("SYNC_CLEANUP_ENABLED", "false")
	if EnabledFromEnv() {
		t.Fatal("should be disabled")
	}
}
