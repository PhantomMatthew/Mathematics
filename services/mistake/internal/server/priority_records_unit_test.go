package server

import (
	"encoding/json"
	"math"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
)

func priorityTestPaper() priorityPaperInput {
	earned := 5.0
	return priorityPaperInput{
		ID: uuid.NewString(), Name: "Exam with all questions", SubjectID: 1, Kind: "exam", OccurredOn: "2026-10-29",
		Materials: "Shared passage", Questions: []priorityQuestion{
			{ID: uuid.NewString(), Number: "1(a)", StemText: "Correct question", MaxScore: 5, EarnedScore: &earned, Answer: "5", OriginalLocation: "page 1"},
			{ID: uuid.NewString(), Number: "1(b)", MaxScore: 5, Omitted: true, OriginalLocation: "page 2"},
		},
	}
}

func TestPriorityPaperScoringAndOmissions(t *testing.T) {
	uid := uuid.New()
	p := priorityTestPaper()
	if err := p.validate(uid); err != nil {
		t.Fatal(err)
	}
	d := priorityDocument{Kind: "paper", Payload: notebookValue(priorityPaper{priorityPaperInput: p, CreateHash: priorityHash(p)})}
	var result map[string]any
	if err := json.Unmarshal(priorityView(d), &result); err != nil {
		t.Fatal(err)
	}
	if result["total_max_score"] != float64(10) || result["scored_earned_score"] != float64(5) ||
		result["total_earned_score"] != nil || result["score_complete"] != false ||
		result["unanswered_count"] != float64(1) || result["question_count"] != float64(2) {
		t.Fatalf("incomplete scoring misrepresented: %#v", result)
	}
	if _, leaked := result["_create_hash"]; leaked {
		t.Fatal("internal fingerprint exposed")
	}
	zero := 0.0
	p.Questions[1].EarnedScore = &zero
	d.Payload = notebookValue(priorityPaper{priorityPaperInput: p})
	_ = json.Unmarshal(priorityView(d), &result)
	if result["total_earned_score"] != float64(5) || result["score_complete"] != true {
		t.Fatalf("complete score: %#v", result)
	}
	for _, invalid := range []float64{-1, 6, math.Inf(1), math.NaN()} {
		p.Questions[0].EarnedScore = &invalid
		if err := p.validate(uid); err == nil {
			t.Fatalf("accepted earned score %v", invalid)
		}
	}
	p = priorityTestPaper()
	p.Questions[1].Number = " " + p.Questions[0].Number + " "
	if err := p.validate(uid); err == nil {
		t.Fatal("duplicate question number accepted")
	}
	p = priorityTestPaper()
	p.Questions[1].ID = p.Questions[0].ID
	if err := p.validate(uid); err == nil {
		t.Fatal("duplicate question ID accepted")
	}
	p = priorityTestPaper()
	p.OccurredOn = "2026-02-30"
	if err := p.validate(uid); err == nil {
		t.Fatal("invalid source date accepted")
	}
}

func TestPriorityImagesAndWorkValidation(t *testing.T) {
	uid := uuid.New()
	for _, images := range [][]string{{uid.String() + "/2026-10/image.jpg"}, {"/uploads/dev/" + uid.String() + "/restored/image.png"}} {
		if err := priorityImages(uid, images); err != nil {
			t.Fatal(err)
		}
	}
	for _, ref := range []string{
		uuid.NewString() + "/2026-10/image.jpg",
		uid.String() + "/../image.jpg",
		uid.String() + "/2026-10/%2e%2e.jpg",
		uid.String() + "/2026-10/image.jpg?signature=untrusted",
		"https://untrusted.invalid/" + uid.String() + "/2026-10/image.jpg",
	} {
		if err := priorityImages(uid, []string{ref}); err == nil {
			t.Fatalf("accepted foreign/unsafe image %q", ref)
		}
	}
	w := priorityWorkInput{ID: uuid.NewString(), MistakeID: uuid.NewString(), Status: "guessed", Confidence: 20,
		Steps: []priorityStep{{ID: uuid.NewString(), Text: "I guessed the correct answer"}}}
	if err := w.validate(uid); err != nil {
		t.Fatal(err)
	}
	w.Status = "unable"
	if err := w.validate(uid); err != nil {
		t.Fatal(err)
	}
	w.Confidence = 101
	if err := w.validate(uid); err == nil {
		t.Fatal("unbounded confidence accepted")
	}
	w.Confidence = 0
	w.PaperID = uuid.NewString()
	if err := w.validate(uid); err == nil {
		t.Fatal("half paper target accepted")
	}
	w.PaperID = ""
	w.Steps = append(w.Steps, w.Steps[0])
	if err := w.validate(uid); err == nil {
		t.Fatal("duplicate step accepted")
	}
	w.ID = strings.ToUpper(uuid.NewString())
	if err := w.validate(uid); err == nil {
		t.Fatal("noncanonical UUID accepted")
	}
}

func TestPriorityFeedbackAndReviewProvenance(t *testing.T) {
	uid := uuid.New()
	w := priorityWork{priorityWorkInput: priorityWorkInput{ID: uuid.NewString(), MistakeID: uuid.NewString(), Status: "answered",
		Steps: []priorityStep{{ID: uuid.NewString(), Text: "step"}}}}
	f := priorityFeedbackInput{ID: w.ID, FeedbackID: uuid.NewString(), StepID: w.Steps[0].ID, Comment: "my correction"}
	if err := f.validate(w); err != nil || f.Source != "self_reported" {
		t.Fatalf("self feedback: %v %#v", err, f)
	}
	for _, source := range []string{"teacher_confirmed", "teacher", "ai", "verified"} {
		f.Source = source
		if err := f.validate(w); err == nil {
			t.Fatalf("accepted claimed source %q", source)
		}
	}
	f.Source = "imported_feedback"
	w.Feedback = []priorityFeedback{{priorityFeedbackInput: f, ActorID: uid.String(), CreatedAt: time.Now()}}
	r := priorityReviewInput{ID: w.ID, RequestID: uuid.NewString(), Reason: "Please reconsider step", FeedbackID: f.FeedbackID}
	if err := r.validate(w); err != nil || r.Action != "request" {
		t.Fatal(err)
	}
	w.ReviewRequests = []priorityReview{{priorityReviewInput: r, ActorID: uid.String(), Source: "self_reported", CreatedAt: time.Now()}}
	if err := priorityValidateHistory(w, uid); err != nil {
		t.Fatal(err)
	}
	var result map[string]any
	_ = json.Unmarshal(priorityView(priorityDocument{Kind: "work", Payload: notebookValue(w)}), &result)
	if result["open_review_requests"] != float64(1) || result["outcome"] != "unverified" {
		t.Fatalf("review implicitly resolved or owner grading trusted: %#v", result)
	}
	w.Feedback[0].Verified = true
	if err := priorityValidateHistory(w, uid); err == nil {
		t.Fatal("fabricated verification accepted from backup")
	}
	w.Feedback[0].Verified = false
	r.Action, r.Resolution = "resolve", "I corrected the explanation"
	w.ReviewRequests = append(w.ReviewRequests, priorityReview{priorityReviewInput: r, ActorID: uid.String(), Source: "self_reported", CreatedAt: time.Now()})
	if err := priorityValidateHistory(w, uid); err != nil {
		t.Fatal(err)
	}
	w.ReviewRequests[1].ActorID = uuid.NewString()
	if err := priorityValidateHistory(w, uid); err == nil {
		t.Fatal("foreign resolution provenance accepted")
	}
}

func TestPriorityBackupReferencesAndLegacyManifest(t *testing.T) {
	uid := uuid.New()
	b := notebookBackupManifest{FormatVersion: 1, OwnerID: uid.String()}
	if err := b.validate(uid); err != nil {
		t.Fatalf("old manifest without priority_documents: %v", err)
	}
	p := priorityTestPaper()
	if err := p.validate(uid); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC()
	paper := priorityPaper{priorityPaperInput: p, CreateHash: priorityHash(p)}
	work := priorityWork{priorityWorkInput: priorityWorkInput{
		ID: uuid.NewString(), PaperID: p.ID, QuestionID: p.Questions[0].ID, Status: "guessed",
	}}
	b.PriorityDocuments = []priorityDocument{
		{ID: paper.ID, UserID: uid.String(), Kind: "paper", Payload: notebookValue(paper), CreatedAt: now, UpdatedAt: now},
		{ID: work.ID, UserID: uid.String(), Kind: "work", Payload: notebookValue(work), CreatedAt: now, UpdatedAt: now},
	}
	if err := b.validate(uid); err != nil {
		t.Fatal(err)
	}
	work.QuestionID = uuid.NewString()
	b.PriorityDocuments[1].Payload = notebookValue(work)
	if err := b.validate(uid); err == nil {
		t.Fatal("foreign question relationship accepted")
	}
	b.PriorityDocuments = b.PriorityDocuments[:1]
	paper.Questions[0].MistakeID = uuid.NewString()
	b.PriorityDocuments[0].Payload = notebookValue(paper)
	if err := b.validate(uid); err == nil {
		t.Fatal("foreign paper mistake accepted")
	}
}
