package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"sort"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
)

var familyScopes = []string{"assist_capture", "manage_plans", "read_summary", "read_progress", "read_feedback", "companion_work"}

// Family mutations, quotas, cycle checks and account deletion share one lock.
// This deliberately favors simple serializable consent decisions over throughput.
const familyLockSQL = `SELECT pg_advisory_xact_lock(390039)`

type familySession struct {
	ctx    context.Context
	tx     pgx.Tx
	actor  uuid.UUID
	tenant string
}

func familyInvalid(message string) error { return status.Error(codes.InvalidArgument, message) }
func familyDenied() error                { return status.Error(codes.PermissionDenied, "FAMILY_ACCESS_DENIED") }
func familyConflict() error              { return status.Error(codes.Aborted, "FAMILY_CONFLICT") }

func familyID(id string) bool {
	u, err := uuid.Parse(id)
	return err == nil && u != uuid.Nil && u.String() == id
}

func familyName(name string) bool {
	if name == "" || strings.TrimSpace(name) != name || !utf8.ValidString(name) || utf8.RuneCountInString(name) > 50 {
		return false
	}
	for _, c := range name {
		if unicode.IsControl(c) {
			return false
		}
	}
	return true
}

func familyDecode(raw []byte, target any) error {
	if len(raw) == 0 || len(raw) > 16384 {
		return familyInvalid("FAMILY_INVALID_PAYLOAD")
	}
	// Reject duplicate keys as well as unknown fields, null, and trailing JSON.
	d := json.NewDecoder(bytes.NewReader(raw))
	tok, err := d.Token()
	if err != nil || tok != json.Delim('{') {
		return familyInvalid("FAMILY_JSON_OBJECT_REQUIRED")
	}
	seen := map[string]bool{}
	for d.More() {
		key, err := d.Token()
		if err != nil {
			return familyInvalid("FAMILY_INVALID_JSON")
		}
		k, ok := key.(string)
		if !ok || seen[k] {
			return familyInvalid("FAMILY_DUPLICATE_FIELD")
		}
		seen[k] = true
		var value json.RawMessage
		if d.Decode(&value) != nil || bytes.Equal(bytes.TrimSpace(value), []byte("null")) {
			return familyInvalid("FAMILY_INVALID_FIELD")
		}
	}
	if _, err := d.Token(); err != nil {
		return familyInvalid("FAMILY_INVALID_JSON")
	}
	d = json.NewDecoder(bytes.NewReader(raw))
	d.DisallowUnknownFields()
	if err := d.Decode(target); err != nil {
		return familyInvalid("FAMILY_INVALID_FIELDS")
	}
	if err := d.Decode(new(any)); err != io.EOF {
		return familyInvalid("FAMILY_TRAILING_JSON")
	}
	return nil
}

func familyValidateScopes(scopes []string) ([]string, error) {
	if scopes == nil || len(scopes) > len(familyScopes) {
		return nil, familyInvalid("FAMILY_INVALID_SCOPES")
	}
	result := append([]string{}, scopes...)
	sort.Strings(result)
	for i, scope := range result {
		if !sortContains(familyScopes, scope) || (i > 0 && result[i-1] == scope) {
			return nil, familyInvalid("FAMILY_INVALID_SCOPES")
		}
	}
	return result, nil
}

func sortContains(values []string, value string) bool {
	for _, s := range values {
		if s == value {
			return true
		}
	}
	return false
}

func (s *UserServer) Family(ctx context.Context, req *userv1.FamilyRequest) (*userv1.FamilyResponse, error) {
	claims, ok := auth.ClaimsFromContext(ctx)
	if !ok || claims.UserID == uuid.Nil || (claims.Type != auth.TokenAccess && claims.Type != auth.TokenInternal) {
		return nil, status.Error(codes.Unauthenticated, "missing authenticated user")
	}
	if req == nil {
		return nil, familyInvalid("FAMILY_REQUEST_REQUIRED")
	}
	tenant := claims.TenantID
	if tenant == "" {
		tenant = "default"
	}
	if len(tenant) > 100 || strings.TrimSpace(tenant) != tenant {
		return nil, familyDenied()
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Error(codes.Internal, "family transaction unavailable")
	}
	defer tx.Rollback(ctx)
	// Learner tokens use the existing token lifecycle, whose tenant claim is empty.
	// Resolve their immutable account tenant; never accept an explicit mismatch.
	var boundTenant string
	e := tx.QueryRow(ctx, `SELECT tenant_id FROM family_learner_credentials WHERE child_id=$1`, claims.UserID).Scan(&boundTenant)
	if e != nil && !errors.Is(e, pgx.ErrNoRows) {
		return nil, status.Error(codes.Internal, "family account unavailable")
	}
	if e == nil {
		if claims.TenantID != "" && claims.TenantID != boundTenant {
			return nil, familyDenied()
		}
		tenant = boundTenant
	}
	f := &familySession{ctx: ctx, tx: tx, actor: claims.UserID, tenant: tenant}
	// Read-only session validation must not queue behind unrelated family mutations.
	if req.Operation != "session.check" {
		if _, err = tx.Exec(ctx, familyLockSQL); err != nil {
			return nil, status.Error(codes.Internal, "family lock unavailable")
		}
	}
	if err := f.active(claims.UserID.String()); err != nil {
		return nil, err
	}
	if err := s.recoverySession(f, claims); err != nil {
		return nil, err
	}
	var result any
	switch req.Operation {
	case "session.check":
		err = familyDecode(req.Payload, &struct{}{})
		result = map[string]bool{"valid": true}
	case "recovery.generate", "recovery.status", "recovery.revoke":
		result, err = s.recoveryManage(f, claims, req.Operation, req.Payload)
	case "case.capabilities", "case.create", "case.list", "case.get", "case.submit_info", "case.appeal",
		"case.operator.list", "case.operator.accept", "case.operator.request_info", "case.operator.decide":
		result, err = s.familyCase(f, claims, req.Operation, req.Payload)
	case "profile.get", "profile.enable":
		result, err = f.profile(req.Operation, req.Payload)
	case "child.create":
		result, err = f.createChild(req.Payload)
	case "child.list", "relationship.list":
		result, err = f.listRelationships(req.Operation, req.Payload)
	case "relationship.update", "relationship.revoke":
		result, err = f.changeRelationship(req.Operation, req.Payload)
	case "invitation.create", "invitation.list", "invitation.revoke", "invitation.preview", "invitation.accept":
		result, err = f.invitation(req.Operation, req.Payload)
	case "action.begin", "action.finish", "action.list":
		result, err = f.action(req.Operation, req.Payload)
	case "handoff.create", "handoff.revoke":
		result, err = f.handoff(req.Operation, req.Payload)
	case "dispute.create", "dispute.list":
		result, err = f.dispute(req.Operation, req.Payload)
	case "credential.change":
		result, err = s.changeLearnerCredential(f, req.Payload)
	case "credential.recover":
		return nil, status.Error(codes.Unimplemented, "LEARNER_RECOVERY_UNSUPPORTED")
	default:
		return nil, familyInvalid("FAMILY_UNKNOWN_OPERATION")
	}
	if err != nil {
		if _, ok := status.FromError(err); ok {
			return nil, err
		}
		return nil, status.Error(codes.Internal, "family storage failure")
	}
	payload, err := json.Marshal(result)
	if err != nil {
		return nil, status.Error(codes.Internal, "family response failure")
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Error(codes.Internal, "family commit failure")
	}
	return &userv1.FamilyResponse{Payload: payload}, nil
}

func (f *familySession) active(id string) error {
	var found string
	err := f.tx.QueryRow(f.ctx, `SELECT id::text FROM users WHERE id=$1 AND deleted_at IS NULL FOR SHARE`, id).Scan(&found)
	if errors.Is(err, pgx.ErrNoRows) {
		return familyDenied()
	}
	return err
}

func (f *familySession) parent(id string) error {
	if err := f.active(id); err != nil {
		return err
	}
	var enabled bool
	err := f.tx.QueryRow(f.ctx, `SELECT enabled FROM family_profiles WHERE tenant_id=$1 AND user_id=$2`, f.tenant, id).Scan(&enabled)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && !enabled) {
		return familyDenied()
	}
	return err
}

type familyProfile struct {
	Enabled      bool   `json:"enabled"`
	DisplayName  string `json:"display_name"`
	Verification string `json:"verification"`
}

func (f *familySession) profile(op string, raw []byte) (any, error) {
	if op == "profile.enable" {
		var p struct {
			DisplayName string `json:"display_name"`
			Declaration bool   `json:"guardian_declaration"`
		}
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		if !p.Declaration || !familyName(p.DisplayName) {
			return nil, familyInvalid("FAMILY_DECLARATION_AND_NAME_REQUIRED")
		}
		if _, err := f.tx.Exec(f.ctx, `INSERT INTO family_profiles(tenant_id,user_id,display_name) VALUES($1,$2,$3)
			ON CONFLICT(tenant_id,user_id) DO UPDATE SET enabled=true,display_name=excluded.display_name,updated_at=clock_timestamp()`,
			f.tenant, f.actor, p.DisplayName); err != nil {
			return nil, err
		}
	} else if err := familyDecode(raw, &struct{}{}); err != nil {
		return nil, err
	}
	p := familyProfile{Verification: "none"}
	err := f.tx.QueryRow(f.ctx, `SELECT enabled,display_name,verification FROM family_profiles WHERE tenant_id=$1 AND user_id=$2`,
		f.tenant, f.actor).Scan(&p.Enabled, &p.DisplayName, &p.Verification)
	if errors.Is(err, pgx.ErrNoRows) {
		err = nil
	}
	return p, err
}

type familyRelationship struct {
	ID             string    `json:"id"`
	RelationshipID string    `json:"relationship_id"`
	ParentID       string    `json:"parent_id"`
	ChildID        string    `json:"child_id"`
	ParentName     string    `json:"parent_name"`
	Nickname       string    `json:"nickname"`
	Grade          int       `json:"grade"`
	Relationship   string    `json:"relationship"`
	Managed        bool      `json:"managed_child"`
	Scopes         []string  `json:"granted_scopes"`
	Verification   string    `json:"verification"`
	Status         string    `json:"status"`
	UpdatedAt      time.Time `json:"updated_at"`
}

const familyRelationshipSelect = `SELECT r.id::text,r.parent_id::text,r.child_id::text,
	COALESCE(p.display_name,''),COALESCE(u.nickname,''),COALESCE(u.grade,0),
	r.relationship,r.managed_child,r.granted_scopes,r.verification,r.status,r.updated_at
	FROM family_relationships r JOIN users u ON u.id=r.child_id
	JOIN users a ON a.id=r.parent_id
	JOIN family_profiles p ON p.tenant_id=r.tenant_id AND p.user_id=r.parent_id `

func scanFamilyRelationship(row pgx.Row) (familyRelationship, error) {
	var r familyRelationship
	err := row.Scan(&r.ID, &r.ParentID, &r.ChildID, &r.ParentName, &r.Nickname, &r.Grade,
		&r.Relationship, &r.Managed, &r.Scopes, &r.Verification, &r.Status, &r.UpdatedAt)
	r.RelationshipID = r.ID
	return r, err
}

func (f *familySession) relationship(id string) (familyRelationship, error) {
	r, err := scanFamilyRelationship(f.tx.QueryRow(f.ctx, familyRelationshipSelect+
		`WHERE r.tenant_id=$1 AND r.id=$2 AND (r.parent_id=$3 OR r.child_id=$3)`, f.tenant, id, f.actor))
	if errors.Is(err, pgx.ErrNoRows) {
		return r, familyDenied()
	}
	return r, err
}

func (f *familySession) capacity(parent string) error {
	var count int
	err := f.tx.QueryRow(f.ctx, `SELECT count(*) FROM family_relationships WHERE tenant_id=$1 AND parent_id=$2 AND status='active'`, f.tenant, parent).Scan(&count)
	if err == nil && count >= 20 {
		return status.Error(codes.ResourceExhausted, "FAMILY_CHILD_LIMIT")
	}
	return err
}

func (f *familySession) createChild(raw []byte) (any, error) {
	var p struct {
		ID          string `json:"id"`
		Nickname    string `json:"nickname"`
		Grade       int    `json:"grade"`
		Declaration bool   `json:"guardian_declaration"`
	}
	if err := familyDecode(raw, &p); err != nil {
		return nil, err
	}
	if !familyID(p.ID) || !familyName(p.Nickname) || p.Grade < 1 || p.Grade > 12 || !p.Declaration {
		return nil, familyInvalid("FAMILY_INVALID_CHILD")
	}
	if err := f.parent(f.actor.String()); err != nil {
		return nil, err
	}
	var creator, tenant, name string
	var grade int
	err := f.tx.QueryRow(f.ctx, `SELECT creator_id::text,tenant_id,nickname,grade FROM family_managed_children WHERE child_id=$1`, p.ID).Scan(&creator, &tenant, &name, &grade)
	if err == nil {
		if creator != f.actor.String() || tenant != f.tenant || name != p.Nickname || grade != p.Grade {
			return nil, familyConflict()
		}
		var unclaimed bool
		if err := f.tx.QueryRow(f.ctx, `SELECT phone IS NULL AND deleted_at IS NULL
			AND NOT EXISTS(SELECT 1 FROM family_managed_children WHERE child_id=users.id AND claimed_at IS NOT NULL)
			AND NOT EXISTS(SELECT 1 FROM refresh_tokens WHERE user_id=users.id)
			FROM users WHERE id=$1 FOR SHARE`, p.ID).Scan(&unclaimed); err != nil || !unclaimed {
			return nil, familyConflict()
		}
		r, err := scanFamilyRelationship(f.tx.QueryRow(f.ctx, familyRelationshipSelect+`WHERE r.tenant_id=$1 AND r.parent_id=$2 AND r.child_id=$3`, f.tenant, f.actor, p.ID))
		if err != nil {
			return nil, err
		}
		if r.Status == "active" {
			return r, nil
		}
		if err := f.noDispute(f.actor.String(), p.ID); err != nil {
			return nil, err
		}
		if err := f.capacity(f.actor.String()); err != nil {
			return nil, err
		}
		if _, err := f.tx.Exec(f.ctx, `UPDATE family_relationships SET status='active',granted_scopes=$2,updated_at=clock_timestamp() WHERE id=$1`, r.ID, familyScopes); err != nil {
			return nil, err
		}
		return f.relationship(r.ID)
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	if err := f.capacity(f.actor.String()); err != nil {
		return nil, err
	}
	// Bound lifetime managed-profile creation as well as currently active links.
	var total int
	if err := f.tx.QueryRow(f.ctx, `SELECT count(*) FROM family_managed_children WHERE tenant_id=$1 AND creator_id=$2`, f.tenant, f.actor).Scan(&total); err != nil {
		return nil, err
	}
	if total >= 20 {
		return nil, status.Error(codes.ResourceExhausted, "FAMILY_MANAGED_PROFILE_LIMIT")
	}
	tag, err := f.tx.Exec(f.ctx, `INSERT INTO users(id,nickname,grade) VALUES($1,$2,$3) ON CONFLICT(id) DO NOTHING`, p.ID, p.Nickname, p.Grade)
	if err != nil {
		return nil, err
	}
	if tag.RowsAffected() != 1 {
		return nil, familyConflict()
	}
	if _, err := f.tx.Exec(f.ctx, `INSERT INTO family_managed_children(child_id,tenant_id,creator_id,nickname,grade) VALUES($1,$2,$3,$4,$5)`, p.ID, f.tenant, f.actor, p.Nickname, p.Grade); err != nil {
		return nil, err
	}
	var id string
	if err := f.tx.QueryRow(f.ctx, `INSERT INTO family_relationships(tenant_id,parent_id,child_id,relationship,managed_child,verification,granted_scopes)
		VALUES($1,$2,$3,'parent',true,'self_declared',$4) RETURNING id::text`, f.tenant, f.actor, p.ID, familyScopes).Scan(&id); err != nil {
		return nil, err
	}
	return f.relationship(id)
}

type familyPage struct {
	Limit  int    `json:"limit"`
	Cursor string `json:"cursor"`
}

func (p *familyPage) validate() error {
	if p.Limit < 0 || p.Limit > 100 || p.Cursor != "" && !familyID(p.Cursor) {
		return familyInvalid("FAMILY_INVALID_PAGE")
	}
	if p.Limit == 0 {
		p.Limit = 50
	}
	if p.Cursor == "" {
		p.Cursor = uuid.Nil.String()
	}
	return nil
}

type familyList struct {
	Items      any    `json:"items"`
	NextCursor string `json:"next_cursor"`
}

func (f *familySession) listRelationships(op string, raw []byte) (any, error) {
	var p familyPage
	if err := familyDecode(raw, &p); err != nil {
		return nil, err
	}
	if err := p.validate(); err != nil {
		return nil, err
	}
	filter := ` AND (r.parent_id=$2 OR r.child_id=$2)`
	if op == "child.list" {
		if err := f.parent(f.actor.String()); err != nil {
			return nil, err
		}
		filter = ` AND r.parent_id=$2 AND r.status='active' AND p.enabled`
	}
	rows, err := f.tx.Query(f.ctx, familyRelationshipSelect+`WHERE r.tenant_id=$1 AND u.deleted_at IS NULL AND a.deleted_at IS NULL`+
		filter+` AND r.id>$3 ORDER BY r.id LIMIT $4`, f.tenant, f.actor, p.Cursor, p.Limit+1)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []familyRelationship{}
	for rows.Next() {
		r, err := scanFamilyRelationship(rows)
		if err != nil {
			return nil, err
		}
		items = append(items, r)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	next := ""
	if len(items) > p.Limit {
		items = items[:p.Limit]
		next = items[len(items)-1].ID
	}
	return familyList{Items: items, NextCursor: next}, nil
}

func (f *familySession) changeRelationship(op string, raw []byte) (any, error) {
	var id string
	var scopes []string
	var base time.Time
	if op == "relationship.revoke" {
		var p struct {
			ID string `json:"id"`
		}
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		id = p.ID
	} else {
		var p struct {
			ID     string   `json:"id"`
			Scopes []string `json:"granted_scopes"`
			Base   string   `json:"base_updated_at"`
		}
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		id = p.ID
		var err error
		scopes, err = familyValidateScopes(p.Scopes)
		if err != nil {
			return nil, err
		}
		base, err = time.Parse(time.RFC3339Nano, p.Base)
		if err != nil {
			return nil, familyInvalid("FAMILY_VERSION_REQUIRED")
		}
	}
	if !familyID(id) {
		return nil, familyInvalid("FAMILY_INVALID_ID")
	}
	r, err := f.relationship(id)
	if err != nil {
		return nil, err
	}
	if op == "relationship.revoke" {
		if err := f.revokeHandoffs(r.ChildID); err != nil {
			return nil, err
		}
		_, err = f.tx.Exec(f.ctx, `UPDATE family_relationships SET status='revoked',updated_at=CASE WHEN status='active' THEN clock_timestamp() ELSE updated_at END WHERE id=$1`, id)
		return map[string]string{"id": id, "status": "revoked"}, err
	}
	if r.Status != "active" {
		return nil, familyDenied()
	}
	if r.ChildID != f.actor.String() {
		if !r.Managed || r.ParentID != f.actor.String() {
			return nil, familyDenied()
		}
		if err := f.parent(r.ParentID); err != nil {
			return nil, err
		}
		var unclaimed bool
		if err := f.tx.QueryRow(f.ctx, `SELECT EXISTS(SELECT 1 FROM family_managed_children m JOIN users u ON u.id=m.child_id
			WHERE m.child_id=$1 AND m.creator_id=$2 AND m.tenant_id=$3 AND m.claimed_at IS NULL AND u.phone IS NULL AND u.deleted_at IS NULL
			AND NOT EXISTS(SELECT 1 FROM refresh_tokens WHERE user_id=u.id))`,
			r.ChildID, f.actor, f.tenant).Scan(&unclaimed); err != nil {
			return nil, err
		}
		if !unclaimed {
			return nil, familyDenied()
		}
	}
	if !r.UpdatedAt.Equal(base) {
		return nil, familyConflict()
	}
	if _, err := f.tx.Exec(f.ctx, `UPDATE family_relationships SET granted_scopes=$2,updated_at=clock_timestamp() WHERE id=$1`, id, scopes); err != nil {
		return nil, err
	}
	return f.relationship(id)
}

// Account restore never silently restores consent or parent privileges.
func revokeFamilyForDeletedUser(ctx context.Context, tx pgx.Tx, id uuid.UUID) error {
	if _, err := tx.Exec(ctx, familyLockSQL); err != nil {
		return err
	}
	for _, q := range []string{
		`UPDATE family_profiles SET enabled=false,updated_at=clock_timestamp() WHERE user_id=$1`,
		`UPDATE family_relationships SET status='revoked',updated_at=clock_timestamp() WHERE (parent_id=$1 OR child_id=$1) AND status='active'`,
		`UPDATE family_invitations SET status='revoked' WHERE parent_id=$1 AND status='pending'`,
		`UPDATE family_handoffs SET status='revoked' WHERE (creator_id=$1 OR child_id=$1) AND status='pending'`,
		`DELETE FROM family_recovery_codes WHERE child_id=$1`,
	} {
		if _, err := tx.Exec(ctx, q, id); err != nil {
			return err
		}
	}
	return nil
}
