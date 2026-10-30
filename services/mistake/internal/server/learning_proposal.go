package server

import (
	"context"
	"encoding/json"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/phantommatthew/mathematics/pkg/study"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type proposalSettings struct {
	Name               string   `json:"name"`
	ExamDate           string   `json:"exam_date"`
	TimeZone           string   `json:"time_zone"`
	MinutesPerDay      studyInt `json:"minutes_per_day"`
	MinutesPerQuestion studyInt `json:"estimated_minutes_per_question,omitempty"`
	SubjectID          studyInt `json:"subject_id,omitempty"`
	NotebookID         string   `json:"notebook_id,omitempty"`
	KpIDs              []int64  `json:"kp_ids,omitempty"`
}

func (p proposalSettings) request(id string) studyRequest {
	return studyRequest{ID: id, Name: p.Name, ExamDate: p.ExamDate, TimeZone: p.TimeZone,
		MinutesPerDay: p.MinutesPerDay, MinutesPerQuestion: p.MinutesPerQuestion,
		SubjectID: p.SubjectID, NotebookID: p.NotebookID, KpIDs: p.KpIDs}
}

type learningProposalInput struct {
	ID            string           `json:"id"`
	PlanID        string           `json:"plan_id,omitempty"`
	BaseUpdatedAt *time.Time       `json:"base_updated_at,omitempty"`
	Settings      proposalSettings `json:"settings"`
	Note          string           `json:"note,omitempty"`
}
type learningProposalRecord struct {
	learningProposalInput
	CreateHash   string          `json:"create_hash"`
	State        string          `json:"state"`
	Response     json.RawMessage `json:"response,omitempty"`
	ResponseHash string          `json:"response_hash,omitempty"`
}

func normalizeProposal(p *proposalSettings) (*time.Location, error) {
	p.Name = strings.TrimSpace(p.Name)
	if p.TimeZone == "" {
		p.TimeZone = "UTC"
	}
	if p.MinutesPerQuestion == 0 {
		p.MinutesPerQuestion = 5
	}
	loc, err := time.LoadLocation(p.TimeZone)
	if err != nil || p.Name == "" || utf8.RuneCountInString(p.Name) > 100 || p.SubjectID < 0 || p.SubjectID > 32767 || len(p.KpIDs) > 100 {
		return nil, notebookInvalid("invalid plan settings")
	}
	for _, kp := range p.KpIDs {
		if kp <= 0 {
			return nil, notebookInvalid("invalid knowledge point")
		}
	}
	if p.NotebookID != "" {
		if _, err := notebookUUID(p.NotebookID); err != nil {
			return nil, err
		}
	}
	if _, err := study.Build(time.Now().In(loc), p.ExamDate, int(p.MinutesPerDay), int(p.MinutesPerQuestion), nil); err != nil {
		return nil, notebookInvalid(err.Error())
	}
	return loc, nil
}

func (s *MistakeServer) learningProposal(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	if op == "learning.plan-proposal.list" {
		var q struct{}
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
		items, err := notebookRows(ctx, tx, `SELECT payload || jsonb_build_object('id',id,'actor_id',actor_id,'created_at',created_at,'updated_at',updated_at)
			FROM learning_coordination WHERE user_id=$1 AND kind='proposal' ORDER BY created_at DESC,id LIMIT 2000`, uid)
		return notebookValue(map[string]any{"items": items}), err
	}
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1,736))`, uid.String()); err != nil {
		return nil, err
	}
	if op == "learning.plan-proposal.create" {
		var req learningProposalInput
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if _, err := priorityUUID(req.ID); err != nil {
			return nil, err
		}
		if !priorityBounded(2000, req.Note) {
			return nil, notebookInvalid("note too long")
		}
		if req.PlanID != "" {
			if _, err := priorityUUID(req.PlanID); err != nil {
				return nil, err
			}
			if req.BaseUpdatedAt == nil {
				return nil, notebookInvalid("adjustment requires base_updated_at")
			}
		}
		if req.PlanID == "" && req.BaseUpdatedAt != nil {
			return nil, notebookInvalid("new plan has no base_updated_at")
		}
		// Normalize defaults before fingerprinting, but replay does not revalidate expired dates.
		req.Settings.Name = strings.TrimSpace(req.Settings.Name)
		if req.Settings.TimeZone == "" {
			req.Settings.TimeZone = "UTC"
		}
		if req.Settings.MinutesPerQuestion == 0 {
			req.Settings.MinutesPerQuestion = 5
		}
		actor, _, err := coordinationActor(ctx, uid)
		if err != nil {
			return nil, err
		}
		var active bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM users WHERE id=$1 AND deleted_at IS NULL)`, actor).Scan(&active); err != nil {
			return nil, err
		}
		if !active {
			return nil, status.Error(codes.PermissionDenied, "active proposer required")
		}
		hash := priorityHash(struct {
			Input learningProposalInput
			Actor string
		}{req, actor.String()})
		var existing learningProposalRecord
		var raw []byte
		err = tx.QueryRow(ctx, `SELECT payload FROM learning_coordination WHERE id=$1 AND user_id=$2 AND kind='proposal'`, req.ID, uid).Scan(&raw)
		if err == nil {
			_ = json.Unmarshal(raw, &existing)
			if existing.CreateHash != hash {
				return nil, priorityConflict()
			}
			return coordinationView(ctx, tx, uid, "proposal", req.ID)
		}
		if err != pgx.ErrNoRows {
			return nil, err
		}
		if _, err := normalizeProposal(&req.Settings); err != nil {
			return nil, err
		}
		if req.PlanID != "" {
			var version time.Time
			if err := tx.QueryRow(ctx, `SELECT updated_at FROM notebook_study_plans WHERE id=$1 AND user_id=$2 FOR UPDATE`, req.PlanID, uid).Scan(&version); err != nil {
				return nil, err
			}
			if !version.Equal(*req.BaseUpdatedAt) {
				return nil, status.Error(codes.Aborted, "plan revision changed")
			}
		}
		if _, err := s.studyCandidates(ctx, tx, uid, req.Settings.request(req.ID)); err != nil {
			return nil, err
		}
		if err := coordinationQuota(ctx, tx, uid, "proposal"); err != nil {
			return nil, err
		}
		record := learningProposalRecord{learningProposalInput: req, CreateHash: hash, State: "pending"}
		_, err = tx.Exec(ctx, `INSERT INTO learning_coordination(id,user_id,kind,actor_id,payload) VALUES($1,$2,'proposal',$3,$4)`, req.ID, uid, actor, notebookValue(record))
		if err != nil {
			return nil, err
		}
		return coordinationView(ctx, tx, uid, "proposal", req.ID)
	}
	if err := coordinationOwner(ctx, uid); err != nil {
		return nil, err
	}
	var req struct {
		ID            string    `json:"id"`
		Decision      string    `json:"decision"`
		BaseUpdatedAt time.Time `json:"base_updated_at"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	if _, err := priorityUUID(req.ID); err != nil {
		return nil, err
	}
	if (req.Decision != "accept" && req.Decision != "reject") || req.BaseUpdatedAt.IsZero() {
		return nil, notebookInvalid("decision and proposal base_updated_at required")
	}
	var raw []byte
	var version time.Time
	if err := tx.QueryRow(ctx, `SELECT payload,updated_at FROM learning_coordination WHERE id=$1 AND user_id=$2 AND kind='proposal' FOR UPDATE`, req.ID, uid).Scan(&raw, &version); err != nil {
		return nil, err
	}
	var p learningProposalRecord
	if err := json.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	hash := priorityHash(req)
	if p.State != "pending" {
		if p.ResponseHash != hash {
			return nil, status.Error(codes.Aborted, "proposal already answered")
		}
		return p.Response, nil
	}
	if !version.Equal(req.BaseUpdatedAt) {
		return nil, status.Error(codes.Aborted, "proposal revision changed")
	}
	var plan *studyPlan
	if req.Decision == "accept" {
		loc, err := normalizeProposal(&p.Settings)
		if err != nil {
			return nil, err
		}
		id := p.PlanID
		if id == "" {
			id = p.ID
		}
		r := p.Settings.request(id)
		var old studyPlan
		if p.PlanID != "" {
			var v time.Time
			if err := tx.QueryRow(ctx, `SELECT payload,updated_at FROM notebook_study_plans WHERE id=$1 AND user_id=$2 FOR UPDATE`, id, uid).Scan(&raw, &v); err != nil {
				return nil, err
			}
			if p.BaseUpdatedAt == nil || !v.Equal(*p.BaseUpdatedAt) {
				return nil, status.Error(codes.Aborted, "plan revision changed; propose again")
			}
			if err := json.Unmarshal(raw, &old); err != nil {
				return nil, err
			}
		} else {
			var count int
			if err := tx.QueryRow(ctx, `SELECT count(*) FROM notebook_study_plans WHERE user_id=$1`, uid).Scan(&count); err != nil {
				return nil, err
			}
			if count >= 100 {
				return nil, status.Error(codes.ResourceExhausted, "study plan quota reached")
			}
		}
		candidates, err := s.studyCandidates(ctx, tx, uid, r)
		if err != nil {
			return nil, err
		}
		// Retain completed history, even if the new filter excludes its mistake.
		done := map[string]bool{}
		completed := []study.Task{}
		for _, t := range old.Tasks {
			if t.Status == "done" {
				done[t.MistakeID] = true
				completed = append(completed, t)
			}
		}
		filtered := candidates[:0]
		for _, c := range candidates {
			if !done[c.ID] {
				filtered = append(filtered, c)
			}
		}
		schedule, err := study.Build(time.Now().In(loc), r.ExamDate, int(r.MinutesPerDay), int(r.MinutesPerQuestion), filtered)
		if err != nil {
			return nil, notebookInvalid(err.Error())
		}
		schedule.Tasks = append(completed, schedule.Tasks...)
		created := old.CreatedAt
		if created.IsZero() {
			created = time.Now().UTC()
		}
		plan = &studyPlan{ID: id, Name: r.Name, ExamDate: r.ExamDate, TimeZone: r.TimeZone, MinutesPerDay: int(r.MinutesPerDay), CreatedAt: created, Request: r, Schedule: schedule}
		plan.CompletionHistory = old.CompletionHistory
		if p.PlanID == "" {
			_, err = tx.Exec(ctx, `INSERT INTO notebook_study_plans(id,user_id,payload,create_request) VALUES($1,$2,$3,$4)`, id, uid, notebookValue(plan), notebookValue(r))
		} else {
			_, err = tx.Exec(ctx, `UPDATE notebook_study_plans SET payload=$3,updated_at=clock_timestamp() WHERE id=$1 AND user_id=$2`, id, uid, notebookValue(plan))
		}
		if err != nil {
			return nil, err
		}
		if err := tx.QueryRow(ctx, `SELECT updated_at FROM notebook_study_plans WHERE id=$1 AND user_id=$2`, id, uid).Scan(&plan.UpdatedAt); err != nil {
			return nil, err
		}
	}
	p.State = req.Decision
	p.ResponseHash = hash
	p.Response = notebookValue(map[string]any{"id": req.ID, "decision": req.Decision, "plan": plan, "responded_by": uid, "responded_at": time.Now().UTC()})
	if _, err := tx.Exec(ctx, `UPDATE learning_coordination SET payload=$3 WHERE id=$1 AND user_id=$2`, req.ID, uid, notebookValue(p)); err != nil {
		return nil, err
	}
	return p.Response, nil
}
