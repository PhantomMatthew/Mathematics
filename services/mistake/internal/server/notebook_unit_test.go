package server

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestNotebookTypedValidation(t *testing.T) {
	for _, raw := range []string{`null`, `{"id":"x","sql":"delete from mistakes"}`, `{} {}`, `{"limit":201}`, `{"cursor":"not-a-uuid"}`} {
		var q notebookQuery
		err := notebookDecode([]byte(raw), &q)
		if err == nil {
			err = q.validate(false)
		}
		if status.Code(err) != codes.InvalidArgument {
			t.Errorf("%s: expected validation error, got %v", raw, err)
		}
	}
	if err := (notebookDossier{Causes: []notebookCause{{Code: "concept", Confirmed: false}}}).validate(); err == nil {
		t.Fatal("unconfirmed suggestions must not become confirmed causes")
	}
	if err := (notebookDossier{Causes: []notebookCause{{Code: "concept", Confirmed: true}}}).validate(); err != nil {
		t.Fatal(err)
	}
	if err := (notebookAttemptInput{AttemptID: uuid.NewString(), Kind: "redo", DurationSeconds: -1}).validate(); err == nil {
		t.Fatal("negative duration accepted")
	}
}

func TestNotebookBackupRejectsForeignReviewAndVersions(t *testing.T) {
	uid := uuid.New()
	if err := (notebookBackupManifest{FormatVersion: 2, OwnerID: uid.String()}).validate(uid); status.Code(err) != codes.InvalidArgument {
		t.Fatal(err)
	}
	if err := (notebookBackupManifest{FormatVersion: 1, OwnerID: uuid.NewString()}).validate(uid); status.Code(err) != codes.PermissionDenied {
		t.Fatal(err)
	}
	b := notebookBackupManifest{FormatVersion: 1, OwnerID: uid.String(), ReviewLogs: []notebookBackupReviewLog{{
		ID: uuid.NewString(), UserID: uid.String(), PlanID: uuid.NewString(), MistakeID: uuid.NewString(), Grade: "FORGOT", ReviewedAt: time.Now(),
	}}}
	if err := b.validate(uid); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("foreign plan: %v", err)
	}
}

func TestNotebookBackupEqualityPreservesMeaning(t *testing.T) {
	expected := notebookBackupRecord{MistakeID: uuid.NewString(), UserID: uuid.NewString(),
		OriginalContent: json.RawMessage(`{"my_answer":"old","stem_text":"x"}`), Provenance: "captured_at_insert"}
	actual := notebookValue(expected)
	if !notebookBackupEqual(actual, expected) {
		t.Fatal("identical record not recognized")
	}
	expected.OriginalContent = json.RawMessage(`{"stem_text":"x","my_answer":"old"}`)
	if !notebookBackupEqual(actual, expected) {
		t.Fatal("JSON object ordering should not affect idempotence")
	}
	expected.OriginalContent = json.RawMessage(`{"stem_text":"x","my_answer":"changed"}`)
	if notebookBackupEqual(actual, expected) {
		t.Fatal("immutable original mismatch accepted")
	}
}
