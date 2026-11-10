package server

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/protobuf/types/known/timestamppb"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/competition"
)

func TestProvenanceUpdateSemantics(t *testing.T) {
	set, value, err := provenanceUpdate(nil)
	if err != nil || set || value != nil {
		t.Fatalf("absent: set=%v value=%s err=%v", set, value, err)
	}
	set, value, err = provenanceUpdate(json.RawMessage(" null "))
	if err != nil || !set || value != nil {
		t.Fatalf("null: set=%v value=%s err=%v", set, value, err)
	}
	set, value, err = provenanceUpdate(json.RawMessage(`{"contest_code":"contest.math.cmo","year":2024}`))
	if err != nil || !set || !strings.Contains(string(value), `"year":2024`) || strings.Contains(string(value), "unknown") {
		t.Fatalf("object: set=%v value=%s err=%v", set, value, err)
	}
	if _, _, err = provenanceUpdate(json.RawMessage(`{"extra":1}`)); err == nil {
		t.Fatal("unknown field accepted")
	}
	if !competition.IsReservedTagType(" COMP_topic:3 ") || competition.IsReservedTagType("CUSTOM") || competition.IsReservedTagType("") {
		t.Fatal("reserved tag type predicate drifted")
	}
}

func TestMirroredCompetitionTagWrite(t *testing.T) {
	tag := &knowledgev1.CompetitionTag{
		Id: 9, Code: "contest.math.cmo", Facet: "contest", SubjectId: 12, Name: "CMO",
		Stages: []string{"senior"}, SortOrder: 3, Visibility: "hidden",
		UpdatedAt: timestamppb.New(time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC)),
	}
	params, retired, err := mirroredTagWrite(tag)
	if err != nil {
		t.Fatal(err)
	}
	if retired || !params.ClearDeleted {
		t.Fatalf("hidden tag should stay live: retired=%v clear=%v", retired, params.ClearDeleted)
	}
	if params.Type != competition.TagType("contest", 12) || params.VocabCode.String != tag.Code {
		t.Fatalf("params: %+v", params)
	}
	if params.ID != CompetitionSystemTagID(tag.Code) || CompetitionSystemTagID(tag.Code) == CompetitionSystemTagID("topic.math.algebra") {
		t.Fatal("system tag id is not stable per code")
	}
	tag.Visibility = "disabled"
	params, retired, err = mirroredTagWrite(tag)
	if err != nil || !retired || params.ClearDeleted {
		t.Fatalf("disabled: retired=%v clear=%v err=%v", retired, params.ClearDeleted, err)
	}
	tag.Visibility = "visible"
	tag.Deprecated = true
	if _, retired, err = mirroredTagWrite(tag); err != nil || !retired {
		t.Fatalf("deprecated: retired=%v err=%v", retired, err)
	}
	if _, _, err = mirroredTagWrite(&knowledgev1.CompetitionTag{Code: "nope", Facet: "contest", SubjectId: 1, Name: "x"}); err == nil {
		t.Fatal("invalid code accepted")
	}
	when, err := mirrorCheckpoint(tag)
	if err != nil || !when.Equal(tag.UpdatedAt.AsTime()) {
		t.Fatalf("checkpoint: %v %v", when, err)
	}
	if _, err = mirrorCheckpoint(&knowledgev1.CompetitionTag{}); err == nil {
		t.Fatal("missing updated_at accepted")
	}
}

func TestNotebookProvenanceNullMatchesMissing(t *testing.T) {
	body := `{"id":"` + uuid.NewString() + `","user_id":"` + uuid.NewString() + `","subject_id":1,"content":{"stem_text":"x"},"mastery":"UNMASTERED","ocr_status":"NONE","ocr_result_applied":false,"ocr_confirmed":false,"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-02T00:00:00Z"}`
	var missing notebookBackupMistake
	if err := json.Unmarshal([]byte(body), &missing); err != nil {
		t.Fatal(err)
	}
	withNull := body[:len(body)-1] + `,"provenance":null}`
	var nulled notebookBackupMistake
	if err := json.Unmarshal([]byte(withNull), &nulled); err != nil {
		t.Fatal(err)
	}
	if !notebookBackupEqual([]byte(body), nulled) || !notebookBackupEqual([]byte(withNull), missing) {
		t.Fatal("null and missing provenance must compare equal")
	}
	object := body[:len(body)-1] + `,"provenance":{"year":2024,"contest_code":"contest.math.cmo"}}`
	var stored notebookBackupMistake
	if err := json.Unmarshal([]byte(object), &stored); err != nil {
		t.Fatal(err)
	}
	if err := validateMistakeProvenance(stored.Provenance); err != nil {
		t.Fatal(err)
	}
	if notebookBackupEqual([]byte(body), stored) {
		t.Fatal("an object provenance matched a row without one")
	}
	if err := validateMistakeProvenance(notebookProvenance(`{"year":1800}`)); err == nil {
		t.Fatal("invalid provenance accepted")
	}
	if err := validateMistakeProvenance(nil); err != nil {
		t.Fatal(err)
	}
}
