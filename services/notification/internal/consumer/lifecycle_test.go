package consumer

import (
	"testing"
	"time"
)

func TestLifecycleCoolingExpired(t *testing.T) {
	del := time.Date(2026, 3, 1, 0, 0, 0, 0, time.UTC)
	l := &Lifecycle{coolingDays: 15}
	if l.coolingExpired(del, del.Add(15*24*time.Hour-time.Second)) {
		t.Fatal("still cooling")
	}
	if !l.coolingExpired(del, del.Add(15*24*time.Hour)) {
		t.Fatal("cooling should be over at exactly 15 days")
	}
	if !(&Lifecycle{coolingDays: 0}).coolingExpired(del, del) {
		t.Fatal("no cooling period purges immediately")
	}
}

func TestCoolingDaysFromEnv(t *testing.T) {
	t.Setenv("NOTIFICATION_USER_DELETE_COOLING_DAYS", "")
	t.Setenv("USER_DELETE_COOLING_DAYS", "")
	if n, err := CoolingDaysFromEnv(); err != nil || n != 15 {
		t.Fatalf("default = %d %v", n, err)
	}
	t.Setenv("USER_DELETE_COOLING_DAYS", "7")
	if n, _ := CoolingDaysFromEnv(); n != 7 {
		t.Fatalf("fallback = %d", n)
	}
	t.Setenv("NOTIFICATION_USER_DELETE_COOLING_DAYS", "3")
	if n, _ := CoolingDaysFromEnv(); n != 3 {
		t.Fatalf("specific = %d", n)
	}
	t.Setenv("NOTIFICATION_USER_DELETE_COOLING_DAYS", "x")
	if _, err := CoolingDaysFromEnv(); err == nil {
		t.Fatal("invalid value must error")
	}
}
