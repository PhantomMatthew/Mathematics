package server

import (
	"context"
	"encoding/json"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

func coordinationActor(ctx context.Context, uid uuid.UUID) (uuid.UUID, bool, error) {
	c, ok := auth.ClaimsFromContext(ctx)
	if !ok || c.Type != auth.TokenInternal || c.Service != "gateway-family" {
		return uid, false, nil
	}
	md, _ := metadata.FromIncomingContext(ctx)
	values := md.Get("x-family-actor-id")
	if len(values) != 1 {
		return uuid.Nil, false, status.Error(codes.PermissionDenied, "family actor required")
	}
	actor, err := notebookUUID(values[0])
	if err != nil || actor == uid {
		return uuid.Nil, false, status.Error(codes.PermissionDenied, "distinct family actor required")
	}
	return actor, true, nil
}

func coordinationOwner(ctx context.Context, uid uuid.UUID) error {
	_, delegated, err := coordinationActor(ctx, uid)
	if err != nil {
		return err
	}
	if delegated {
		return status.Error(codes.PermissionDenied, "learner must decide personally")
	}
	return nil
}

func coordinationQuota(ctx context.Context, tx pgx.Tx, uid uuid.UUID, kind string) error {
	var n int
	if err := tx.QueryRow(ctx, `SELECT count(*) FROM learning_coordination WHERE user_id=$1 AND kind=$2`, uid, kind).Scan(&n); err != nil {
		return err
	}
	if n >= 2000 {
		return status.Error(codes.ResourceExhausted, "coordination record quota reached")
	}
	return nil
}

func coordinationPermission(ctx context.Context, tx pgx.Tx, uid, actor uuid.UUID, scope string) error {
	var id uuid.UUID
	err := tx.QueryRow(ctx, `SELECT r.id FROM family_relationships r
		JOIN family_profiles p ON p.tenant_id=r.tenant_id AND p.user_id=r.parent_id AND p.enabled
		JOIN users u ON u.id=r.parent_id AND u.deleted_at IS NULL
		WHERE r.parent_id=$1 AND r.child_id=$2 AND r.status='active' AND $3=ANY(r.granted_scopes)
		ORDER BY r.id LIMIT 1 FOR SHARE OF r,p,u`, actor, uid, scope).Scan(&id)
	if err == pgx.ErrNoRows {
		return status.Error(codes.PermissionDenied, "active family relationship and "+scope+" scope required")
	}
	return err
}

func coordinationView(ctx context.Context, tx pgx.Tx, uid uuid.UUID, kind, id string) (json.RawMessage, error) {
	return notebookJSON(ctx, tx, `SELECT payload || jsonb_build_object('id',id,'actor_id',actor_id,
		'created_at',created_at,'updated_at',updated_at) FROM learning_coordination
		WHERE id=$1 AND user_id=$2 AND kind=$3`, id, uid, kind)
}

func priorityCoordinationView(ctx context.Context, tx pgx.Tx, uid uuid.UUID, d priorityDocument) (json.RawMessage, error) {
	var view map[string]any
	if err := json.Unmarshal(priorityView(d), &view); err != nil {
		return nil, err
	}
	items, err := notebookRows(ctx, tx, `SELECT payload || jsonb_build_object('id',id,'actor_id',actor_id,'kind',kind,'created_at',created_at)
		FROM learning_coordination WHERE user_id=$1 AND work_id=$2 AND kind IN ('companion','teacher_feedback','teacher_dispute') ORDER BY created_at,id`, uid, d.ID)
	if err != nil {
		return nil, err
	}
	view["coordination_history"] = items
	archived, err := notebookRows(ctx, tx, `SELECT jsonb_build_object('snapshot',snapshot,'verified',false,'source','backup_unverified')
		FROM learning_coordination_archives WHERE user_id=$1 AND snapshot->>'work_id'=$2 ORDER BY id`, uid, d.ID)
	if err != nil {
		return nil, err
	}
	view["restored_coordination_audit"] = archived
	return notebookValue(view), nil
}

func (s *MistakeServer) learningCoordination(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	actor, delegated, err := coordinationActor(ctx, uid)
	if err != nil {
		return nil, err
	}
	if delegated {
		scope := ""
		switch op {
		case "learning.daily.get", "learning.progress.get", "learning.diagnosis.get":
			scope = "read_progress"
		case "learning.feedback.list":
			scope = "read_feedback"
		case "learning.plan-proposal.create", "learning.plan-proposal.list":
			scope = "manage_plans"
		case "learning.companion.create":
			scope = "companion_work"
		}
		if scope != "" {
			if err := coordinationPermission(ctx, tx, uid, actor, scope); err != nil {
				return nil, err
			}
		}
	}
	switch {
	case op == "learning.daily.get":
		return learningDaily(ctx, tx, uid, payload)
	case op == "learning.progress.get" || op == "learning.diagnosis.get":
		return learningProgress(ctx, tx, uid, op, payload)
	case strings.HasPrefix(op, "learning.plan-proposal."):
		return s.learningProposal(ctx, tx, uid, op, payload)
	case op == "learning.companion.create":
		return learningCompanion(ctx, tx, uid, payload)
	case op == "learning.feedback.list":
		return learningFeedback(ctx, tx, uid, payload)
	default:
		return learningTeacher(ctx, tx, uid, op, payload)
	}
}
