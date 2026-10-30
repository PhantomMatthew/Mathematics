package server

import (
	"context"
	"encoding/json"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// An explicit selected-work grant does not enable account-wide mistake sharing.
const teacherMembershipSQL = `SELECT om.role FROM classes c
	JOIN orgs o ON o.id=c.org_id AND o.deleted_at IS NULL AND o.archived_at IS NULL
	JOIN class_members learner ON learner.class_id=c.id AND learner.org_id=c.org_id AND learner.user_id=$1
		AND learner.role='STUDENT' AND learner.suspended_at IS NULL AND learner.stats_consent_at IS NOT NULL
	JOIN org_members lm ON lm.org_id=c.org_id AND lm.user_id=learner.user_id AND lm.suspended_at IS NULL
	JOIN org_members om ON om.org_id=c.org_id AND om.user_id=$2 AND om.suspended_at IS NULL AND om.role IN ('TEACHER','ORG_ADMIN')
	JOIN users lu ON lu.id=learner.user_id AND lu.deleted_at IS NULL
	JOIN users tu ON tu.id=om.user_id AND tu.deleted_at IS NULL
	WHERE c.id=$3 AND c.archived_at IS NULL AND
	(om.role='ORG_ADMIN' OR EXISTS(SELECT 1 FROM class_members tm WHERE tm.class_id=c.id
	 AND tm.org_id=c.org_id AND tm.user_id=$2 AND tm.role='TEACHER' AND tm.suspended_at IS NULL))`

func teacherMembership(ctx context.Context, tx pgx.Tx, owner, teacher, class uuid.UUID) (string, error) {
	var role string
	err := tx.QueryRow(ctx, teacherMembershipSQL, owner, teacher, class).Scan(&role)
	if err == pgx.ErrNoRows {
		return "", status.Error(codes.PermissionDenied, "active consented class membership required")
	}
	return role, err
}

type teacherShare struct {
	ID        string `json:"id"`
	WorkID    string `json:"work_id"`
	TeacherID string `json:"teacher_id"`
	ClassID   string `json:"class_id"`
}

func teacherGrant(ctx context.Context, tx pgx.Tx, caller uuid.UUID, id string) (uuid.UUID, teacherShare, string, error) {
	var owner uuid.UUID
	var payload []byte
	var grant teacherShare
	if err := tx.QueryRow(ctx, `SELECT user_id FROM learning_coordination WHERE id=$1 AND kind='share' AND teacher_id=$2`, id, caller).Scan(&owner); err != nil {
		return owner, grant, "", err
	}
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1,34))`, owner.String()); err != nil {
		return owner, grant, "", err
	}
	if err := tx.QueryRow(ctx, `SELECT user_id,payload FROM learning_coordination WHERE id=$1 AND kind='share'
		AND teacher_id=$2 AND NOT COALESCE((payload->>'revoked')::boolean,false) FOR UPDATE`, id, caller).Scan(&owner, &payload); err != nil {
		return owner, grant, "", err
	}
	if err := json.Unmarshal(payload, &grant); err != nil {
		return owner, grant, "", err
	}
	class, err := notebookUUID(grant.ClassID)
	if err != nil {
		return owner, grant, "", err
	}
	role, err := teacherMembership(ctx, tx, owner, caller, class)
	return owner, grant, role, err
}

func learningTeacher(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	if err := coordinationOwner(ctx, uid); err != nil {
		return nil, err
	}
	if op == "learning.teacher-review.dispute" {
		return learningTeacherDispute(ctx, tx, uid, payload)
	}
	if op == "learning.teacher-share.create" {
		var req teacherShare
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}

		for _, id := range []string{req.ID, req.WorkID, req.TeacherID, req.ClassID} {
			if _, err := priorityUUID(id); err != nil {
				return nil, err
			}
		}
		if req.TeacherID == uid.String() {
			return nil, notebookInvalid("teacher must be another person")
		}
		teacher, _ := uuid.Parse(req.TeacherID)
		class, _ := uuid.Parse(req.ClassID)
		if _, err := teacherMembership(ctx, tx, uid, teacher, class); err != nil {
			return nil, err
		}
		if _, err := priorityRead(ctx, tx, uid, "work", req.WorkID); err != nil {
			return nil, err
		}
		var old []byte
		err := tx.QueryRow(ctx, `SELECT payload FROM learning_coordination WHERE id=$1 AND user_id=$2 AND kind='share'`, req.ID, uid).Scan(&old)
		if err == nil {
			var original teacherShare
			_ = json.Unmarshal(old, &original)
			if original != req {
				return nil, priorityConflict()
			}
			return coordinationView(ctx, tx, uid, "share", req.ID)
		}
		if err != pgx.ErrNoRows {
			return nil, err
		}
		if err := coordinationQuota(ctx, tx, uid, "share"); err != nil {
			return nil, err
		}
		if _, err := tx.Exec(ctx, `INSERT INTO learning_coordination(id,user_id,kind,actor_id,work_id,class_id,teacher_id,payload)
			VALUES($1,$2,'share',$2,$3,$4,$5,$6)`, req.ID, uid, req.WorkID, class, teacher, notebookValue(req)); err != nil {
			return nil, err
		}
		return coordinationView(ctx, tx, uid, "share", req.ID)
	}
	if strings.HasSuffix(op, ".list") {
		var q struct{}
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
		if op == "learning.teacher-share.list" {
			items, err := notebookRows(ctx, tx, `SELECT payload || jsonb_build_object('id',id,'created_at',created_at,'updated_at',updated_at)
				FROM learning_coordination WHERE user_id=$1 AND kind='share' ORDER BY created_at DESC,id LIMIT 2000`, uid)
			return notebookValue(map[string]any{"items": items}), err
		}
		rows, err := tx.Query(ctx, `SELECT id::text FROM learning_coordination WHERE teacher_id=$1 AND kind='share'
			AND NOT COALESCE((payload->>'revoked')::boolean,false) ORDER BY created_at DESC,id LIMIT 2000`, uid)
		if err != nil {
			return nil, err
		}
		ids := []string{}
		for rows.Next() {
			var id string
			if err := rows.Scan(&id); err != nil {
				rows.Close()
				return nil, err
			}
			ids = append(ids, id)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return nil, err
		}
		items := []json.RawMessage{}
		for _, id := range ids {
			owner, g, role, err := teacherGrant(ctx, tx, uid, id)
			if status.Code(err) == codes.PermissionDenied || err == pgx.ErrNoRows {
				continue
			}
			if err != nil {
				return nil, err
			}
			items = append(items, notebookValue(map[string]any{"id": id, "work_id": g.WorkID, "learner_id": owner, "class_id": g.ClassID, "teacher_role": role}))
		}
		return notebookValue(map[string]any{"items": items}), nil
	}
	if op == "learning.teacher-share.revoke" {
		var q struct {
			ID string `json:"id"`
		}
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
		if _, err := priorityUUID(q.ID); err != nil {
			return nil, err
		}
		tag, err := tx.Exec(ctx, `UPDATE learning_coordination SET payload=payload || '{"revoked":true}'::jsonb
			WHERE id=$1 AND user_id=$2 AND kind='share' AND NOT COALESCE((payload->>'revoked')::boolean,false)`, q.ID, uid)
		if err != nil {
			return nil, err
		}
		if tag.RowsAffected() == 0 {
			return coordinationView(ctx, tx, uid, "share", q.ID)
		}
		return coordinationView(ctx, tx, uid, "share", q.ID)
	}
	if op == "learning.teacher-review.get" {
		var q struct {
			ID string `json:"id"`
		}
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
		if _, err := priorityUUID(q.ID); err != nil {
			return nil, err
		}
		owner, g, role, err := teacherGrant(ctx, tx, uid, q.ID)
		if err != nil {
			return nil, err
		}
		d, err := priorityRead(ctx, tx, owner, "work", g.WorkID)
		if err != nil {
			return nil, err
		}
		// Only the explicitly selected work, never its paper or linked mistake.
		feedback, err := notebookRows(ctx, tx, `SELECT payload FROM learning_coordination WHERE user_id=$1
			AND kind='teacher_feedback' AND payload->>'share_id'=$2 ORDER BY created_at,id`, owner, q.ID)
		if err != nil {
			return nil, err
		}
		requests, err := notebookRows(ctx, tx, `SELECT payload || jsonb_build_object('actor_id',actor_id,'created_at',created_at)
			FROM learning_coordination WHERE user_id=$1 AND kind='teacher_dispute' AND payload->>'share_id'=$2 ORDER BY created_at,id`, owner, q.ID)
		return notebookValue(map[string]any{"id": q.ID, "work": priorityView(d), "teacher_role": role, "feedback": feedback, "review_requests": requests}), err
	}
	var req struct {
		ID          string   `json:"id"`
		FeedbackID  string   `json:"feedback_id"`
		StepID      string   `json:"step_id,omitempty"`
		Comment     string   `json:"comment"`
		EarnedScore *float64 `json:"earned_score,omitempty"`
		MaxScore    *float64 `json:"max_score,omitempty"`
		IsCorrect   *bool    `json:"is_correct,omitempty"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	for _, id := range []string{req.ID, req.FeedbackID} {
		if _, err := priorityUUID(id); err != nil {
			return nil, err
		}
	}
	if !priorityBounded(10000, req.Comment) || strings.TrimSpace(req.Comment) == "" {
		return nil, notebookInvalid("bounded nonempty comment required")
	}
	if req.EarnedScore != nil && req.MaxScore == nil {
		return nil, notebookInvalid("max_score required")
	}
	if req.MaxScore != nil {
		if err := priorityScores(req.EarnedScore, *req.MaxScore); err != nil {
			return nil, err
		}
	}
	owner, g, role, err := teacherGrant(ctx, tx, uid, req.ID)
	if err != nil {
		return nil, err
	}
	d, err := priorityRead(ctx, tx, owner, "work", g.WorkID)
	if err != nil {
		return nil, err
	}
	var w priorityWork
	_ = json.Unmarshal(d.Payload, &w)
	if req.StepID != "" {
		found := false
		for _, step := range w.Steps {
			if step.ID == req.StepID {
				found = true
			}
		}
		if !found {
			return nil, notebookInvalid("step is not in selected work")
		}
	}
	record := map[string]any{"share_id": req.ID, "work_id": g.WorkID, "feedback_id": req.FeedbackID, "step_id": req.StepID,
		"comment": req.Comment, "earned_score": req.EarnedScore, "max_score": req.MaxScore, "is_correct": req.IsCorrect,
		"source": "teacher_review", "verified": true, "author_id": uid, "author_role": role, "class_id": g.ClassID,
		"qualification_certified": false, "create_hash": priorityHash(req)}
	var old []byte
	err = tx.QueryRow(ctx, `SELECT payload FROM learning_coordination WHERE id=$1 AND user_id=$2 AND actor_id=$3 AND kind='teacher_feedback'`, req.FeedbackID, owner, uid).Scan(&old)
	if err == nil {
		var saved map[string]any
		_ = json.Unmarshal(old, &saved)
		if saved["create_hash"] != record["create_hash"] {
			return nil, priorityConflict()
		}
		return json.RawMessage(old), nil
	}
	if err != pgx.ErrNoRows {
		return nil, err
	}
	if err := coordinationQuota(ctx, tx, owner, "teacher_feedback"); err != nil {
		return nil, err
	}
	record["created_at"] = time.Now().UTC()
	_, err = tx.Exec(ctx, `INSERT INTO learning_coordination(id,user_id,kind,actor_id,work_id,class_id,teacher_id,payload)
		VALUES($1,$2,'teacher_feedback',$3,$4,$5,$3,$6)`, req.FeedbackID, owner, uid, g.WorkID, g.ClassID, notebookValue(record))
	return notebookValue(record), err
}

func learningTeacherDispute(ctx context.Context, tx pgx.Tx, uid uuid.UUID, payload []byte) (json.RawMessage, error) {
	var req struct {
		ID         string `json:"id"`
		RequestID  string `json:"request_id"`
		FeedbackID string `json:"feedback_id"`
		Reason     string `json:"reason"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	for _, id := range []string{req.ID, req.RequestID, req.FeedbackID} {
		if _, err := priorityUUID(id); err != nil {
			return nil, err
		}
	}
	if strings.TrimSpace(req.Reason) == "" || !priorityBounded(10000, req.Reason) {
		return nil, notebookInvalid("bounded reason required")
	}
	var teacher, class *uuid.UUID
	var shareID string
	if err := tx.QueryRow(ctx, `SELECT teacher_id,class_id,payload->>'share_id' FROM learning_coordination WHERE id=$1 AND user_id=$2 AND work_id=$3 AND kind='teacher_feedback'`,
		req.FeedbackID, uid, req.ID).Scan(&teacher, &class, &shareID); err != nil {
		return nil, err
	}
	record := map[string]any{"work_id": req.ID, "feedback_id": req.FeedbackID, "share_id": shareID, "request_id": req.RequestID, "reason": req.Reason, "source": "learner_dispute", "create_hash": priorityHash(req)}
	var hash string
	err := tx.QueryRow(ctx, `SELECT payload->>'create_hash' FROM learning_coordination WHERE id=$1 AND user_id=$2 AND kind='teacher_dispute'`, req.RequestID, uid).Scan(&hash)
	if err == nil {
		if hash != priorityHash(req) {
			return nil, priorityConflict()
		}
		return coordinationView(ctx, tx, uid, "teacher_dispute", req.RequestID)
	}
	if err != pgx.ErrNoRows {
		return nil, err
	}
	if err := coordinationQuota(ctx, tx, uid, "teacher_dispute"); err != nil {
		return nil, err
	}
	if _, err := tx.Exec(ctx, `INSERT INTO learning_coordination(id,user_id,kind,actor_id,work_id,class_id,teacher_id,payload)
		VALUES($1,$2,'teacher_dispute',$2,$3,$4,$5,$6)`, req.RequestID, uid, req.ID, class, teacher, notebookValue(record)); err != nil {
		return nil, err
	}
	return coordinationView(ctx, tx, uid, "teacher_dispute", req.RequestID)
}

func learningFeedback(ctx context.Context, tx pgx.Tx, uid uuid.UUID, payload []byte) (json.RawMessage, error) {
	var q struct{}
	if err := notebookDecode(payload, &q); err != nil {
		return nil, err
	}
	items, err := notebookRows(ctx, tx, `SELECT payload-'create_hash' FROM learning_coordination WHERE user_id=$1 AND kind='teacher_feedback'
		UNION ALL SELECT jsonb_build_object('work_id',d.id,'feedback_id',f->>'feedback_id','step_id',f->>'step_id',
		'comment',f->>'comment','is_correct',f->'is_correct','earned_score',f->'earned_score','max_score',f->'max_score',
		'source',f->>'source','verified',false,'author_id',f->>'actor_id','created_at',f->'created_at')
		FROM priority_learning_documents d CROSS JOIN LATERAL jsonb_array_elements(COALESCE(d.payload->'feedback','[]'::jsonb)) f
		WHERE d.user_id=$1 AND d.kind='work'
		UNION ALL SELECT jsonb_build_object('work_id',snapshot->>'work_id','feedback_id',snapshot->'payload'->>'feedback_id',
		'step_id',snapshot->'payload'->>'step_id','comment',snapshot->'payload'->>'comment',
		'is_correct',snapshot->'payload'->'is_correct','earned_score',snapshot->'payload'->'earned_score','max_score',snapshot->'payload'->'max_score',
		'source','backup_unverified','verified',false,'author_id',snapshot->>'actor_id','created_at',snapshot->'created_at')
		FROM learning_coordination_archives a WHERE a.user_id=$1 AND snapshot->>'kind'='teacher_feedback'
		AND NOT EXISTS(SELECT 1 FROM learning_coordination live WHERE live.id=a.id AND live.user_id=$1 AND live.kind='teacher_feedback')
		LIMIT 2000`, uid)
	return notebookValue(map[string]any{"items": items, "evidence_basis": "human_feedback_not_certified_mastery"}), err
}
