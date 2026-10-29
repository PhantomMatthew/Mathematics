package server

import (
	"context"
	"encoding/json"
	"reflect"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type notebookCause struct {
	Code      string `json:"code"`
	Step      string `json:"step"`
	Note      string `json:"note"`
	Confirmed bool   `json:"confirmed"`
}

type notebookDossier struct {
	Term           string          `json:"term"`
	Chapter        string          `json:"chapter"`
	SourceTitle    string          `json:"source_title"`
	QuestionNumber string          `json:"question_number"`
	OriginalAnswer *string         `json:"original_answer,omitempty"`
	CorrectAnswer  string          `json:"correct_answer"`
	CorrectionNote string          `json:"correction_note"`
	PersonalNote   string          `json:"personal_note"`
	Causes         []notebookCause `json:"causes"`
}

func (d notebookDossier) validate() error {
	for _, v := range []string{d.Term, d.Chapter, d.SourceTitle, d.QuestionNumber} {
		if utf8.RuneCountInString(v) > 200 {
			return notebookInvalid("dossier label exceeds 200 characters")
		}
	}
	for _, v := range []string{d.CorrectAnswer, d.CorrectionNote, d.PersonalNote} {
		if utf8.RuneCountInString(v) > 20000 {
			return notebookInvalid("dossier text exceeds 20000 characters")
		}
	}
	if len(d.Causes) > 30 {
		return notebookInvalid("at most 30 causes")
	}
	for _, c := range d.Causes {
		switch c.Code {
		case "concept", "reading", "method", "calculation", "expression", "memory", "other":
		default:
			return notebookInvalid("invalid cause code")
		}
		if !c.Confirmed || utf8.RuneCountInString(c.Step) > 1000 || utf8.RuneCountInString(c.Note) > 2000 {
			return notebookInvalid("causes require explicit confirmation and bounded text")
		}
	}
	return nil
}

type notebookAttemptInput struct {
	notebookQuery
	AttemptID       string `json:"attempt_id"`
	Kind            string `json:"kind"`
	Answer          string `json:"answer"`
	Note            string `json:"note"`
	IsCorrect       *bool  `json:"is_correct"`
	Independent     bool   `json:"independent"`
	HintsUsed       bool   `json:"hints_used"`
	DurationSeconds int    `json:"duration_seconds"`
}

func (a notebookAttemptInput) validate() error {
	if _, err := notebookUUID(a.AttemptID); err != nil {
		return err
	}
	if a.Kind != "redo" && a.Kind != "correction" {
		return notebookInvalid("kind must be redo or correction")
	}
	if utf8.RuneCountInString(a.Answer) > 20000 || utf8.RuneCountInString(a.Note) > 20000 || a.DurationSeconds < 0 || a.DurationSeconds > 86400 {
		return notebookInvalid("invalid attempt text or duration")
	}
	return nil
}

func (s *MistakeServer) notebookLearning(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	var q notebookQuery
	var dossier *notebookDossier
	var baseUpdatedAt *time.Time
	var attempt notebookAttemptInput
	switch op {
	case "learning.put":
		var input struct {
			notebookQuery
			Dossier       *notebookDossier `json:"dossier"`
			BaseUpdatedAt *time.Time       `json:"base_updated_at,omitempty"`
		}
		if err := notebookDecode(payload, &input); err != nil {
			return nil, err
		}
		q, dossier = input.notebookQuery, input.Dossier
		baseUpdatedAt = input.BaseUpdatedAt
		if dossier == nil {
			return nil, notebookInvalid("dossier required")
		}
		if err := dossier.validate(); err != nil {
			return nil, err
		}
	case "attempt.create":
		if err := notebookDecode(payload, &attempt); err != nil {
			return nil, err
		}
		if err := attempt.validate(); err != nil {
			return nil, err
		}
		q = attempt.notebookQuery
	default:
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
	}
	if err := q.validate(true); err != nil {
		return nil, err
	}
	if err := notebookOwnMistake(ctx, tx, uid, q.ID, false); err != nil {
		return nil, err
	}
	if op == "attempt.list" {
		items, err := notebookRows(ctx, tx, `SELECT to_jsonb(a) FROM mistake_attempts a
			WHERE a.user_id=$1 AND (a.mistake_id=$2 OR a.mistake_id IN
			(SELECT source_id FROM notebook_merges WHERE user_id=$1 AND target_id=$2))
			AND ($3='' OR a.id>NULLIF($3,'')::uuid) ORDER BY a.id LIMIT $4`, uid, q.ID, q.Cursor, q.Limit+1)
		return notebookPage(items, q.Limit), err
	}
	if op == "attempt.create" {
		// ON CONFLICT never updates history. The equality check includes tenant and source.
		_, err := tx.Exec(ctx, `INSERT INTO mistake_attempts
			(id,user_id,mistake_id,kind,answer,note,is_correct,independent,hints_used,duration_seconds)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) ON CONFLICT (id) DO NOTHING`,
			attempt.AttemptID, uid, q.ID, attempt.Kind, attempt.Answer, attempt.Note,
			attempt.IsCorrect, attempt.Independent, attempt.HintsUsed, attempt.DurationSeconds)
		if err != nil {
			return nil, err
		}
		raw, err := notebookJSON(ctx, tx, `SELECT to_jsonb(a) FROM mistake_attempts a WHERE id=$1 AND user_id=$2
			AND mistake_id=$3 AND kind=$4 AND answer=$5 AND note=$6 AND is_correct IS NOT DISTINCT FROM $7::boolean
			AND independent=$8 AND hints_used=$9 AND duration_seconds=$10`, attempt.AttemptID, uid, q.ID,
			attempt.Kind, attempt.Answer, attempt.Note, attempt.IsCorrect, attempt.Independent, attempt.HintsUsed, attempt.DurationSeconds)
		if err == pgx.ErrNoRows {
			return nil, status.Error(codes.AlreadyExists, "attempt UUID already used with a different payload")
		}
		return raw, err
	}
	if op == "learning.put" {
		var original string
		var savedDossier []byte
		var updatedAt time.Time
		if err := tx.QueryRow(ctx, `SELECT coalesce(dossier->>'original_answer',''),dossier,updated_at FROM mistake_learning_records
			WHERE mistake_id=$1 AND user_id=$2 FOR UPDATE`, q.ID, uid).Scan(&original, &savedDossier, &updatedAt); err != nil {
			return nil, err
		}
		if dossier.OriginalAnswer != nil && *dossier.OriginalAnswer != original {
			return nil, notebookInvalid("original_answer is immutable")
		}
		dossier.OriginalAnswer = &original
		if dossier.Causes == nil {
			dossier.Causes = []notebookCause{}
		}
		var saved notebookDossier
		if err := json.Unmarshal(savedDossier, &saved); err != nil {
			return nil, err
		}
		saved.OriginalAnswer = &original
		if saved.Causes == nil {
			saved.Causes = []notebookCause{}
		}
		if !reflect.DeepEqual(saved, *dossier) {
			if baseUpdatedAt != nil && !baseUpdatedAt.Equal(updatedAt) {
				return nil, status.Error(codes.Aborted, "learning record changed; reload before saving")
			}
			if _, err := tx.Exec(ctx, `UPDATE mistake_learning_records SET dossier=$3 WHERE mistake_id=$1 AND user_id=$2`,
				q.ID, uid, notebookValue(dossier)); err != nil {
				return nil, err
			}
		}
	}
	return notebookJSON(ctx, tx, `SELECT to_jsonb(r) || jsonb_build_object(
		'historical_original_unavailable',r.provenance='migration_snapshot',
		'merged_records',coalesce((SELECT jsonb_agg(to_jsonb(sr) ORDER BY sr.mistake_id)
		FROM notebook_merges nm JOIN mistake_learning_records sr ON sr.mistake_id=nm.source_id
		WHERE nm.target_id=r.mistake_id AND nm.user_id=$2 AND sr.user_id=$2),'[]'::jsonb))
		FROM mistake_learning_records r WHERE r.mistake_id=$1 AND r.user_id=$2`, q.ID, uid)
}
