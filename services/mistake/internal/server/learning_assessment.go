package server

import (
	"context"
	"encoding/json"
	"math"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	llmgatewayv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/learningai"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type learningAssessmentCorrection struct {
	Text      string    `json:"text"`
	Confirmed bool      `json:"confirmed"`
	CreatedAt time.Time `json:"created_at"`
}

type learningAssessmentGrade struct {
	Steps       []learningai.GradeStep `json:"steps"`
	Total       float64                `json:"total"`
	MaxPoints   float64                `json:"max_points"`
	Unscored    int                    `json:"unscored"`
	Provisional bool                   `json:"provisional"`
	RequestID   string                 `json:"request_id"`
	InputHash   string                 `json:"input_hash"`
	Provenance  learningAIProvenance   `json:"provenance"`
	CreatedAt   time.Time              `json:"created_at"`
}

type learningAssessmentManualStep struct {
	ID       string   `json:"id"`
	Points   *float64 `json:"points"`
	Evidence string   `json:"evidence"`
}

type learningAssessmentDecision struct {
	Decision       string                         `json:"decision"`
	Note           string                         `json:"note"`
	Steps          []learningAssessmentManualStep `json:"steps"`
	Total          float64                        `json:"total"`
	MaxPoints      float64                        `json:"max_points"`
	Unscored       int                            `json:"unscored"`
	ActorID        string                         `json:"actor_id"`
	Provenance     string                         `json:"provenance"`
	ExpertVerified bool                           `json:"expert_verified"`
	Certified      bool                           `json:"certified"`
	CreatedAt      time.Time                      `json:"created_at"`
}

type learningAssessment struct {
	ID                      string                         `json:"id"`
	Source                  learningai.Source              `json:"source"`
	Mode                    string                         `json:"mode"`
	Images                  []string                       `json:"images"`
	OriginalTranscript      string                         `json:"original_transcript"`
	Transcript              string                         `json:"transcript"`
	TranscriptionProvenance string                         `json:"transcription_provenance"`
	OCRProvenance           *learningAIOCRProvenance       `json:"ocr_provenance"`
	TranscriptConfirmed     bool                           `json:"transcript_confirmed"`
	Corrections             []learningAssessmentCorrection `json:"corrections"`
	Rubric                  []learningai.RubricStep        `json:"rubric"`
	RubricDeclaration       string                         `json:"rubric_declaration"`
	RubricExpertReviewed    bool                           `json:"rubric_expert_reviewed"`
	Grade                   *learningAssessmentGrade       `json:"grade"`
	FinalDecision           *learningAssessmentDecision    `json:"final_decision"`
	Feedback                []learningAIFeedback           `json:"feedback"`
	Status                  string                         `json:"status"`
	AutomatedSupported      bool                           `json:"automated_supported"`
	UnsupportedFields       []string                       `json:"unsupported_fields"`
	SoftwareReady           bool                           `json:"software_ready"`
	ExpertAccuracyValidated bool                           `json:"expert_accuracy_validated"`
	MasteryEligible         bool                           `json:"mastery_eligible"`
	TeacherReviewSupported  bool                           `json:"teacher_review_supported"`
	Limitations             string                         `json:"limitations"`
	CreatedAt               time.Time                      `json:"created_at"`
	ExpiresAt               time.Time                      `json:"expires_at"`
}

func learningAssessmentRead(ctx context.Context, tx pgx.Tx, uid uuid.UUID, id string) (learningAssessment, error) {
	var out learningAssessment
	var raw []byte
	err := tx.QueryRow(ctx, `SELECT payload FROM learning_assessments
		WHERE id=$1 AND user_id=$2 AND expires_at>clock_timestamp() FOR UPDATE`, id, uid).Scan(&raw)
	if err != nil {
		return out, err
	}
	err = json.Unmarshal(raw, &out)
	return out, err
}

func learningAssessmentAuthorize(ctx context.Context, tx pgx.Tx, uid uuid.UUID, assessment learningAssessment) error {
	evidence, err := learningAISource(ctx, tx, uid, assessment.Source)
	if err != nil {
		return err
	}
	current := map[string]bool{}
	for _, image := range evidence.Images {
		current[image] = true
	}
	for _, image := range assessment.Images {
		if !current[image] {
			return status.Error(codes.FailedPrecondition, "assessment source evidence changed; create a new assessment")
		}
	}
	return priorityImages(uid, assessment.Images)
}

func (s *MistakeServer) learningAssessment(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte, llm llmgatewayv1.LLMGatewayServiceClient) (json.RawMessage, error) {
	now := time.Now().UTC()
	if op == "list" {
		var req struct{}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		rows, err := tx.Query(ctx, `SELECT payload FROM learning_assessments WHERE user_id=$1
			AND expires_at>clock_timestamp() ORDER BY created_at DESC,id LIMIT 100`, uid)
		if err != nil {
			return nil, err
		}
		var records []learningAssessment
		for rows.Next() {
			var raw []byte
			var assessment learningAssessment
			if err := rows.Scan(&raw); err != nil {
				rows.Close()
				return nil, err
			}
			if err := json.Unmarshal(raw, &assessment); err != nil {
				rows.Close()
				return nil, err
			}
			records = append(records, assessment)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return nil, err
		}
		items := []any{}
		for _, record := range records {
			if err := learningAssessmentAuthorize(ctx, tx, uid, record); err != nil {
				if learningAISourceUnavailable(err) || status.Code(err) == codes.FailedPrecondition {
					continue
				}
				return nil, err
			}
			items = append(items, map[string]any{"id": record.ID, "source": record.Source.Citation,
				"mode": record.Mode, "status": record.Status, "created_at": record.CreatedAt,
				"expires_at": record.ExpiresAt, "mastery_eligible": false, "expert_accuracy_validated": false})
		}
		return notebookValue(map[string]any{"items": items}), nil
	}
	if op == "delete-all" {
		var req struct{}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		return learningAIForget(ctx, tx, uid, "learning_assessments", learningai.AssessmentPurpose, "")
	}
	if op == "create" {
		var req struct {
			ID     string            `json:"id"`
			Source learningai.Source `json:"source"`
			Mode   string            `json:"mode"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if _, err := priorityUUID(req.ID); err != nil {
			return nil, err
		}
		if req.Mode != "handwritten" && req.Mode != "oral" && req.Mode != "lab" && req.Mode != "practical" {
			return nil, notebookInvalid("assessment mode must be handwritten, oral, lab or practical")
		}
		if req.Source.Kind == "lesson" {
			return nil, notebookInvalid("assessment requires an owned mistake, work or paper source, not a lesson")
		}
		source, err := learningAISource(ctx, tx, uid, req.Source)
		if err != nil {
			return nil, err
		}
		// Reuse existing owned references, never fetch user-supplied image URLs.
		images := []string{}
		seen := map[string]bool{}
		for _, image := range source.Images {
			if !seen[image] {
				images = append(images, image)
				seen[image] = true
			}
		}
		if err := priorityImages(uid, images); err != nil {
			return nil, err
		}
		if req.Mode == "handwritten" && len(images) == 0 {
			return nil, notebookInvalid("handwritten assessment requires images already attached to the owned source")
		}
		old, err := learningAssessmentRead(ctx, tx, uid, req.ID)
		if err == nil {
			if old.Source != req.Source || old.Mode != req.Mode {
				return nil, priorityConflict()
			}
			if err := learningAssessmentAuthorize(ctx, tx, uid, old); err != nil {
				return nil, err
			}
			return notebookValue(old), nil
		}
		if err != pgx.ErrNoRows {
			return nil, err
		}
		if err := learningAIEntityQuota(ctx, tx, uid, "learning_assessments"); err != nil {
			return nil, err
		}
		assessment := learningAssessment{
			ID: req.ID, Source: req.Source, Mode: req.Mode, Images: images,
			OriginalTranscript: "", Transcript: "", TranscriptionProvenance: "manual_required_no_handwriting_ocr",
			Corrections: []learningAssessmentCorrection{}, Rubric: []learningai.RubricStep{},
			Feedback: []learningAIFeedback{}, Status: "needs_transcription",
			AutomatedSupported: req.Mode == "handwritten", SoftwareReady: true,
			UnsupportedFields: []string{"handwriting_accuracy", "identity", "independent_mastery", "expert_certification", "legal_rubric_validity"},
			Limitations:       "Owner-only provisional workflow. Existing OCR is not validated for handwriting/process accuracy. Confirm or manually transcribe before grading. Rubrics are user-declared, never automatically expert-reviewed. Expert accuracy/legal rubric validation is external. Teacher review uses the existing selected-work sharing workflow only; this endpoint grants no teacher access.",
			CreatedAt:         now, ExpiresAt: now.AddDate(0, 0, 90),
		}
		if req.Mode != "handwritten" {
			assessment.UnsupportedFields = append(assessment.UnsupportedFields,
				"automated_oral_fluency", "automated_lab_safety", "automated_physical_performance")
			assessment.Limitations += " Oral/lab/practical evidence supports a self-reported manual checklist only, not text-based automated certification."
		}
		if source.OCRApplied && strings.TrimSpace(source.OCRText) != "" && learningai.Bounded(source.OCRText, 12000) {
			assessment.OriginalTranscript, assessment.Transcript = source.OCRText, source.OCRText
			assessment.TranscriptionProvenance = "existing_source_ocr_unverified_handwriting_scope"
			assessment.Status = "needs_confirmation"
			assessment.OCRProvenance = source.OCRProvenance
		}
		if _, err := tx.Exec(ctx, `INSERT INTO learning_assessments(id,user_id,payload,expires_at) VALUES($1,$2,$3,$4)`,
			req.ID, uid, notebookValue(assessment), assessment.ExpiresAt); err != nil {
			return nil, err
		}
		return notebookValue(assessment), nil
	}
	if op == "delete" {
		var req struct {
			ID string `json:"id"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if _, err := priorityUUID(req.ID); err != nil {
			return nil, err
		}
		return learningAIForget(ctx, tx, uid, "learning_assessments", learningai.AssessmentPurpose, req.ID)
	}
	if op == "get" {
		var req struct {
			ID string `json:"id"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if _, err := priorityUUID(req.ID); err != nil {
			return nil, err
		}
		assessment, err := learningAssessmentRead(ctx, tx, uid, req.ID)
		if err != nil {
			return nil, err
		}
		if err := learningAssessmentAuthorize(ctx, tx, uid, assessment); err != nil {
			return nil, err
		}
		return notebookValue(assessment), nil
	}
	return s.learningAssessmentMutate(ctx, tx, uid, op, payload, llm, now)
}

func (s *MistakeServer) learningAssessmentMutate(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte, llm llmgatewayv1.LLMGatewayServiceClient, now time.Time) (json.RawMessage, error) {
	// Decode operation-specific payloads strictly below; this first pass obtains
	// the ID only, and never authorizes or invokes a model by itself.
	var identity struct {
		ID string `json:"id"`
	}
	if len(payload) > 65536 || json.Unmarshal(payload, &identity) != nil {
		return nil, notebookInvalid("bounded assessment JSON required")
	}
	if _, err := priorityUUID(identity.ID); err != nil {
		return nil, err
	}
	assessment, err := learningAssessmentRead(ctx, tx, uid, identity.ID)
	if err != nil {
		return nil, err
	}
	if err := learningAssessmentAuthorize(ctx, tx, uid, assessment); err != nil {
		return nil, err
	}
	switch op {
	case "transcription":
		var req struct {
			ID        string `json:"id"`
			Text      string `json:"text"`
			Confirmed bool   `json:"confirmed"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if !req.Confirmed || strings.TrimSpace(req.Text) == "" || !learningai.Bounded(req.Text, 12000) {
			return nil, notebookInvalid("personally confirmed transcription of 1..12000 characters required")
		}
		if assessment.TranscriptConfirmed && assessment.Transcript == req.Text {
			return notebookValue(assessment), nil
		}
		if len(assessment.Corrections) >= 10 {
			return nil, status.Error(codes.ResourceExhausted, "transcription revision limit reached")
		}
		if assessment.OriginalTranscript == "" && len(assessment.Corrections) == 0 {
			assessment.OriginalTranscript = req.Text
		}
		assessment.Transcript, assessment.TranscriptConfirmed = req.Text, true
		if assessment.TranscriptionProvenance == "existing_source_ocr_unverified_handwriting_scope" {
			if req.Text == assessment.OriginalTranscript {
				assessment.TranscriptionProvenance = "existing_source_ocr_owner_confirmed"
			} else {
				assessment.TranscriptionProvenance = "existing_source_ocr_owner_corrected"
			}
		} else if !strings.HasPrefix(assessment.TranscriptionProvenance, "existing_source_ocr") {
			assessment.TranscriptionProvenance = "manual_owner_confirmed_not_ocr"
		} else {
			assessment.TranscriptionProvenance = "existing_source_ocr_owner_corrected"
		}
		assessment.Corrections = append(assessment.Corrections, learningAssessmentCorrection{Text: req.Text, Confirmed: true, CreatedAt: now})
		assessment.Grade, assessment.FinalDecision = nil, nil
		learningAssessmentStatus(&assessment)
	case "rubric":
		var req struct {
			ID          string                  `json:"id"`
			Steps       []learningai.RubricStep `json:"steps"`
			Declaration string                  `json:"declaration"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if req.Declaration != "user_declared" {
			return nil, notebookInvalid("rubric declaration must be user_declared; expert review cannot be self-asserted")
		}
		if err := learningAssessmentRubric(req.Steps); err != nil {
			return nil, err
		}
		if learningAIHash(assessment.Rubric) == learningAIHash(req.Steps) {
			return notebookValue(assessment), nil
		}
		assessment.Rubric, assessment.RubricDeclaration = req.Steps, req.Declaration
		assessment.RubricExpertReviewed = false
		assessment.Grade, assessment.FinalDecision = nil, nil
		learningAssessmentStatus(&assessment)
	case "feedback":
		var req struct {
			ID   string `json:"id"`
			Text string `json:"text"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if strings.TrimSpace(req.Text) == "" || !learningai.Bounded(req.Text, 2000) {
			return nil, notebookInvalid("feedback must contain 1..2000 characters")
		}
		if len(assessment.Feedback) >= 20 {
			return nil, status.Error(codes.ResourceExhausted, "assessment feedback limit reached")
		}
		assessment.Feedback = append(assessment.Feedback, learningAIFeedback{Kind: "owner_review", Text: req.Text, CreatedAt: now})
	case "finalize":
		var req struct {
			ID       string                         `json:"id"`
			Decision string                         `json:"decision"`
			Note     string                         `json:"note"`
			Steps    []learningAssessmentManualStep `json:"steps"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if !assessment.TranscriptConfirmed || len(assessment.Rubric) == 0 {
			return nil, status.Error(codes.FailedPrecondition, "confirmed transcription and an explicit rubric are required before a manual decision")
		}
		if (req.Decision != "accepted" && req.Decision != "rejected" && req.Decision != "revised") ||
			strings.TrimSpace(req.Note) == "" || !learningai.Bounded(req.Note, 2000) {
			return nil, notebookInvalid("manual decision requires accepted/rejected/revised and a 1..2000 character note")
		}
		total, max, unscored, err := learningAssessmentManual(req.Steps, assessment.Rubric)
		if err != nil {
			return nil, err
		}
		assessment.FinalDecision = &learningAssessmentDecision{
			Decision: req.Decision, Note: req.Note, Steps: req.Steps,
			Total: total, MaxPoints: max, Unscored: unscored,
			ActorID: uid.String(), Provenance: "owner_manual_self_review_not_teacher_or_expert",
			ExpertVerified: false, Certified: false, CreatedAt: now,
		}
		assessment.Status = "manual_decision_recorded"
	case "preview", "grade":
		var req struct {
			ID              string `json:"id"`
			RequestID       string `json:"request_id,omitempty"`
			PreviewToken    string `json:"preview_token,omitempty"`
			ExternalConsent bool   `json:"external_consent,omitempty"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if assessment.Mode != "handwritten" {
			return nil, status.Error(codes.FailedPrecondition, "automated oral/lab/practical assessment is unsupported; use evidence-backed manual rubric decisions")
		}
		if !assessment.TranscriptConfirmed || len(assessment.Rubric) == 0 {
			return nil, status.Error(codes.FailedPrecondition, "review and confirm the transcription, then declare a rubric before grading")
		}
		messages := learningAssessmentPrompt(assessment)
		if err := learningAIContext(messages); err != nil {
			return nil, err
		}
		if op == "preview" {
			return learningAIPreview(messages), nil
		}
		if assessment.Grade != nil && assessment.Grade.RequestID == req.RequestID {
			if !req.ExternalConsent || assessment.Grade.InputHash != req.PreviewToken || req.PreviewToken != learningAIPreviewToken(messages, "") {
				return nil, priorityConflict()
			}
			return notebookValue(assessment), nil
		}
		if assessment.FinalDecision != nil {
			return nil, status.Error(codes.FailedPrecondition, "a manual decision is already recorded; model output cannot replace it")
		}
		var grades learningai.GradeOutput
		completion, err := s.learningAIComplete(ctx, uid, assessment.ID, req.RequestID, learningai.AssessmentPurpose, "",
			req.PreviewToken, req.ExternalConsent, messages, llm, func(raw []byte) error {
				var err error
				grades, err = learningai.ParseGrades(raw, assessment.Rubric, assessment.Transcript)
				return err
			})
		if err != nil {
			return nil, err
		}
		if err := learningAIMarkAssistance(ctx, tx, uid, []learningai.Source{assessment.Source}); err != nil {
			return nil, err
		}
		total, max, unscored := 0.0, 0.0, 0
		for _, step := range assessment.Rubric {
			max += step.MaxPoints
		}
		for _, step := range grades.Steps {
			if step.Points == nil {
				unscored++
			} else {
				total += *step.Points
			}
		}
		assessment.Grade = &learningAssessmentGrade{Steps: grades.Steps, Total: total,
			MaxPoints: max, Unscored: unscored, Provisional: true, RequestID: req.RequestID,
			InputHash: req.PreviewToken, Provenance: completion.Provenance, CreatedAt: now}
		assessment.Status = "provisional_graded"
	default:
		return nil, notebookInvalid("unknown assessment operation")
	}
	raw := notebookValue(assessment)
	_, err = tx.Exec(ctx, `UPDATE learning_assessments SET payload=$3,updated_at=clock_timestamp()
		WHERE id=$1 AND user_id=$2`, assessment.ID, uid, raw)
	return raw, err
}

func learningAssessmentStatus(a *learningAssessment) {
	if !a.TranscriptConfirmed {
		a.Status = "needs_transcription"
	} else if len(a.Rubric) == 0 {
		a.Status = "needs_rubric"
	} else if a.Mode != "handwritten" {
		a.Status = "manual_review_required"
	} else {
		a.Status = "ready_for_grading"
	}
}

func learningAssessmentRubric(steps []learningai.RubricStep) error {
	if len(steps) < 1 || len(steps) > 30 {
		return notebookInvalid("rubric needs 1..30 explicit steps")
	}
	seen := map[string]bool{}
	for _, step := range steps {
		if strings.TrimSpace(step.ID) == "" || !learningai.Bounded(step.ID, 80) || seen[step.ID] ||
			strings.TrimSpace(step.Criterion) == "" || !learningai.Bounded(step.Criterion, 2000) ||
			math.IsNaN(step.MaxPoints) || math.IsInf(step.MaxPoints, 0) || step.MaxPoints < 0 || step.MaxPoints > 1000 {
			return notebookInvalid("rubric steps require distinct IDs, 1..2000 character criteria and finite max_points 0..1000")
		}
		seen[step.ID] = true
	}
	return nil
}

func learningAssessmentManual(steps []learningAssessmentManualStep, rubric []learningai.RubricStep) (float64, float64, int, error) {
	total, max, unscored := 0.0, 0.0, 0
	if len(steps) != len(rubric) {
		return total, max, unscored, notebookInvalid("manual decision must explicitly address every rubric step")
	}
	allowed := map[string]learningai.RubricStep{}
	seen := map[string]bool{}
	for _, step := range rubric {
		allowed[step.ID] = step
		max += step.MaxPoints
	}
	for _, step := range steps {
		r, ok := allowed[step.ID]
		if !ok || seen[step.ID] || strings.TrimSpace(step.Evidence) == "" || !learningai.Bounded(step.Evidence, 2000) {
			return total, max, unscored, notebookInvalid("manual steps need exact rubric IDs and explicit evidence/unsupported observations")
		}
		seen[step.ID] = true
		if step.Points == nil {
			unscored++
		} else {
			if math.IsNaN(*step.Points) || math.IsInf(*step.Points, 0) || *step.Points < 0 || *step.Points > r.MaxPoints {
				return total, max, unscored, notebookInvalid("manual points outside rubric bounds")
			}
			total += *step.Points
		}
	}
	return total, max, unscored, nil
}

func learningAssessmentPrompt(a learningAssessment) []learningai.Message {
	// No image key, OCR original, feedback, previous grades, owner identity or
	// reference answer is included. This exact text is displayed before consent.
	data := notebookValue(map[string]any{"source": a.Source, "transcript": a.Transcript,
		"rubric": a.Rubric, "rubric_declaration": "user_declared", "rubric_expert_reviewed": false,
		"provisional": true, "mastery_eligible": false})
	return []learningai.Message{{Role: "system", Content: learningai.AssessmentSystem}, {Role: "user", Content: string(data)}}
}
