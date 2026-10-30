package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/phantommatthew/mathematics/pkg/study"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type studyInt int

func (n *studyInt) UnmarshalJSON(raw []byte) error {
	var text string
	if len(raw) > 0 && raw[0] == '"' {
		if err := json.Unmarshal(raw, &text); err != nil {
			return err
		}
	} else {
		text = string(raw)
	}
	value, err := strconv.Atoi(text)
	if err != nil {
		return fmt.Errorf("expected integer")
	}
	*n = studyInt(value)
	return nil
}

type studyRequest struct {
	ID                 string   `json:"id,omitempty"`
	TaskID             string   `json:"task_id,omitempty"`
	Name               string   `json:"name,omitempty"`
	ExamDate           string   `json:"exam_date,omitempty"`
	TimeZone           string   `json:"time_zone,omitempty"`
	SubjectID          studyInt `json:"subject_id,omitempty"`
	MinutesPerDay      studyInt `json:"minutes_per_day,omitempty"`
	MinutesPerQuestion studyInt `json:"estimated_minutes_per_question,omitempty"`
	NotebookID         string   `json:"notebook_id,omitempty"`
	KpIDs              []int64  `json:"kp_ids,omitempty"`
	Days               studyInt `json:"days,omitempty"`
	Level              studyInt `json:"level,omitempty"`
	Completed          *bool    `json:"completed,omitempty"`
}

type studyPlan struct {
	ID                string                `json:"id"`
	Name              string                `json:"name"`
	ExamDate          string                `json:"exam_date"`
	TimeZone          string                `json:"time_zone"`
	MinutesPerDay     int                   `json:"minutes_per_day"`
	CreatedAt         time.Time             `json:"created_at"`
	UpdatedAt         time.Time             `json:"updated_at"`
	Request           studyRequest          `json:"request"`
	CompletionHistory []studyTaskCompletion `json:"completion_history,omitempty"`
	study.Schedule
}

type studyTaskCompletion struct {
	TaskID    string    `json:"task_id"`
	MistakeID string    `json:"mistake_id"`
	Completed bool      `json:"completed"`
	At        time.Time `json:"at"`
}

func (s *MistakeServer) studyOperation(ctx context.Context, uid uuid.UUID, operation string, raw json.RawMessage) (json.RawMessage, error) {
	if operation == "study.plan.complete" || operation == "study.plan.delete" {
		if err := coordinationOwner(ctx, uid); err != nil {
			return nil, err
		}
	}
	actor, delegated, actorErr := coordinationActor(ctx, uid)
	if actorErr != nil {
		return nil, actorErr
	}
	if delegated && (operation == "study.plan.list" || operation == "study.plan.get") {
		permissionTx, err := s.pool.Begin(ctx)
		if err != nil {
			return nil, notebookDBError(err)
		}
		permissionErr := coordinationPermission(ctx, permissionTx, uid, actor, "manage_plans")
		_ = permissionTx.Rollback(ctx)
		if permissionErr != nil {
			return nil, notebookDBError(permissionErr)
		}
	}
	var req studyRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return nil, status.Error(codes.InvalidArgument, "INVALID_STUDY_REQUEST: invalid JSON fields")
	}
	if req.SubjectID < 0 || req.SubjectID > 32767 || len(req.KpIDs) > 100 {
		return nil, status.Error(codes.InvalidArgument, "INVALID_STUDY_REQUEST: invalid subject or knowledge points")
	}
	for _, kp := range req.KpIDs {
		if kp <= 0 {
			return nil, status.Error(codes.InvalidArgument, "INVALID_STUDY_REQUEST: invalid knowledge point")
		}
	}
	var result any
	var err error
	switch operation {
	case "study.plan.create":
		result, err = s.studyPlanCreate(ctx, uid, req)
	case "study.plan.list":
		result, err = s.studyPlanList(ctx, uid)
	case "study.plan.get", "study.plan.delete", "study.plan.complete":
		result, err = s.studyPlanAction(ctx, uid, operation, req)
	case "study.report":
		result, err = s.studyReport(ctx, uid, req)
	case "study.hints":
		result, err = s.studyHints(ctx, uid, req)
	default:
		return nil, status.Error(codes.InvalidArgument, "unknown study operation")
	}
	if err != nil {
		return nil, err
	}
	data, err := json.Marshal(result)
	if err != nil {
		return nil, status.Error(codes.Internal, "study response encoding failed")
	}
	return data, nil
}

func (s *MistakeServer) studyPlanCreate(ctx context.Context, uid uuid.UUID, req studyRequest) (*studyPlan, error) {
	req.Name = strings.TrimSpace(req.Name)
	if req.Name == "" || utf8.RuneCountInString(req.Name) > 100 {
		return nil, status.Error(codes.InvalidArgument, "plan name must contain 1..100 characters")
	}
	if req.ID == "" {
		req.ID = uuid.NewString()
	}
	id, err := uuid.Parse(req.ID)
	if err != nil || id == uuid.Nil {
		return nil, status.Error(codes.InvalidArgument, "invalid plan id")
	}
	req.ID = id.String()
	if req.TimeZone == "" {
		req.TimeZone = "UTC"
	}
	loc, err := time.LoadLocation(req.TimeZone)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid IANA time_zone")
	}
	if req.MinutesPerQuestion == 0 {
		req.MinutesPerQuestion = 5
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Error(codes.Internal, "begin study plan")
	}
	defer tx.Rollback(ctx)
	actor, delegated, actorErr := coordinationActor(ctx, uid)
	if actorErr != nil {
		return nil, actorErr
	}
	if delegated {
		if err := coordinationPermission(ctx, tx, uid, actor, "manage_plans"); err != nil {
			return nil, notebookDBError(err)
		}
	}
	if _, err := tx.Exec(ctx, "SELECT pg_advisory_xact_lock(hashtextextended($1, 736))", uid.String()); err != nil {
		return nil, status.Error(codes.Internal, "lock study plans")
	}
	var existing, createRequest []byte
	var updated time.Time
	err = tx.QueryRow(ctx, "SELECT payload,COALESCE(create_request,payload->'request'),updated_at FROM notebook_study_plans WHERE id=$1 AND user_id=$2", id, uid).Scan(&existing, &createRequest, &updated)
	if err == nil {
		var saved studyPlan
		if json.Unmarshal(existing, &saved) != nil {
			return nil, status.Error(codes.Internal, "invalid stored study plan")
		}
		var immutable studyRequest
		if json.Unmarshal(createRequest, &immutable) != nil {
			return nil, status.Error(codes.Internal, "invalid plan creation request")
		}
		a, _ := json.Marshal(immutable)
		b, _ := json.Marshal(req)
		if string(a) != string(b) {
			return nil, status.Error(codes.AlreadyExists, "PLAN_ID_CONFLICT: id belongs to another request")
		}
		saved.UpdatedAt = updated
		return &saved, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.Internal, "read study plan")
	}
	var count int
	if err := tx.QueryRow(ctx, "SELECT count(*) FROM notebook_study_plans WHERE user_id=$1", uid).Scan(&count); err != nil {
		return nil, status.Error(codes.Internal, "count study plans")
	}
	if count >= 100 {
		return nil, status.Error(codes.ResourceExhausted, "PLAN_LIMIT: remove old plans before creating more")
	}
	candidates, err := s.studyCandidates(ctx, tx, uid, req)
	if err != nil {
		return nil, err
	}
	now := time.Now()
	schedule, err := study.Build(now.In(loc), req.ExamDate, int(req.MinutesPerDay), int(req.MinutesPerQuestion), candidates)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, err.Error())
	}
	plan := &studyPlan{
		ID: req.ID, Name: req.Name, ExamDate: req.ExamDate, TimeZone: req.TimeZone,
		MinutesPerDay: int(req.MinutesPerDay), CreatedAt: now.UTC(), UpdatedAt: now.UTC(), Request: req, Schedule: schedule,
	}
	payload, _ := json.Marshal(plan)
	tag, err := tx.Exec(ctx, "INSERT INTO notebook_study_plans(id,user_id,payload,create_request) VALUES($1,$2,$3,$4) ON CONFLICT(id) DO NOTHING", id, uid, payload, notebookValue(req))
	if err != nil {
		return nil, status.Error(codes.Internal, "save study plan")
	}
	if tag.RowsAffected() == 0 {
		return nil, status.Error(codes.AlreadyExists, "PLAN_ID_CONFLICT: use a new plan id")
	}
	if err := tx.QueryRow(ctx, `SELECT updated_at FROM notebook_study_plans WHERE id=$1`, id).Scan(&plan.UpdatedAt); err != nil {
		return nil, notebookDBError(err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Error(codes.Internal, "commit study plan")
	}
	return plan, nil
}

func (s *MistakeServer) studyCandidates(ctx context.Context, tx pgx.Tx, uid uuid.UUID, req studyRequest) ([]study.Candidate, error) {
	var scope []uuid.UUID
	if req.NotebookID != "" {
		nb, err := uuid.Parse(req.NotebookID)
		if err != nil || nb == uuid.Nil {
			return nil, status.Error(codes.InvalidArgument, "invalid notebook_id")
		}
		ids, err := notebookScopeMistakeIDs(ctx, tx, uid, nb.String())
		if err != nil {
			return nil, err
		}
		scope = make([]uuid.UUID, 0, len(ids))
		for _, rawID := range ids {
			id, err := uuid.Parse(rawID)
			if err != nil {
				return nil, status.Error(codes.Internal, "invalid stored notebook member")
			}
			scope = append(scope, id)
		}
	}
	rows, err := tx.Query(ctx, `WITH roots AS (
		SELECT m.id FROM mistakes m WHERE m.user_id=$1 AND m.deleted_at IS NULL AND m.archived_at IS NULL
		AND NOT EXISTS(SELECT 1 FROM notebook_merges n WHERE n.source_id=m.id AND n.user_id=$1)
		AND ($2::uuid[] IS NULL OR m.id=ANY($2::uuid[]))
		AND ($3::smallint=0 OR m.subject_id=$3)
		AND (COALESCE(cardinality($4::bigint[]),0)=0 OR EXISTS(
		 SELECT 1 FROM mistake_kps mk WHERE mk.mistake_id=m.id AND mk.deleted_at IS NULL AND mk.confirmed AND mk.kp_id=ANY($4::bigint[])))
		ORDER BY m.id LIMIT 5001
		), members AS (
		SELECT id AS root_id,id FROM roots UNION ALL
		SELECT n.target_id,n.source_id FROM notebook_merges n JOIN roots r ON r.id=n.target_id WHERE n.user_id=$1
		)
		SELECT r.id::text,
		(SELECT count(*) FROM mistake_attempts a JOIN members x ON x.id=a.mistake_id
		 WHERE x.root_id=r.id AND a.user_id=$1 AND a.kind='redo' AND a.is_correct=false),
		(SELECT count(*) FROM mistake_attempts a JOIN members x ON x.id=a.mistake_id
		 WHERE x.root_id=r.id AND a.user_id=$1 AND a.kind='redo' AND a.is_correct=false AND EXISTS(
		  SELECT 1 FROM mistake_attempts c JOIN members y ON y.id=c.mistake_id
		  WHERE y.root_id=r.id AND c.user_id=$1 AND c.kind='correction' AND c.created_at<a.created_at)),
		COALESCE((SELECT sum(p.lapse_count) FROM review_plans p JOIN members x ON x.id=p.mistake_id WHERE x.root_id=r.id AND p.user_id=$1),0),
		(SELECT max(l.reviewed_at) FROM review_logs l JOIN members x ON x.id=l.mistake_id WHERE x.root_id=r.id AND l.user_id=$1)
		FROM roots r ORDER BY r.id`, uid, scope, int16(req.SubjectID), req.KpIDs)
	if err != nil {
		return nil, status.Error(codes.Internal, "read study candidates")
	}
	defer rows.Close()
	candidates := []study.Candidate{}
	seen := 0
	for rows.Next() {
		var c study.Candidate
		if err := rows.Scan(&c.ID, &c.Wrong, &c.Recurrences, &c.Lapses, &c.LastReview); err != nil {
			return nil, status.Error(codes.Internal, "read study candidate")
		}
		seen++
		candidates = append(candidates, c)
	}
	if rows.Err() != nil {
		return nil, status.Error(codes.Internal, "read study candidates")
	}
	if seen > 5000 {
		return nil, status.Error(codes.ResourceExhausted, "too many active mistakes for one plan")
	}
	return candidates, nil
}

func (s *MistakeServer) studyPlanList(ctx context.Context, uid uuid.UUID) (any, error) {
	rows, err := s.pool.Query(ctx, "SELECT payload || jsonb_build_object('updated_at',updated_at) FROM notebook_study_plans WHERE user_id=$1 ORDER BY created_at DESC,id LIMIT 100", uid)
	if err != nil {
		return nil, status.Error(codes.Internal, "list study plans")
	}
	defer rows.Close()
	items := []json.RawMessage{}
	for rows.Next() {
		var raw json.RawMessage
		if err := rows.Scan(&raw); err != nil {
			return nil, status.Error(codes.Internal, "read study plan")
		}
		items = append(items, raw)
	}
	if rows.Err() != nil {
		return nil, status.Error(codes.Internal, "list study plans")
	}
	return map[string]any{"items": items}, nil
}

func (s *MistakeServer) studyPlanAction(ctx context.Context, uid uuid.UUID, operation string, req studyRequest) (any, error) {
	id, err := uuid.Parse(req.ID)
	if err != nil || id == uuid.Nil {
		return nil, status.Error(codes.InvalidArgument, "invalid study plan id")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Error(codes.Internal, "begin study plan")
	}
	defer tx.Rollback(ctx)
	var raw []byte
	var updated time.Time
	err = tx.QueryRow(ctx, "SELECT payload,updated_at FROM notebook_study_plans WHERE id=$1 AND user_id=$2 FOR UPDATE", id, uid).Scan(&raw, &updated)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "study plan not found")
	}
	if err != nil {
		return nil, status.Error(codes.Internal, "read study plan")
	}
	var plan studyPlan
	if json.Unmarshal(raw, &plan) != nil {
		return nil, status.Error(codes.Internal, "invalid stored study plan")
	}
	plan.UpdatedAt = updated
	switch operation {
	case "study.plan.get":
		return &plan, nil
	case "study.plan.delete":
		_, err = tx.Exec(ctx, "DELETE FROM notebook_study_plans WHERE id=$1 AND user_id=$2", id, uid)
	case "study.plan.complete":
		if req.Completed == nil {
			return nil, status.Error(codes.InvalidArgument, "completed must be true or false")
		}
		found := false
		target := "pending"
		if *req.Completed {
			target = "done"
		}
		for i := range plan.Tasks {
			if plan.Tasks[i].ID == req.TaskID {
				found = true
				if plan.Tasks[i].Status == target {
					return &plan, nil
				}
				if len(plan.CompletionHistory) >= 10000 {
					return nil, status.Error(codes.ResourceExhausted, "study completion history quota reached")
				}
				plan.Tasks[i].Status = target
				plan.CompletionHistory = append(plan.CompletionHistory, studyTaskCompletion{TaskID: req.TaskID, MistakeID: plan.Tasks[i].MistakeID, Completed: *req.Completed, At: time.Now().UTC()})
			}
		}
		if !found {
			return nil, status.Error(codes.NotFound, "study task not found")
		}
		plan.UpdatedAt = time.Now().UTC()
		raw, _ = json.Marshal(plan)
		err = tx.QueryRow(ctx, "UPDATE notebook_study_plans SET payload=$3,updated_at=clock_timestamp() WHERE id=$1 AND user_id=$2 RETURNING updated_at", id, uid, raw).Scan(&plan.UpdatedAt)
	}
	if err != nil || tx.Commit(ctx) != nil {
		return nil, status.Error(codes.Internal, "save study plan")
	}
	if operation == "study.plan.delete" {
		return map[string]bool{"deleted": true}, nil
	}
	return &plan, nil
}

func (s *MistakeServer) studyReport(ctx context.Context, uid uuid.UUID, req studyRequest) (any, error) {
	days := int(req.Days)
	if days == 0 {
		days = 30
	}
	if days < 1 || days > 365 {
		return nil, status.Error(codes.InvalidArgument, "days must be 1..365")
	}
	var total, independent, correct, assessed, corrections, repeated, recurrence int
	err := s.pool.QueryRow(ctx, `WITH a AS (
		SELECT a.*,m.id AS canonical_id FROM mistake_attempts a JOIN mistakes m ON m.id=COALESCE(
		 (SELECT n.target_id FROM notebook_merges n WHERE n.source_id=a.mistake_id AND n.user_id=$1),a.mistake_id)
		WHERE a.user_id=$1 AND m.user_id=$1 AND m.deleted_at IS NULL AND m.archived_at IS NULL
		AND ($2::smallint=0 OR m.subject_id=$2) AND a.created_at>=now()-($3::int*interval '1 day') AND a.created_at<=now())
		SELECT count(*),count(*) FILTER(WHERE kind='redo' AND independent AND NOT hints_used),
		count(*) FILTER(WHERE kind='redo' AND independent AND NOT hints_used AND is_correct=true),
		count(*) FILTER(WHERE kind='redo' AND independent AND NOT hints_used AND is_correct IS NOT NULL),
		count(*) FILTER(WHERE kind='correction'),
		(SELECT count(*) FROM (SELECT canonical_id FROM a WHERE kind='redo' AND is_correct=false GROUP BY canonical_id HAVING count(*)>=2) x),
		count(DISTINCT canonical_id) FILTER(WHERE kind='redo' AND is_correct=false AND EXISTS(
		 SELECT 1 FROM mistake_attempts c WHERE c.user_id=$1 AND c.kind='correction' AND c.created_at<a.created_at
		 AND (c.mistake_id=a.canonical_id OR EXISTS(SELECT 1 FROM notebook_merges n
		  WHERE n.source_id=c.mistake_id AND n.target_id=a.canonical_id AND n.user_id=$1))))
		FROM a`, uid, int16(req.SubjectID), days).Scan(&total, &independent, &correct, &assessed, &corrections, &repeated, &recurrence)
	if err != nil {
		return nil, status.Error(codes.Internal, "read study report")
	}
	recommendations := []string{}
	if total == 0 {
		recommendations = append(recommendations, "证据不足：先完成原题重做和订正，再观察变化。")
	} else {
		if repeated > 0 {
			recommendations = append(recommendations, "优先处理反复出错的题，确认具体错误步骤而非只看答案。")
		}
		if recurrence > 0 {
			recommendations = append(recommendations, "有订正后再次出错的记录，建议间隔一天后不看提示独立重做。")
		}
		if assessed < 3 {
			recommendations = append(recommendations, "独立作答证据较少，暂不据此判断长期掌握。")
		}
		if len(recommendations) == 0 {
			recommendations = append(recommendations, "保持间隔重做，并用不同情境检验理解；一次答对不代表永久掌握。")
		}
	}
	return map[string]any{
		"window_days": days, "attempts": total, "independent_attempts": independent,
		"independent_correct": correct, "assessed_independent_attempts": assessed, "corrections": corrections,
		"repeat_wrong_mistakes": repeated, "correction_recurrence": recurrence,
		"mastery_evidence": "self_reported", "recommendations": recommendations,
	}, nil
}

func (s *MistakeServer) studyHints(ctx context.Context, uid uuid.UUID, req studyRequest) (any, error) {
	id, err := uuid.Parse(req.ID)
	if err != nil || id == uuid.Nil || req.Level < 1 || req.Level > 3 {
		return nil, status.Error(codes.InvalidArgument, "valid mistake id and hint level 1..3 required")
	}
	var content, dossier []byte
	var grade *int16
	err = s.pool.QueryRow(ctx, `SELECT m.content,COALESCE(r.dossier,'{}'::jsonb),u.grade
		FROM mistakes m JOIN users u ON u.id=m.user_id LEFT JOIN mistake_learning_records r ON r.mistake_id=m.id AND r.user_id=m.user_id
		WHERE m.id=$1 AND m.user_id=$2 AND m.deleted_at IS NULL AND u.deleted_at IS NULL`, id, uid).Scan(&content, &dossier, &grade)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "mistake not found")
	}
	if err != nil {
		return nil, status.Error(codes.Internal, "read learning hints")
	}
	var c struct {
		Answer   string `json:"answer"`
		Analysis string `json:"analysis"`
	}
	var d struct {
		CorrectAnswer string   `json:"correct_answer"`
		Hints         []string `json:"hints"`
	}
	if json.Unmarshal(content, &c) != nil || json.Unmarshal(dossier, &d) != nil {
		return nil, status.Error(codes.Internal, "invalid recorded content")
	}
	hint, source := "", "study_prompt"
	if req.Level < 3 {
		index := int(req.Level) - 1
		if index < len(d.Hints) && strings.TrimSpace(d.Hints[index]) != "" {
			hint, source = d.Hints[index], "recorded_content"
		} else if req.Level == 1 {
			hint = "先不看答案：用自己的话重述问题，分别列出已知条件、目标和限制。"
			if grade != nil && *grade <= 6 {
				hint = "题目问什么？圈出有用的条件，试着画一画，再说说第一步想怎么做。"
			}
		} else {
			hint = "选择一个相关概念或规则，写出适用条件并尝试第一步；检查单位、符号和是否遗漏条件。"
		}
	} else {
		source = "recorded_content"
		hint = strings.TrimSpace(d.CorrectAnswer)
		if hint == "" {
			hint = strings.TrimSpace(c.Answer)
		}
		if c.Analysis != "" {
			hint += "\n" + c.Analysis
		}
		if strings.TrimSpace(hint) == "" {
			hint = "尚未记录答案或解析，请补充可信来源后再核对；系统不会编造标准答案。"
		}
	}
	return map[string]any{"level": int(req.Level), "hint": hint, "answer_revealed": req.Level == 3, "source": source}, nil
}
