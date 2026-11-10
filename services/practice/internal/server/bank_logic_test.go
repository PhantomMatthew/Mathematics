package server

import (
	"encoding/json"
	"testing"

	"github.com/google/uuid"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/competition"
)

func TestBankMistakeIDIsStable(t *testing.T) {
	item := uuid.MustParse("11111111-1111-1111-1111-111111111111")
	if BankMistakeID(item) != BankMistakeID(item) {
		t.Fatal("bank mistake id must be deterministic")
	}
	if BankMistakeID(item) == BankMistakeID(uuid.New()) {
		t.Fatal("different items must not share a mistake id")
	}
}

func TestBankPayloadSameIgnoresKeyOrder(t *testing.T) {
	left := []byte(`{"paper_revision":2,"paper_id":"abc"}`)
	right, _ := json.Marshal(map[string]any{"paper_id": "abc", "paper_revision": 2})
	if !bankPayloadSame(left, right) {
		t.Fatal("canonical payloads must match")
	}
	if bankPayloadSame(left, []byte(`{"paper_id":"abc","paper_revision":3}`)) {
		t.Fatal("different revisions must conflict")
	}
}

func TestStripBankAnswers(t *testing.T) {
	raw := []byte(`{"stem_text":"题","answer":"1","analysis":"解","rubric":[{"point":"a","score":1}]}`)
	var body map[string]any
	if err := json.Unmarshal(stripBankAnswers(raw), &body); err != nil {
		t.Fatal(err)
	}
	if _, ok := body["answer"]; ok {
		t.Fatal("answer must be stripped")
	}
	if _, ok := body["analysis"]; ok {
		t.Fatal("analysis must be stripped")
	}
	if _, ok := body["rubric"]; ok {
		t.Fatal("rubric must be stripped")
	}
	if body["stem_text"] != "题" {
		t.Fatal("stem must remain")
	}
}

func TestBankSyncEntity(t *testing.T) {
	if bankSyncEntity("generated_problem", true) != "bank_problem" || bankSyncEntity("practice_set", true) != "bank_practice_set" ||
		bankSyncEntity("practice_item", true) != "bank_practice_item" || bankSyncEntity("practice_attempt", true) != "bank_practice_attempt" {
		t.Fatal("bank sync entity names")
	}
	if bankSyncEntity("practice_set", false) != "practice_set" {
		t.Fatal("non-bank entity must stay unchanged")
	}
}

func TestPercentScoreUsesWeight(t *testing.T) {
	got := percentScore(7, 10)
	if !got.Valid || got.Float32 != 70 {
		t.Fatalf("score = %v", got)
	}
}

func TestBankPartsBuildMistakeProvenance(t *testing.T) {
	contentID := uuid.NewString()
	parts, err := bankParts(&knowledgev1.GetContentSnapshotResponse{Problems: []*knowledgev1.ContentProblemSnapshot{{
		ContentId: contentID, Revision: 3, TagCodes: []string{"contest.math.cmo", "topic.math.algebra"},
		Body: []byte(`{"stem":{"text":"题"},"parts":[{"label":"(1)","prompt":{"text":"小问"},"answer_type":"numeric","answer":"1","solution":"解","max_score":5}],"provenance":{"contest_tag_id":7,"year":2025,"round":"决赛","problem_number":"2","source_title":"授权样题","source_url":"https://example.com"}}`),
	}}})
	if err != nil || len(parts) != 1 {
		t.Fatalf("bank parts: %v, %d", err, len(parts))
	}
	var stored struct {
		Provenance json.RawMessage `json:"provenance"`
	}
	if err := json.Unmarshal(parts[0].meta["provenance"].(json.RawMessage), &stored.Provenance); err != nil {
		t.Fatal(err)
	}
	decoded, err := competition.DecodeMistakeProvenance(stored.Provenance)
	if err != nil {
		t.Fatalf("provenance rejected by mistake-svc validation: %v", err)
	}
	if decoded.BankContentID != contentID || decoded.BankRevision != 3 || decoded.PartLabel != "(1)" ||
		decoded.ContestCode != "contest.math.cmo" || decoded.Year != 2025 || decoded.SourceTitle != "授权样题" {
		t.Fatalf("wrong provenance: %+v", decoded)
	}
}
