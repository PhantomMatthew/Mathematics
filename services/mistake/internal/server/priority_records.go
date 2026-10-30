package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"math"
	"net/url"
	"path"
	"reflect"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type priorityQuestion struct {
	ID               string   `json:"id"`
	Number           string   `json:"number"`
	StemText         string   `json:"stem_text"`
	Material         string   `json:"material"`
	Images           []string `json:"images"`
	MaxScore         float64  `json:"max_score"`
	EarnedScore      *float64 `json:"earned_score"`
	MistakeID        string   `json:"mistake_id,omitempty"`
	Answer           string   `json:"answer"`
	Analysis         string   `json:"analysis"`
	OriginalLocation string   `json:"original_location"`
	Omitted          bool     `json:"omitted"`
}

type priorityPaperInput struct {
	ID          string             `json:"id"`
	Name        string             `json:"name"`
	SubjectID   int16              `json:"subject_id"`
	Kind        string             `json:"kind"`
	OccurredOn  string             `json:"occurred_on"`
	SourceTitle string             `json:"source_title"`
	Materials   string             `json:"materials"`
	Images      []string           `json:"images"`
	Questions   []priorityQuestion `json:"questions"`
}

type priorityPaper struct {
	priorityPaperInput
	CreateHash string `json:"_create_hash"`
}

type priorityStep struct {
	ID     string   `json:"id"`
	Text   string   `json:"text"`
	Images []string `json:"images"`
}

type priorityWorkInput struct {
	ID              string         `json:"id"`
	MistakeID       string         `json:"mistake_id,omitempty"`
	PaperID         string         `json:"paper_id,omitempty"`
	QuestionID      string         `json:"question_id,omitempty"`
	Answer          string         `json:"answer"`
	Status          string         `json:"status"`
	Confidence      int            `json:"confidence"`
	DurationSeconds int            `json:"duration_seconds"`
	Independent     bool           `json:"independent"`
	HintsUsed       bool           `json:"hints_used"`
	Steps           []priorityStep `json:"steps"`
}

type priorityFeedbackInput struct {
	ID          string   `json:"id,omitempty"`
	FeedbackID  string   `json:"feedback_id"`
	StepID      string   `json:"step_id"`
	Comment     string   `json:"comment"`
	IsCorrect   *bool    `json:"is_correct"`
	EarnedScore *float64 `json:"earned_score"`
	MaxScore    *float64 `json:"max_score"`
	Source      string   `json:"source"`
}

type priorityFeedback struct {
	priorityFeedbackInput
	ActorID   string    `json:"actor_id"`
	Verified  bool      `json:"verified"`
	CreatedAt time.Time `json:"created_at"`
}

type priorityReviewInput struct {
	ID         string `json:"id,omitempty"`
	RequestID  string `json:"request_id"`
	Reason     string `json:"reason"`
	FeedbackID string `json:"feedback_id,omitempty"`
	Action     string `json:"action"`
	Resolution string `json:"resolution,omitempty"`
}

type priorityReview struct {
	priorityReviewInput
	ActorID   string    `json:"actor_id"`
	Source    string    `json:"source"`
	CreatedAt time.Time `json:"created_at"`
}

type priorityWork struct {
	priorityWorkInput
	Feedback       []priorityFeedback `json:"feedback"`
	ReviewRequests []priorityReview   `json:"review_requests"`
}

type priorityDocument struct {
	ID        string          `json:"id"`
	UserID    string          `json:"user_id"`
	Kind      string          `json:"kind"`
	Payload   json.RawMessage `json:"payload"`
	CreatedAt time.Time       `json:"created_at"`
	UpdatedAt time.Time       `json:"updated_at"`
}

func priorityBounded(max int, values ...string) bool {
	for _, v := range values {
		if utf8.RuneCountInString(v) > max {
			return false
		}
	}
	return true
}

func priorityUUID(raw string) (uuid.UUID, error) {
	id, err := notebookUUID(raw)
	if err != nil {
		return id, err
	}
	if id.String() != raw {
		return uuid.Nil, notebookInvalid("canonical lowercase hyphenated UUID required")
	}
	return id, nil
}

func priorityScores(earned *float64, max float64) error {
	if math.IsNaN(max) || math.IsInf(max, 0) || max < 0 || max > 1000000 ||
		(earned != nil && (math.IsNaN(*earned) || math.IsInf(*earned, 0) || *earned < 0 || *earned > max)) {
		return notebookInvalid("scores must be finite and 0 <= earned_score <= max_score <= 1000000")
	}
	return nil
}

// Only owned object keys (or the equivalent relative dev URL) are accepted.
// Storage existence is checked by the gateway when packaging a backup, not by this service.
func priorityImages(uid uuid.UUID, images []string) error {
	if len(images) > 30 {
		return notebookInvalid("at most 30 images per field")
	}
	for _, ref := range images {
		key := strings.TrimPrefix(ref, "/uploads/dev/")
		u, err := url.Parse(key)
		if err != nil || len(key) > 1024 || u.IsAbs() || u.RawQuery != "" || u.Fragment != "" ||
			u.RawPath != "" || strings.ContainsAny(key, "\\\x00\r\n%") || path.Clean(key) != key ||
			!strings.HasPrefix(key, uid.String()+"/") || len(strings.Split(key, "/")) != 3 {
			return notebookInvalid("images require owned object keys or relative /uploads/dev/ references")
		}
		ext := strings.ToLower(path.Ext(key))
		if ext != ".jpg" && ext != ".png" && ext != ".webp" && ext != ".heic" {
			return notebookInvalid("unsupported image extension")
		}
	}
	return nil
}

func (p *priorityPaperInput) validate(uid uuid.UUID) error {
	if _, err := priorityUUID(p.ID); err != nil {
		return err
	}
	if strings.TrimSpace(p.Name) == "" || !priorityBounded(200, p.Name, p.SourceTitle) ||
		!priorityBounded(20000, p.Materials) || p.SubjectID <= 0 ||
		(p.Kind != "homework" && p.Kind != "exam") || len(p.Questions) > 200 {
		return notebookInvalid("invalid paper name, subject, kind, material or question count")
	}
	if date, err := time.Parse("2006-01-02", p.OccurredOn); err != nil || date.Format("2006-01-02") != p.OccurredOn {
		return notebookInvalid("occurred_on must be YYYY-MM-DD")
	}
	if err := priorityImages(uid, p.Images); err != nil {
		return err
	}
	if p.Images == nil {
		p.Images = []string{}
	}
	if p.Questions == nil {
		p.Questions = []priorityQuestion{}
	}
	ids, numbers := map[string]bool{}, map[string]bool{}
	for i := range p.Questions {
		q := &p.Questions[i]
		if _, err := priorityUUID(q.ID); err != nil {
			return err
		}
		if q.MistakeID != "" {
			if _, err := priorityUUID(q.MistakeID); err != nil {
				return err
			}
		}
		number := strings.TrimSpace(q.Number)
		if number == "" || ids[q.ID] || numbers[number] || !priorityBounded(200, q.Number, q.OriginalLocation) ||
			!priorityBounded(20000, q.StemText, q.Material, q.Answer, q.Analysis) {
			return notebookInvalid("questions require distinct IDs/numbers and bounded text")
		}
		ids[q.ID], numbers[number] = true, true
		if err := priorityScores(q.EarnedScore, q.MaxScore); err != nil {
			return err
		}
		if err := priorityImages(uid, q.Images); err != nil {
			return err
		}
		if q.Images == nil {
			q.Images = []string{}
		}
	}
	return nil
}

func (w *priorityWorkInput) validate(uid uuid.UUID) error {
	if _, err := priorityUUID(w.ID); err != nil {
		return err
	}
	if w.MistakeID == "" && w.PaperID == "" || (w.PaperID == "") != (w.QuestionID == "") {
		return notebookInvalid("mistake_id or paper_id plus question_id required")
	}
	for _, id := range []string{w.MistakeID, w.PaperID, w.QuestionID} {
		if id != "" {
			if _, err := priorityUUID(id); err != nil {
				return err
			}
		}
	}
	switch w.Status {
	case "answered", "guessed", "uncertain", "unable", "slow":
	default:
		return notebookInvalid("invalid work status")
	}
	if w.Confidence < 0 || w.Confidence > 100 || w.DurationSeconds < 0 || w.DurationSeconds > 86400 ||
		!priorityBounded(20000, w.Answer) || len(w.Steps) > 200 {
		return notebookInvalid("invalid confidence, duration, answer or step count")
	}
	if w.Steps == nil {
		w.Steps = []priorityStep{}
	}
	ids := map[string]bool{}
	for i := range w.Steps {
		step := &w.Steps[i]
		if _, err := priorityUUID(step.ID); err != nil {
			return err
		}
		if ids[step.ID] || !priorityBounded(20000, step.Text) {
			return notebookInvalid("steps require distinct IDs and bounded text")
		}
		ids[step.ID] = true
		if err := priorityImages(uid, step.Images); err != nil {
			return err
		}
		if step.Images == nil {
			step.Images = []string{}
		}
	}
	return nil
}

func priorityHash(v any) string {
	sum := sha256.Sum256(notebookValue(v))
	return hex.EncodeToString(sum[:])
}

func priorityConflict() error {
	return status.Error(codes.AlreadyExists, "UUID already used with a different payload")
}

func priorityRead(ctx context.Context, tx pgx.Tx, uid uuid.UUID, kind, id string) (priorityDocument, error) {
	var d priorityDocument
	err := tx.QueryRow(ctx, `SELECT id::text,user_id::text,kind,payload,created_at,updated_at
		FROM priority_learning_documents WHERE id=$1 AND user_id=$2 AND kind=$3 FOR UPDATE`, id, uid, kind).
		Scan(&d.ID, &d.UserID, &d.Kind, &d.Payload, &d.CreatedAt, &d.UpdatedAt)
	return d, err
}

func priorityView(d priorityDocument) json.RawMessage {
	var object map[string]any
	_ = json.Unmarshal(d.Payload, &object)
	if object == nil {
		return nil
	}
	delete(object, "_create_hash")
	object["created_at"], object["updated_at"] = d.CreatedAt, d.UpdatedAt
	if d.Kind == "paper" {
		var p priorityPaper
		_ = json.Unmarshal(d.Payload, &p)
		max, earned, unscored, unanswered := 0.0, 0.0, 0, 0
		for _, q := range p.Questions {
			max += q.MaxScore
			if q.EarnedScore == nil {
				unscored++
			} else {
				earned += *q.EarnedScore
			}
			if q.Omitted || strings.TrimSpace(q.Answer) == "" {
				unanswered++
			}
		}
		object["total_max_score"], object["scored_earned_score"] = max, earned
		object["total_earned_score"] = nil
		if unscored == 0 {
			object["total_earned_score"] = earned
		}
		object["score_complete"], object["unscored_count"] = unscored == 0, unscored
		object["question_count"], object["unanswered_count"] = len(p.Questions), unanswered
	}
	if d.Kind == "work" {
		var w priorityWork
		_ = json.Unmarshal(d.Payload, &w)
		open := map[string]bool{}
		for _, r := range w.ReviewRequests {
			open[r.RequestID] = r.Action == "request"
		}
		count := 0
		for _, isOpen := range open {
			if isOpen {
				count++
			}
		}
		object["open_review_requests"] = count
		object["outcome"] = "unverified"
	}
	return notebookValue(object)
}

func priorityPaperReferences(ctx context.Context, tx pgx.Tx, uid uuid.UUID, p priorityPaperInput, includeDeleted bool) error {
	var exists bool
	if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM subjects WHERE id=$1)`, p.SubjectID).Scan(&exists); err != nil {
		return err
	}
	if !exists {
		return notebookInvalid("unknown subject")
	}
	for _, q := range p.Questions {
		if q.MistakeID == "" {
			continue
		}
		if err := notebookOwnMistake(ctx, tx, uid, q.MistakeID, includeDeleted); err != nil {
			return err
		}
		if err := tx.QueryRow(ctx, `SELECT subject_id=$2 FROM mistakes WHERE id=$1 AND user_id=$3`, q.MistakeID, p.SubjectID, uid).Scan(&exists); err != nil {
			return err
		}
		if !exists {
			return notebookInvalid("question mistake must match paper subject")
		}
	}
	return nil
}

func priorityWorkReferences(ctx context.Context, tx pgx.Tx, uid uuid.UUID, w priorityWorkInput, includeDeleted bool) error {
	if w.MistakeID != "" {
		if err := notebookOwnMistake(ctx, tx, uid, w.MistakeID, includeDeleted); err != nil {
			return err
		}
	}
	if w.PaperID != "" {
		d, err := priorityRead(ctx, tx, uid, "paper", w.PaperID)
		if err != nil {
			return err
		}
		var p priorityPaper
		if err := json.Unmarshal(d.Payload, &p); err != nil {
			return err
		}
		for _, q := range p.Questions {
			if q.ID == w.QuestionID {
				if w.MistakeID != "" && q.MistakeID != w.MistakeID {
					return notebookInvalid("work targets must identify the same linked mistake")
				}
				return nil
			}
		}
		return notebookInvalid("question not found in owned paper")
	}
	return nil
}

func (s *MistakeServer) priorityRecords(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	kind := strings.SplitN(op, ".", 2)[0]
	if strings.HasSuffix(op, ".list") {
		var q struct {
			notebookQuery
			PaperID string `json:"paper_id,omitempty"`
		}
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
		if err := q.validate(false); err != nil {
			return nil, err
		}
		for _, id := range []string{q.MistakeID, q.PaperID} {
			if id != "" {
				if _, err := priorityUUID(id); err != nil {
					return nil, err
				}
			}
		}
		raws, err := notebookRows(ctx, tx, `SELECT to_jsonb(d) FROM priority_learning_documents d
			WHERE user_id=$1 AND kind=$2 AND ($3='' OR id>NULLIF($3,'')::uuid)
			AND ($4::smallint=0 OR payload->>'subject_id'=$4::text)
			AND ($5='' OR payload->>'mistake_id'=$5)
			AND ($6='' OR payload->>'paper_id'=$6)
			AND ($7='' OR position(lower($7) in lower(coalesce(payload->>'name','') || ' ' || coalesce(payload->>'answer','')))>0)
			ORDER BY id LIMIT $8`, uid, kind, q.Cursor, q.SubjectID, q.MistakeID, q.PaperID, q.Q, q.Limit+1)
		if err != nil {
			return nil, err
		}
		items := make([]json.RawMessage, 0, len(raws))
		for _, raw := range raws {
			var d priorityDocument
			if err := json.Unmarshal(raw, &d); err != nil {
				return nil, err
			}
			items = append(items, priorityView(d))
			if kind == "work" {
				view, err := priorityCoordinationView(ctx, tx, uid, d)
				if err != nil {
					return nil, err
				}
				items[len(items)-1] = view
			}
		}
		return notebookPage(items, q.Limit), nil
	}
	if op == "paper.create" || op == "paper.update" {
		var input struct {
			priorityPaperInput
			BaseUpdatedAt *time.Time `json:"base_updated_at,omitempty"`
		}
		if err := notebookDecode(payload, &input); err != nil {
			return nil, err
		}
		if err := input.priorityPaperInput.validate(uid); err != nil {
			return nil, err
		}
		p := priorityPaper{priorityPaperInput: input.priorityPaperInput, CreateHash: priorityHash(input.priorityPaperInput)}
		if op == "paper.create" {
			if input.BaseUpdatedAt != nil {
				return nil, notebookInvalid("base_updated_at only applies to updates")
			}
			var existing []byte
			var owner, existingKind string
			err := tx.QueryRow(ctx, `SELECT user_id::text,kind,payload FROM priority_learning_documents WHERE id=$1`, p.ID).Scan(&owner, &existingKind, &existing)
			if err == nil {
				var old priorityPaper
				_ = json.Unmarshal(existing, &old)
				if owner != uid.String() || existingKind != kind || old.CreateHash != p.CreateHash {
					return nil, priorityConflict()
				}
				d, err := priorityRead(ctx, tx, uid, kind, p.ID)
				return priorityView(d), err
			}
			if err != pgx.ErrNoRows {
				return nil, err
			}
		} else {
			old, err := priorityRead(ctx, tx, uid, kind, p.ID)
			if err != nil {
				return nil, err
			}
			if input.BaseUpdatedAt == nil {
				return nil, status.Error(codes.Aborted, "paper changed or base_updated_at missing; reload before saving")
			}
			var oldPaper priorityPaper
			_ = json.Unmarshal(old.Payload, &oldPaper)
			if reflect.DeepEqual(oldPaper.priorityPaperInput, input.priorityPaperInput) {
				return priorityView(old), nil
			}
			if !input.BaseUpdatedAt.Equal(old.UpdatedAt) {
				return nil, status.Error(codes.Aborted, "paper changed; reload before saving")
			}
			p.CreateHash = oldPaper.CreateHash
			if err := priorityPaperLinks(ctx, tx, uid, p); err != nil {
				return nil, err
			}
		}
		if err := priorityPaperReferences(ctx, tx, uid, p.priorityPaperInput, false); err != nil {
			return nil, err
		}
		var err error
		if op == "paper.create" {
			_, err = tx.Exec(ctx, `INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'paper',$3)`, p.ID, uid, notebookValue(p))
		} else {
			_, err = tx.Exec(ctx, `UPDATE priority_learning_documents SET payload=$3 WHERE id=$1 AND user_id=$2`, p.ID, uid, notebookValue(p))
		}
		if err != nil {
			return nil, err
		}
		d, err := priorityRead(ctx, tx, uid, kind, p.ID)
		return priorityView(d), err
	}
	if op == "work.create" {
		var input priorityWorkInput
		if err := notebookDecode(payload, &input); err != nil {
			return nil, err
		}
		if err := input.validate(uid); err != nil {
			return nil, err
		}
		var existing priorityDocument
		err := tx.QueryRow(ctx, `SELECT id::text,user_id::text,kind,payload,created_at,updated_at FROM priority_learning_documents WHERE id=$1`, input.ID).
			Scan(&existing.ID, &existing.UserID, &existing.Kind, &existing.Payload, &existing.CreatedAt, &existing.UpdatedAt)
		if err == nil {
			var old priorityWork
			_ = json.Unmarshal(existing.Payload, &old)
			if existing.UserID != uid.String() || existing.Kind != kind || !reflect.DeepEqual(old.priorityWorkInput, input) {
				return nil, priorityConflict()
			}
			return priorityView(existing), nil
		}
		if err != pgx.ErrNoRows {
			return nil, err
		}
		if err := priorityWorkReferences(ctx, tx, uid, input, false); err != nil {
			return nil, err
		}
		w := priorityWork{priorityWorkInput: input, Feedback: []priorityFeedback{}, ReviewRequests: []priorityReview{}}
		if _, err := tx.Exec(ctx, `INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'work',$3)`, w.ID, uid, notebookValue(w)); err != nil {
			return nil, err
		}
		d, err := priorityRead(ctx, tx, uid, kind, input.ID)
		return priorityView(d), err
	}
	if op == "work.feedback" || op == "work.review" {
		return priorityWorkHistory(ctx, tx, uid, op, payload)
	}
	var q notebookQuery
	if err := notebookDecode(payload, &q); err != nil {
		return nil, err
	}
	if err := q.validate(true); err != nil {
		return nil, err
	}
	d, err := priorityRead(ctx, tx, uid, kind, q.ID)
	if err != nil {
		return nil, err
	}
	if op == "paper.delete" {
		var linked bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM priority_learning_documents
			WHERE user_id=$1 AND kind='work' AND payload->>'paper_id'=$2)`, uid, q.ID).Scan(&linked); err != nil {
			return nil, err
		}
		if linked {
			return nil, status.Error(codes.FailedPrecondition, "paper has linked works; retained to preserve their targets")
		}
		_, err := tx.Exec(ctx, `DELETE FROM priority_learning_documents WHERE id=$1 AND user_id=$2`, q.ID, uid)
		return notebookValue(map[string]bool{"deleted": true}), err
	}
	if kind == "work" {
		return priorityCoordinationView(ctx, tx, uid, d)
	}
	return priorityView(d), nil
}

func priorityPaperLinks(ctx context.Context, tx pgx.Tx, uid uuid.UUID, p priorityPaper) error {
	rows, err := tx.Query(ctx, `SELECT payload FROM priority_learning_documents
		WHERE user_id=$1 AND kind='work' AND payload->>'paper_id'=$2`, uid, p.ID)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var raw []byte
		if err := rows.Scan(&raw); err != nil {
			return err
		}
		var w priorityWork
		if err := json.Unmarshal(raw, &w); err != nil {
			return err
		}
		found := false
		for _, q := range p.Questions {
			if q.ID == w.QuestionID && (w.MistakeID == "" || w.MistakeID == q.MistakeID) {
				found = true
			}
		}
		if !found {
			return status.Error(codes.FailedPrecondition, "update would break a linked work target")
		}
	}
	return rows.Err()
}
