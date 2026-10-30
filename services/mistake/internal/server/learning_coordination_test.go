package server

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"google.golang.org/grpc/metadata"
)

func TestLearningDayLocalMidnight(t *testing.T) {
	for _, tt := range []struct{ date, zone, start, end string }{
		{"2026-03-08", "America/New_York", "2026-03-08T05:00:00Z", "2026-03-09T04:00:00Z"},
		{"2026-11-01", "America/New_York", "2026-11-01T04:00:00Z", "2026-11-02T05:00:00Z"},
		{"2026-10-29", "Asia/Shanghai", "2026-10-28T16:00:00Z", "2026-10-29T16:00:00Z"},
	} {
		a, b, err := learningDay(tt.date, tt.zone)
		if err != nil || a.UTC().Format(time.RFC3339) != tt.start || b.UTC().Format(time.RFC3339) != tt.end {
			t.Fatalf("%+v => %v %v %v", tt, a, b, err)
		}
	}
	for _, tt := range [][2]string{{"2026-02-30", "UTC"}, {"2026-2-03", "UTC"}, {"2026-03-08", "invalid"}, {"2026-03-08", ""}, {"2026-03-08", "Local"}} {
		if _, _, err := learningDay(tt[0], tt[1]); err == nil {
			t.Fatalf("accepted %v", tt)
		}
	}
}

func TestCoordinationActorIgnoresForgedMetadata(t *testing.T) {
	uid, parent := uuid.New(), uuid.New()
	base := metadata.NewIncomingContext(context.Background(), metadata.Pairs("x-family-actor-id", parent.String()))
	for _, claims := range []*auth.Claims{{UserID: uid, Type: auth.TokenAccess}, {UserID: uid, Type: auth.TokenInternal, Service: "gateway"}} {
		actor, delegated, err := coordinationActor(auth.ContextWithClaims(base, claims), uid)
		if err != nil || delegated || actor != uid {
			t.Fatalf("forged metadata trusted: %v %v %v", actor, delegated, err)
		}
	}
	ctx := auth.ContextWithClaims(base, &auth.Claims{UserID: uid, Type: auth.TokenInternal, Service: "gateway-family"})
	actor, delegated, err := coordinationActor(ctx, uid)
	if err != nil || !delegated || actor != parent {
		t.Fatalf("verified delegate rejected: %v %v %v", actor, delegated, err)
	}
	if coordinationOwner(ctx, uid) == nil {
		t.Fatal("delegate accepted as owner")
	}
}
