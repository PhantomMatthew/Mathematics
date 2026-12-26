package server

import (
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestLearningMnemonicRecallConsentReplayAndSummarySmoke(t *testing.T) {
	f := analyticsFixture(t)
	device := uuid.New()
	ctx := sessionTestContext(f.owner, device)
	var kp int64
	if err := f.pool.QueryRow(ctx, `INSERT INTO knowledge_points(subject_id,name,level,code) VALUES($1,'Mnemonic recall',3,$2) RETURNING id`,
		f.subject, "recall-"+f.owner.String()).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	contentID := uuid.NewString()
	f.exec(`INSERT INTO knowledge_content_documents(id,kp_id,author_id,kind,current_revision) VALUES($1,$2,$3,'mnemonic',1)`, contentID, kp, f.owner)
	f.exec(`INSERT INTO knowledge_content_revisions(content_id,revision,status,payload) VALUES($1,1,'draft','{}')`, contentID)
	t.Cleanup(func() {
		f.exec(`DELETE FROM knowledge_content_documents WHERE id=$1`, contentID)
		f.exec(`DELETE FROM knowledge_points WHERE id=$1`, kp)
	})
	p := f.must(ctx, "learning.analytics.preferences.update", map[string]any{
		"enabled": true, "expected_revision": 0, "mnemonic_recall_policy_version": mnemonicRecallPolicy,
	})
	request := map[string]any{
		"id": uuid.NewString(), "device_id": device.String(), "consent_revision": p["revision"],
		"content_id": contentID, "strategy": "rhyme", "delay_bucket": "1_3_days",
		"result": "remembered", "hints_used": true, "occurred_at": time.Now().UTC(),
	}
	accepted := f.must(ctx, "learning.mnemonic.recall", request)
	if accepted["accepted"] != true {
		t.Fatalf("recall not accepted: %+v", accepted)
	}
	replayed := f.must(ctx, "learning.mnemonic.recall", request)
	if replayed["duplicate"] != true {
		t.Fatalf("recall retry not deduplicated: %+v", replayed)
	}
	request["result"] = "forgot"
	if _, err := f.call(ctx, "learning.mnemonic.recall", request); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("changed recall accepted: %v", err)
	}
	summary := f.must(ctx, "learning.mnemonic.recall.summary", map[string]any{})
	if summary["total"] != float64(1) || summary["by_result"].(map[string]any)["remembered"] != float64(1) ||
		summary["by_delay_bucket"].(map[string]any)["1_3_days"] != float64(1) {
		t.Fatalf("unexpected recall summary: %+v", summary)
	}
	f.must(ctx, "learning.analytics.preferences.update", map[string]any{
		"enabled": true, "expected_revision": p["revision"], "mnemonic_recall_policy_version": "",
	})
	if analyticsCount(t, f, "learning_mnemonic_recalls") != 0 {
		t.Fatal("withdrawing recall consent retained events")
	}
	disabled := f.must(ctx, "learning.mnemonic.recall.summary", map[string]any{})
	if disabled["enabled"] != false || disabled["total"] != float64(0) {
		t.Fatalf("disabled summary exposes recalls: %+v", disabled)
	}
}
