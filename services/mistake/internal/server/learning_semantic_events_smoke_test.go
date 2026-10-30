package server

import (
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func semanticMaterial(f *coordinationFixture) string {
	id := uuid.NewString()
	f.exec(`INSERT INTO priority_learning_documents(id,user_id,kind,payload)
		VALUES($1,$2,'material','{"title":"PRIVATE_MATERIAL_TEXT"}')`, id, f.owner)
	return id
}

func TestLearningSemanticEventsExplicitConsentDeviceAndReplaySmoke(t *testing.T) {
	f := analyticsFixture(t)
	device := uuid.New()
	ctx := sessionTestContext(f.owner, device)
	material := semanticMaterial(f)
	event := map[string]any{"id": uuid.NewString(), "kind": "material.opened", "source_id": material, "occurred_at": time.Now().UTC()}
	body := map[string]any{"device_id": device.String(), "consent_revision": 1, "events": []any{event}}
	analyticsEnable(f)
	if _, err := f.call(ctx, "learning.analytics.events.record", body); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("legacy consent authorized new events: %v", err)
	}
	p := f.must(ctx, "learning.analytics.preferences.update", map[string]any{
		"enabled": true, "expected_revision": 1, "events_policy_version": semanticEventsPolicy})
	body["consent_revision"] = p["revision"]
	out := f.must(ctx, "learning.analytics.events.record", body)
	if out["accepted"] != float64(1) {
		t.Fatalf("event not accepted: %v", out)
	}
	out = f.must(ctx, "learning.analytics.events.record", body)
	if out["duplicates"] != float64(1) || out["accepted"] != float64(0) {
		t.Fatalf("retry was not deduplicated: %v", out)
	}
	body["device_id"] = uuid.NewString()
	if _, err := f.call(ctx, "learning.analytics.events.record", body); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("spoofed device accepted: %v", err)
	}
	body["device_id"] = device.String()
	event["source_id"] = uuid.NewString()
	if _, err := f.call(ctx, "learning.analytics.events.record", body); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("changed UUID content accepted: %v", err)
	}
	event["id"] = uuid.NewString()
	if _, err := f.call(ctx, "learning.analytics.events.record", body); status.Code(err) != codes.NotFound {
		t.Fatalf("unknown source accepted: %v", err)
	}
	for _, op := range []string{"learning.analytics.events.list", "learning.analytics.events.record"} {
		if _, err := f.call(f.delegate("read_progress"), op, body); status.Code(err) != codes.PermissionDenied {
			t.Fatalf("delegated event operation accepted: %v", err)
		}
	}
	result := f.must(ctx, "learning.analytics.get", map[string]any{})
	if strings.Contains(string(notebookValue(result)), "PRIVATE_MATERIAL_TEXT") || result["mastery_changed"] != false {
		t.Fatal("material contents or mastery certification leaked into analysis")
	}
	f.must(ctx, "learning.analytics.preferences.update", map[string]any{
		"enabled": true, "expected_revision": p["revision"], "events_policy_version": ""})
	if analyticsCount(t, f, "learning_semantic_events") != 0 {
		t.Fatal("event-purpose withdrawal retained events")
	}
}

func TestLearningSemanticEventsClockBoundsDeletionAndConsentRenewalSmoke(t *testing.T) {
	f := analyticsFixture(t)
	device := uuid.New()
	ctx := sessionTestContext(f.owner, device)
	material := semanticMaterial(f)
	p := f.must(ctx, "learning.analytics.preferences.update", map[string]any{
		"enabled": true, "expected_revision": 0, "events_policy_version": semanticEventsPolicy})
	body := map[string]any{"device_id": device.String(), "consent_revision": p["revision"], "events": []any{
		map[string]any{"id": uuid.NewString(), "kind": "material.opened", "source_id": material, "occurred_at": time.Now().Add(-25 * time.Hour)},
		map[string]any{"id": uuid.NewString(), "kind": "material.opened", "source_id": material, "occurred_at": time.Now().Add(48 * time.Hour)},
	}}
	out := f.must(ctx, "learning.analytics.events.record", body)
	if out["accepted"] != float64(1) || out["dropped"] != float64(1) {
		t.Fatalf("clock/offline bounds: %v", out)
	}
	page := f.must(ctx, "learning.analytics.events.list", map[string]any{})
	items := page["items"].([]any)
	if len(items) != 1 || items[0].(map[string]any)["clock_adjusted"] != true {
		t.Fatal("future client timestamp was not identified")
	}
	f.exec(`DELETE FROM priority_learning_documents WHERE id=$1`, material)
	if analyticsCount(t, f, "learning_semantic_events") != 0 {
		t.Fatal("deleted source retained event")
	}
	p = f.must(ctx, "learning.analytics.delete", map[string]any{})
	p = f.must(ctx, "learning.analytics.preferences.update", map[string]any{"enabled": true, "expected_revision": p["revision"]})
	if p["semantic_events_enabled"] != false || p["events_policy_version"] != "" {
		t.Fatal("re-enabling legacy analysis silently restored withdrawn event consent")
	}
	if _, err := f.call(ctx, "learning.analytics.events.record", body); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("old revision queue survived withdrawal: %v", err)
	}
}

func TestLearningSemanticEventsCapacityAndRetentionSmoke(t *testing.T) {
	f := analyticsFixture(t)
	device := uuid.New()
	ctx := sessionTestContext(f.owner, device)
	material := semanticMaterial(f)
	p := f.must(ctx, "learning.analytics.preferences.update", map[string]any{
		"enabled": true, "expected_revision": 0, "events_policy_version": semanticEventsPolicy})
	f.exec(`INSERT INTO learning_semantic_events(user_id,id,device_id,consent_revision,kind,source_id,occurred_at,recorded_at,fingerprint)
		SELECT $1,gen_random_uuid(),$2,1,'material.opened',$3,clock_timestamp(),clock_timestamp(),'fixture'
		FROM generate_series(1,1000)`, f.owner, device, material)
	body := map[string]any{"device_id": device.String(), "consent_revision": p["revision"], "events": []any{
		map[string]any{"id": uuid.NewString(), "kind": "material.opened", "source_id": material, "occurred_at": time.Now()},
	}}
	out := f.must(ctx, "learning.analytics.events.record", body)
	if out["dropped"] != float64(1) || out["accepted"] != float64(0) {
		t.Fatalf("owner quota not bounded: %v", out)
	}
	f.exec(`UPDATE learning_semantic_events SET recorded_at=clock_timestamp()-interval '91 days' WHERE user_id=$1`, f.owner)
	if err := RunLearningReports(ctx, f.pool, time.Now()); err != nil {
		t.Fatal(err)
	}
	if analyticsCount(t, f, "learning_semantic_events") != 0 {
		t.Fatal("maintenance retained expired inactive-owner events")
	}
}
