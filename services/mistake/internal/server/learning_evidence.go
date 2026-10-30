package server

import (
	"context"
	"encoding/json"
	"errors"
	"math/big"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type evidenceOption struct {
	Key  string `json:"key"`
	Text string `json:"text"`
}

type evidenceProblem struct {
	StemText  string           `json:"stem_text"`
	StemLatex string           `json:"stem_latex,omitempty"`
	Images    []string         `json:"images,omitempty"`
	Options   []evidenceOption `json:"options,omitempty"`
}

type evidenceSubmission struct {
	SubmissionID string    `json:"submission_id"`
	Answer       string    `json:"answer"`
	Independent  bool      `json:"independent"`
	HintsUsed    bool      `json:"hints_used"`
	SelfCorrect  *bool     `json:"self_correct,omitempty"`
	IsCorrect    *bool     `json:"is_correct"`
	GradedBy     string    `json:"graded_by"`
	Eligible     bool      `json:"eligible"`
	Reasons      []string  `json:"reasons"`
	SubmittedAt  time.Time `json:"submitted_at"`
}

type evidenceCheck struct {
	ID               string              `json:"id"`
	MistakeID        string              `json:"mistake_id"`
	Kind             string              `json:"kind"`
	DelayDays        int                 `json:"delay_days"`
	ProblemID        string              `json:"problem_id"`
	Problem          evidenceProblem     `json:"problem"`
	ExpectedAnswer   string              `json:"expected_answer"`
	Analysis         string              `json:"analysis"`
	AvailableAt      time.Time           `json:"available_at"`
	CreatedAt        time.Time           `json:"created_at"`
	RevealedAt       *time.Time          `json:"revealed_at,omitempty"`
	Submission       *evidenceSubmission `json:"submission,omitempty"`
	GenerationSetID  string              `json:"generation_set_id,omitempty"`
	GenerationStatus string              `json:"generation_status,omitempty"`
}

type evidenceMaterial struct {
	ID             string    `json:"id"`
	KpID           int64     `json:"kp_id"`
	Title          string    `json:"title"`
	Explanation    string    `json:"explanation"`
	WorkedExample  string    `json:"worked_example"`
	PracticePrompt string    `json:"practice_prompt"`
	PracticeAnswer string    `json:"practice_answer"`
	SourceTitle    string    `json:"source_title"`
	Provenance     string    `json:"provenance"`
	Completed      bool      `json:"completed"`
	CreatedAt      time.Time `json:"created_at"`
	UpdatedAt      time.Time `json:"updated_at"`
}

func evidenceDocument(ctx context.Context, tx pgx.Tx, uid uuid.UUID, id, kind string, target any) error {
	if _, err := notebookUUID(id); err != nil {
		return err
	}
	var raw []byte
	err := tx.QueryRow(ctx, `SELECT payload || jsonb_build_object('id',id,'created_at',created_at,'updated_at',updated_at)
		FROM priority_learning_documents WHERE id=$1 AND user_id=$2 AND kind=$3`, id, uid, kind).Scan(&raw)
	if err != nil {
		return err
	}
	if err := json.Unmarshal(raw, target); err != nil {
		return status.Error(codes.Internal, "invalid stored learning document")
	}
	return nil
}

func evidenceSave(ctx context.Context, tx pgx.Tx, uid uuid.UUID, id, kind string, value any, create bool) error {
	raw, err := json.Marshal(value)
	if err != nil {
		return err
	}
	if len(raw) > 256<<10 {
		return status.Error(codes.ResourceExhausted, "learning document exceeds 256 KiB")
	}
	if create {
		var count int
		if err := tx.QueryRow(ctx, `SELECT count(*) FROM priority_learning_documents WHERE user_id=$1 AND kind=$2`, uid, kind).Scan(&count); err != nil {
			return err
		}
		if count >= 2000 {
			return status.Error(codes.ResourceExhausted, "learning document quota reached")
		}
		_, err = tx.Exec(ctx, `INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,$3,$4)`,
			id, uid, kind, raw)
		return err
	}
	tag, err := tx.Exec(ctx, `UPDATE priority_learning_documents SET payload=$4,updated_at=clock_timestamp()
		WHERE id=$1 AND user_id=$2 AND kind=$3`, id, uid, kind, raw)
	if err == nil && tag.RowsAffected() == 0 {
		return pgx.ErrNoRows
	}
	return err
}

func (s *MistakeServer) learningEvidence(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	switch op {
	case "evidence.check.create":
		return evidenceCheckCreate(ctx, tx, uid, payload)
	case "evidence.check.list", "evidence.check.get", "evidence.check.submit", "evidence.check.reveal":
		return evidenceCheckAction(ctx, tx, uid, op, payload)
	case "evidence.material.create", "evidence.material.list", "evidence.material.get", "evidence.material.update", "evidence.material.complete":
		return evidenceMaterialAction(ctx, tx, uid, op, payload)
	case "evidence.remediation", "evidence.summary":
		var q notebookQuery
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
		if err := q.validate(true); err != nil {
			return nil, err
		}
		if err := notebookOwnMistake(ctx, tx, uid, q.ID, false); err != nil {
			return nil, err
		}
		if op == "evidence.summary" {
			return evidenceSummary(ctx, tx, uid, q.ID)
		}
		return evidenceRemediation(ctx, tx, uid, q.ID)
	default:
		return nil, notebookInvalid("unsupported learning evidence operation")
	}
}

func evidenceCheckView(c evidenceCheck, now time.Time) json.RawMessage {
	raw := notebookValue(c)
	var view map[string]any
	_ = json.Unmarshal(raw, &view)
	delete(view, "expected_answer")
	delete(view, "analysis")
	view["novelty_scope"] = "recorded_activity_only"
	view["mastery_changed"] = false
	view["status"] = "ready"
	if now.Before(c.AvailableAt) {
		view["status"] = "scheduled"
		delete(view, "problem")
	}
	if c.RevealedAt != nil {
		view["status"] = "revealed"
	}
	if c.Submission != nil {
		view["status"] = "submitted"
	}
	if c.ProblemID == "" {
		view["status"] = "generating"
		delete(view, "problem")
		if c.GenerationStatus == "failed" {
			view["status"] = "generation_failed"
			view["message"] = "No unused verified question was generated. Review the generation result before requesting a new check."
		}
	}
	view["answer_revealed"] = c.RevealedAt != nil || c.Submission != nil
	if c.RevealedAt != nil || c.Submission != nil {
		view["answer"] = c.ExpectedAnswer
		view["analysis"] = c.Analysis
	}
	return notebookValue(view)
}

func evidenceStem(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) {
			return -1
		}
		return unicode.ToLower(r)
	}, s)
}

func evidenceCheckCreate(ctx context.Context, tx pgx.Tx, uid uuid.UUID, payload []byte) (json.RawMessage, error) {
	var req struct {
		ID              string `json:"id"`
		MistakeID       string `json:"mistake_id"`
		Kind            string `json:"kind"`
		DelayDays       int    `json:"delay_days"`
		GenerationSetID string `json:"generation_set_id,omitempty"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	id, err := notebookUUID(req.ID)
	if err != nil {
		return nil, err
	}
	req.ID = id.String()
	mistakeID, err := notebookUUID(req.MistakeID)
	if err != nil {
		return nil, err
	}
	req.MistakeID = mistakeID.String()
	if req.Kind != "transfer" && req.Kind != "delayed" {
		return nil, notebookInvalid("check kind must be transfer or delayed")
	}
	if req.Kind == "delayed" && req.DelayDays == 0 {
		req.DelayDays = 7
	}
	if (req.Kind == "transfer" && req.DelayDays != 0) || req.DelayDays < 0 || req.DelayDays > 30 {
		return nil, notebookInvalid("delayed checks require 1..30 days; transfer checks have no delay")
	}
	if err := notebookOwnMistake(ctx, tx, uid, req.MistakeID, false); err != nil {
		return nil, err
	}
	var saved evidenceCheck
	err = evidenceDocument(ctx, tx, uid, req.ID, "check", &saved)
	if err == nil {
		if saved.MistakeID != req.MistakeID || saved.Kind != req.Kind || saved.DelayDays != req.DelayDays {
			return nil, status.Error(codes.AlreadyExists, "CHECK_ID_CONFLICT")
		}
		if req.GenerationSetID != "" && saved.GenerationSetID == "" && saved.ProblemID == "" {
			var ownSet bool
			if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM practice_sets p JOIN generation_tasks t ON t.practice_set_id=p.id
				WHERE p.id::text=$1 AND p.user_id=$2 AND p.check_request_id=$3::uuid AND t.user_id=$2 AND t.mistake_id=$4::uuid)`,
				req.GenerationSetID, uid, req.ID, req.MistakeID).Scan(&ownSet); err != nil {
				return nil, err
			}
			if !ownSet {
				return nil, notebookInvalid("check generation must belong to this check and source mistake")
			}
			saved.GenerationSetID = req.GenerationSetID
			if err := evidenceSave(ctx, tx, uid, saved.ID, "check", saved, false); err != nil {
				return nil, err
			}
		}
		if err := evidenceResolveCheck(ctx, tx, uid, &saved); err != nil {
			return nil, err
		}
		return evidenceCheckView(saved, time.Now().UTC()), nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	now := time.Now().UTC()
	saved = evidenceCheck{ID: req.ID, MistakeID: req.MistakeID, Kind: req.Kind, DelayDays: req.DelayDays,
		AvailableAt: now.Add(time.Duration(req.DelayDays) * 24 * time.Hour), CreatedAt: now, GenerationStatus: "pending"}
	if err := evidenceSelectCheckProblem(ctx, tx, uid, &saved); err != nil {
		return nil, err
	}
	if err := evidenceSave(ctx, tx, uid, req.ID, "check", saved, true); err != nil {
		return nil, err
	}
	if err := evidenceDocument(ctx, tx, uid, req.ID, "check", &saved); err != nil {
		return nil, err
	}
	return evidenceCheckView(saved, now), nil
}

func evidenceSelectCheckProblem(ctx context.Context, tx pgx.Tx, uid uuid.UUID, check *evidenceCheck) error {
	var seenRaw []byte
	if err := tx.QueryRow(ctx, `SELECT coalesce(jsonb_agg(stem),'[]') FROM (
		SELECT content->>'stem_text' stem FROM mistakes WHERE user_id=$1
		UNION ALL SELECT d.payload->'problem'->>'stem_text' FROM priority_learning_documents d WHERE d.user_id=$1 AND d.kind='check'
		UNION ALL SELECT g.content->>'stem_text' FROM generated_problems g JOIN practice_items i ON i.problem_id=g.id
		JOIN practice_sets p ON p.id=i.set_id WHERE p.user_id=$1 AND (p.id::text<>$2 OR p.status IN ('IN_PROGRESS','FINISHED'))
	) s`, uid, check.GenerationSetID).Scan(&seenRaw); err != nil {
		return err
	}
	var stems []*string
	if err := json.Unmarshal(seenRaw, &stems); err != nil {
		return err
	}
	seen := map[string]bool{}
	for _, stem := range stems {
		if stem != nil {
			seen[evidenceStem(*stem)] = true
		}
	}
	rows, err := tx.Query(ctx, `SELECT g.id::text,g.content FROM generated_problems g
		WHERE g.user_id=$1 AND g.mistake_id=$2 AND g.status='ACTIVE' AND g.verify_method IN ('CROSS_MODEL','ARBITRATED')
		AND NOT EXISTS(SELECT 1 FROM practice_items i WHERE i.problem_id=g.id AND i.set_id::text<>$3)
		AND ($3='' OR EXISTS(SELECT 1 FROM practice_items i JOIN practice_sets p ON p.id=i.set_id
			WHERE i.problem_id=g.id AND p.id::text=$3 AND p.user_id=$1 AND p.status='READY'))
		AND NOT EXISTS(SELECT 1 FROM practice_attempts a WHERE a.problem_id=g.id AND a.user_id=$1)
		AND NOT EXISTS(SELECT 1 FROM priority_learning_documents d WHERE d.user_id=$1 AND d.kind='check' AND d.payload->>'problem_id'=g.id::text)
		ORDER BY g.created_at,g.id LIMIT 200`, uid, check.MistakeID, check.GenerationSetID)
	if err != nil {
		return err
	}
	var problemID, answer, analysis string
	var problem evidenceProblem
	for rows.Next() {
		var id string
		var raw []byte
		if err := rows.Scan(&id, &raw); err != nil {
			rows.Close()
			return err
		}
		var content struct {
			evidenceProblem
			Answer   string `json:"answer"`
			Analysis string `json:"analysis"`
		}
		if err := json.Unmarshal(raw, &content); err != nil {
			continue
		}
		if evidenceStem(content.StemText) == "" || seen[evidenceStem(content.StemText)] || strings.TrimSpace(content.Answer) == "" {
			continue
		}
		problemID, problem, answer, analysis = id, content.evidenceProblem, content.Answer, content.Analysis
		break
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	if problemID == "" {
		return nil
	}
	check.ProblemID, check.Problem, check.ExpectedAnswer, check.Analysis = problemID, problem, answer, analysis
	check.GenerationStatus = "ready"
	return nil
}

func evidenceResolveCheck(ctx context.Context, tx pgx.Tx, uid uuid.UUID, check *evidenceCheck) error {
	if check.ProblemID != "" || check.GenerationSetID == "" || check.GenerationStatus == "failed" {
		return nil
	}
	var generationExists bool
	if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM practice_sets WHERE id::text=$1 AND user_id=$2 AND check_request_id=$3::uuid)`,
		check.GenerationSetID, uid, check.ID).Scan(&generationExists); err != nil {
		return err
	}
	if !generationExists {
		check.GenerationStatus = "failed"
		return evidenceSave(ctx, tx, uid, check.ID, "check", check, false)
	}
	if err := evidenceSelectCheckProblem(ctx, tx, uid, check); err != nil {
		return err
	}
	if check.ProblemID == "" {
		var settled bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM generation_tasks WHERE practice_set_id::text=$1 AND user_id=$2)
			AND NOT EXISTS(SELECT 1 FROM generation_tasks WHERE practice_set_id::text=$1 AND user_id=$2 AND status IN ('PENDING','GENERATING','VERIFYING'))`,
			check.GenerationSetID, uid).Scan(&settled); err != nil {
			return err
		}
		if !settled {
			return nil
		}
		check.GenerationStatus = "failed"
	}
	return evidenceSave(ctx, tx, uid, check.ID, "check", check, false)
}

func evidenceCheckAction(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	if op == "evidence.check.list" {
		var q notebookQuery
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
		if err := q.validate(false); err != nil {
			return nil, err
		}
		items, err := notebookRows(ctx, tx, `SELECT payload || jsonb_build_object('created_at',created_at) FROM priority_learning_documents
			WHERE user_id=$1 AND kind='check' AND ($2='' OR id>NULLIF($2,'')::uuid) ORDER BY id LIMIT $3`,
			uid, q.Cursor, q.Limit+1)
		if err != nil {
			return nil, err
		}
		for i, raw := range items {
			var check evidenceCheck
			if err := json.Unmarshal(raw, &check); err != nil {
				return nil, err
			}
			if err := evidenceResolveCheck(ctx, tx, uid, &check); err != nil {
				return nil, err
			}
			items[i] = evidenceCheckView(check, time.Now().UTC())
		}
		return notebookPage(items, q.Limit), nil
	}
	var req struct {
		ID           string `json:"id"`
		SubmissionID string `json:"submission_id"`
		Answer       string `json:"answer"`
		Independent  bool   `json:"independent"`
		HintsUsed    bool   `json:"hints_used"`
		SelfCorrect  *bool  `json:"self_correct"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	var saved evidenceCheck
	if err := evidenceDocument(ctx, tx, uid, req.ID, "check", &saved); err != nil {
		return nil, err
	}
	if err := notebookOwnMistake(ctx, tx, uid, saved.MistakeID, false); err != nil {
		return nil, err
	}
	if err := evidenceResolveCheck(ctx, tx, uid, &saved); err != nil {
		return nil, err
	}
	now := time.Now().UTC()
	if op == "evidence.check.get" {
		return evidenceCheckView(saved, now), nil
	}
	if saved.ProblemID == "" {
		return nil, status.Error(codes.FailedPrecondition, "CHECK_NOT_READY: generation is pending or failed")
	}
	if now.Before(saved.AvailableAt) {
		return nil, status.Error(codes.FailedPrecondition, "CHECK_NOT_DUE: delayed check is not available yet")
	}
	if op == "evidence.check.reveal" {
		if saved.RevealedAt == nil && saved.Submission == nil {
			saved.RevealedAt = &now
			if err := evidenceSave(ctx, tx, uid, req.ID, "check", saved, false); err != nil {
				return nil, err
			}
		}
		return evidenceCheckView(saved, now), nil
	}
	submissionID, err := notebookUUID(req.SubmissionID)
	if err != nil {
		return nil, err
	}
	req.SubmissionID = submissionID.String()
	if utf8.RuneCountInString(req.Answer) > 20000 || strings.TrimSpace(req.Answer) == "" {
		return nil, notebookInvalid("answer requires 1..20000 characters")
	}
	if saved.Submission != nil {
		previous := saved.Submission
		if previous.SubmissionID != req.SubmissionID || previous.Answer != req.Answer ||
			previous.Independent != req.Independent || previous.HintsUsed != req.HintsUsed ||
			!evidenceSameBool(previous.SelfCorrect, req.SelfCorrect) {
			return nil, status.Error(codes.AlreadyExists, "CHECK_SUBMISSION_CONFLICT: submitted checks are immutable")
		}
		return evidenceCheckView(saved, now), nil
	}
	correct, objective := evidenceObjective(saved.Problem, saved.ExpectedAnswer, req.Answer)
	submission := &evidenceSubmission{SubmissionID: req.SubmissionID, Answer: req.Answer, Independent: req.Independent,
		HintsUsed: req.HintsUsed, SelfCorrect: req.SelfCorrect, GradedBy: "pending_review", Reasons: []string{},
		SubmittedAt: now}
	if objective {
		submission.IsCorrect, submission.GradedBy = &correct, "objective"
	} else if req.SelfCorrect != nil {
		submission.IsCorrect, submission.GradedBy = req.SelfCorrect, "self_reported"
	}
	verified, err := evidenceSourceActive(ctx, tx, uid, saved)
	if err != nil {
		return nil, err
	}
	if !objective {
		submission.Reasons = append(submission.Reasons, "not_objectively_graded")
	}
	if !req.Independent {
		submission.Reasons = append(submission.Reasons, "not_independent")
	}
	if req.HintsUsed || saved.RevealedAt != nil {
		submission.Reasons = append(submission.Reasons, "hint_or_answer_seen")
	}
	if !verified {
		submission.Reasons = append(submission.Reasons, "source_invalid_or_question_exposed")
	}
	submission.Eligible = len(submission.Reasons) == 0
	saved.Submission = submission
	if err := evidenceSave(ctx, tx, uid, req.ID, "check", saved, false); err != nil {
		return nil, err
	}
	return evidenceCheckView(saved, now), nil
}

func evidenceSameBool(a, b *bool) bool {
	return (a == nil && b == nil) || (a != nil && b != nil && *a == *b)
}

var evidenceNumber = regexp.MustCompile(`^[+-]?(?:[0-9]+(?:\.[0-9]+)?|[0-9]+/[0-9]+)$`)

func evidenceObjective(problem evidenceProblem, expected, answer string) (bool, bool) {
	expected, answer = strings.TrimSpace(expected), strings.TrimSpace(answer)
	if len(problem.Options) > 0 {
		for _, option := range problem.Options {
			if expected == option.Key {
				return answer == expected, true
			}
		}
		return false, false
	}
	if len(expected) <= 100 && len(answer) <= 100 && evidenceNumber.MatchString(expected) {
		a, ok := new(big.Rat).SetString(expected)
		if !ok {
			return false, false
		}
		if !evidenceNumber.MatchString(answer) {
			return false, false
		}
		b, ok := new(big.Rat).SetString(answer)
		if !ok {
			return false, false
		}
		return a.Cmp(b) == 0, true
	}
	return false, false
}

func evidenceSourceActive(ctx context.Context, tx pgx.Tx, uid uuid.UUID, c evidenceCheck) (bool, error) {
	return evidenceSourceValid(ctx, tx, uid, c, true)
}

func evidenceSourceValid(ctx context.Context, tx pgx.Tx, uid uuid.UUID, c evidenceCheck, rejectExposure bool) (bool, error) {
	var active bool
	options := c.Problem.Options
	if options == nil {
		options = []evidenceOption{}
	}
	optionsJSON, _ := json.Marshal(options)
	exposureCutoff := time.Now().UTC()
	if c.Submission != nil {
		exposureCutoff = c.Submission.SubmittedAt
	}
	err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM generated_problems g WHERE g.id::text=$1 AND g.user_id=$2
		AND g.mistake_id::text=$3 AND g.status='ACTIVE' AND g.verify_method IN ('CROSS_MODEL','ARBITRATED')
		AND g.content->>'answer'=$4 AND g.content->>'stem_text'=$5
		AND coalesce(g.content->'options','[]'::jsonb)=$6::jsonb
		AND (NOT $8 OR NOT EXISTS(SELECT 1 FROM practice_items i JOIN practice_sets p ON p.id=i.set_id
			WHERE i.problem_id=g.id AND p.user_id=$2 AND p.status IN ('IN_PROGRESS','FINISHED')
			AND coalesce(p.first_opened_at,p.created_at)<=$7)))`,
		c.ProblemID, uid, c.MistakeID, c.ExpectedAnswer, c.Problem.StemText, optionsJSON, exposureCutoff, rejectExposure).Scan(&active)
	return active, err
}

func evidenceSummary(ctx context.Context, tx pgx.Tx, uid uuid.UUID, mistakeID string) (json.RawMessage, error) {
	rows, err := tx.Query(ctx, `SELECT d.payload FROM priority_learning_documents d
		WHERE d.user_id=$1 AND d.kind='check' AND (d.payload->>'mistake_id'=$2 OR d.payload->>'mistake_id' IN
		(SELECT source_id::text FROM notebook_merges WHERE user_id=$1 AND target_id=$2::uuid)) ORDER BY d.created_at,d.id`, uid, mistakeID)
	if err != nil {
		return nil, err
	}
	checks := []evidenceCheck{}
	for rows.Next() {
		var raw []byte
		if err := rows.Scan(&raw); err != nil {
			rows.Close()
			return nil, err
		}
		var c evidenceCheck
		if err := json.Unmarshal(raw, &c); err != nil {
			rows.Close()
			return nil, err
		}
		checks = append(checks, c)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	transfer, delayed, eligible, selfReported, pending, excluded := 0, 0, 0, 0, 0, 0
	for _, c := range checks {
		sub := c.Submission
		if sub == nil {
			continue
		}
		if sub.GradedBy == "self_reported" {
			selfReported++
		}
		if sub.GradedBy == "pending_review" {
			pending++
		}
		active, err := evidenceSourceActive(ctx, tx, uid, c)
		if err != nil {
			return nil, err
		}
		correct, objective := evidenceObjective(c.Problem, c.ExpectedAnswer, sub.Answer)
		if !sub.Eligible || sub.GradedBy != "objective" || !sub.Independent || sub.HintsUsed ||
			c.RevealedAt != nil || sub.SubmittedAt.Before(c.AvailableAt) || !active || !objective {
			excluded++
			continue
		}
		eligible++
		if correct {
			if c.Kind == "delayed" {
				delayed++
			} else {
				transfer++
			}
		}
	}
	level := "insufficient"
	if transfer > 0 {
		level = "transfer_observed"
	}
	if transfer > 0 && delayed > 0 {
		level = "transfer_and_retention_observed"
	}
	return notebookValue(map[string]any{"mistake_id": mistakeID, "transfer_correct": transfer, "delayed_correct": delayed,
		"eligible_attempts": eligible, "self_reported_attempts": selfReported, "pending_review": pending, "excluded_attempts": excluded,
		"evidence_level": level, "mastery_changed": false, "novelty_scope": "recorded_activity_only",
		"warnings": []string{"These are bounded learning observations, not teacher-certified mastery or proof of never seeing a question elsewhere."}}), nil
}
