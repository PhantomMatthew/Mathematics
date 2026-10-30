package server

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"golang.org/x/crypto/argon2"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/encoding/protojson"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/services/user/internal/repo/sqlcdb"
)

var learnerUsernameRE = regexp.MustCompile(`^[a-z0-9][a-z0-9_.-]{5,39}$`)

// Bound memory across all server instances in this process (2 * 64 MiB).
var learnerKDFSlots = make(chan struct{}, 2)

func learnerAuthDenied() error {
	return status.Error(codes.Unauthenticated, "LEARNER_AUTH_FAILED")
}

func learnerUsername(s string) (string, bool) {
	for _, c := range s {
		if c > 127 {
			return "", false
		}
	}
	s = strings.ToLower(strings.TrimSpace(s))
	return s, learnerUsernameRE.MatchString(s)
}

func learnerPassword(s string) bool {
	return utf8.ValidString(s) && len(s) >= 12 && len(s) <= 128
}

func learnerDerive(ctx context.Context, password string, salt []byte) ([]byte, error) {
	select {
	case learnerKDFSlots <- struct{}{}:
		defer func() { <-learnerKDFSlots }()
	case <-ctx.Done():
		return nil, status.FromContextError(ctx.Err()).Err()
	default:
		return nil, status.Error(codes.ResourceExhausted, "LEARNER_AUTH_BUSY")
	}
	return argon2.IDKey([]byte(password), salt, 3, 64*1024, 2, 32), nil
}

func learnerNewPassword(ctx context.Context, password string) ([]byte, []byte, error) {
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return nil, nil, err
	}
	hash, err := learnerDerive(ctx, password, salt)
	return salt, hash, err
}

func familyJSON(v any) (*userv1.FamilyResponse, error) {
	data, err := json.Marshal(v)
	if err != nil {
		return nil, status.Error(codes.Internal, "family response failure")
	}
	return &userv1.FamilyResponse{Payload: data}, nil
}

func learnerLoginJSON(v *userv1.LoginResponse) (*userv1.FamilyResponse, error) {
	data, err := (protojson.MarshalOptions{UseProtoNames: true, EmitUnpopulated: true}).Marshal(v)
	if err != nil {
		return nil, status.Error(codes.Internal, "learner response failure")
	}
	return &userv1.FamilyResponse{Payload: data}, nil
}

type learnerAuthPayload struct {
	Code      string   `json:"code"`
	Username  string   `json:"username"`
	Password  string   `json:"password"`
	DeviceID  string   `json:"device_id"`
	Scopes    []string `json:"granted_scopes"`
	Confirmed bool     `json:"confirmed"`
}

// LearnerAuth is intentionally public. Its operations never accept an
// actor/tenant/child ID from the caller; ownership comes from the code or login.
func (s *UserServer) LearnerAuth(ctx context.Context, req *userv1.FamilyRequest) (*userv1.FamilyResponse, error) {
	if req == nil {
		return nil, familyInvalid("FAMILY_REQUEST_REQUIRED")
	}
	if req.Operation == "recovery.recover" {
		return s.recoverLearner(ctx, req.Payload)
	}
	var p learnerAuthPayload
	switch req.Operation {
	case "handoff.preview":
		var preview struct {
			Code string `json:"code"`
		}
		if err := familyDecode(req.Payload, &preview); err != nil {
			return nil, err
		}
		p.Code = preview.Code
	case "handoff.accept":
		if err := familyDecode(req.Payload, &p); err != nil {
			return nil, err
		}
		if !p.Confirmed {
			return nil, familyInvalid("FAMILY_CONFIRMATION_REQUIRED")
		}
		var err error
		p.Scopes, err = familyValidateScopes(p.Scopes)
		if err != nil {
			return nil, err
		}
	case "login":
		var login struct {
			Username string `json:"username"`
			Password string `json:"password"`
			DeviceID string `json:"device_id"`
		}
		if err := familyDecode(req.Payload, &login); err != nil {
			return nil, err
		}
		p.Username, p.Password, p.DeviceID = login.Username, login.Password, login.DeviceID
	default:
		return nil, familyInvalid("FAMILY_UNKNOWN_OPERATION")
	}
	var device uuid.UUID
	if req.Operation != "handoff.preview" {
		var ok bool
		p.Username, ok = learnerUsername(p.Username)
		if !ok || !learnerPassword(p.Password) {
			if req.Operation == "login" {
				return nil, learnerAuthDenied()
			}
			return nil, familyInvalid("LEARNER_INVALID_CREDENTIALS")
		}
		var err error
		device, err = uuid.Parse(p.DeviceID)
		if err != nil || device == uuid.Nil {
			return nil, familyInvalid("LEARNER_DEVICE_UUID_REQUIRED")
		}
	}
	// Derive accept credentials before acquiring the shared family consent lock.
	var salt, hash []byte
	var err error
	if req.Operation == "handoff.accept" {
		salt, hash, err = learnerNewPassword(ctx, p.Password)
		if err != nil {
			return nil, err
		}
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Error(codes.Internal, "learner transaction unavailable")
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, familyLockSQL); err != nil {
		return nil, status.Error(codes.Internal, "learner lock unavailable")
	}
	if req.Operation == "login" {
		return s.learnerLogin(ctx, tx, p, device)
	}
	codeHash, err := familyCodeHash(p.Code)
	if err != nil {
		return nil, learnerAuthDenied()
	}
	var id, child, creator, tenant, relationship, nickname, parentName string
	var scopes []string
	var expires time.Time
	err = tx.QueryRow(ctx, `SELECT h.id::text,h.child_id::text,h.creator_id::text,h.tenant_id,
		h.relationship_id::text,u.nickname,p.display_name,r.granted_scopes,h.expires_at
		FROM family_handoffs h
		JOIN family_managed_children m ON m.child_id=h.child_id AND m.creator_id=h.creator_id AND m.tenant_id=h.tenant_id
		JOIN family_relationships r ON r.id=h.relationship_id AND r.tenant_id=h.tenant_id
			AND r.parent_id=h.creator_id AND r.child_id=h.child_id
		JOIN family_profiles p ON p.tenant_id=h.tenant_id AND p.user_id=h.creator_id
		JOIN users u ON u.id=h.child_id JOIN users a ON a.id=h.creator_id
		WHERE h.code_hash=$1 AND h.status='pending' AND h.expires_at>clock_timestamp()
		AND m.claimed_at IS NULL AND u.deleted_at IS NULL AND a.deleted_at IS NULL
		AND u.phone IS NULL AND p.enabled AND r.status='active' AND r.managed_child
		AND NOT EXISTS(SELECT 1 FROM family_learner_credentials WHERE child_id=h.child_id)
		AND NOT EXISTS(SELECT 1 FROM refresh_tokens WHERE user_id=h.child_id)`, codeHash).
		Scan(&id, &child, &creator, &tenant, &relationship, &nickname, &parentName, &scopes, &expires)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, learnerAuthDenied()
	}
	if err != nil {
		return nil, status.Error(codes.Internal, "learner storage failure")
	}
	f := &familySession{ctx: ctx, tx: tx, actor: uuid.MustParse(child), tenant: tenant}
	if err := f.noDispute(creator, child); err != nil {
		return nil, learnerAuthDenied()
	}
	if req.Operation == "handoff.preview" {
		return familyJSON(map[string]any{"id": id, "child_id": child, "nickname": nickname,
			"parent_name": parentName, "requested_scopes": scopes, "expires_at": expires, "verification": "self_declared"})
	}
	for _, scope := range p.Scopes {
		if !sortContains(scopes, scope) {
			return nil, learnerAuthDenied()
		}
	}
	if err := f.noCycle(creator, child); err != nil {
		return nil, learnerAuthDenied()
	}
	_, err = tx.Exec(ctx, `INSERT INTO family_learner_credentials(child_id,tenant_id,creator_id,username,password_salt,password_hash)
		VALUES($1,$2,$3,$4,$5,$6)`, child, tenant, creator, p.Username, salt, hash)
	if err != nil {
		var pe *pgconn.PgError
		if errors.As(err, &pe) && pe.Code == "23505" {
			return nil, familyConflict()
		}
		return nil, status.Error(codes.Internal, "learner storage failure")
	}
	// All identity and learning records stay attached to the original child UUID.
	for _, statement := range []struct {
		sql  string
		args []any
	}{
		{`UPDATE family_managed_children SET claimed_at=clock_timestamp() WHERE child_id=$1 AND claimed_at IS NULL`, []any{child}},
		{`UPDATE family_relationships SET managed_child=false,verification='mutual_confirmation',granted_scopes=$2,updated_at=clock_timestamp() WHERE id=$1`, []any{relationship, p.Scopes}},
		{`UPDATE family_handoffs SET status=CASE WHEN id=$2::uuid THEN 'accepted' ELSE 'revoked' END WHERE child_id=$1 AND status='pending'`, []any{child, id}},
	} {
		if _, err := tx.Exec(ctx, statement.sql, statement.args...); err != nil {
			return nil, status.Error(codes.Internal, "learner claim failure")
		}
	}
	q := sqlcdb.New(tx)
	user, err := q.GetUserByID(ctx, uuid.MustParse(child))
	if err != nil {
		return nil, learnerAuthDenied()
	}
	login, err := s.issueTokenPair(ctx, q, user, device)
	if err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Error(codes.Internal, "learner commit failure")
	}
	return learnerLoginJSON(login)
}

func (s *UserServer) learnerLogin(ctx context.Context, tx pgx.Tx, p learnerAuthPayload, device uuid.UUID) (*userv1.FamilyResponse, error) {
	var child uuid.UUID
	var salt, hash []byte
	var locked bool
	err := tx.QueryRow(ctx, `SELECT c.child_id,c.password_salt,c.password_hash,
		COALESCE(c.locked_until>clock_timestamp(),false)
		FROM family_learner_credentials c JOIN users u ON u.id=c.child_id
		JOIN family_managed_children m ON m.child_id=c.child_id AND m.tenant_id=c.tenant_id AND m.creator_id=c.creator_id
		WHERE c.username=$1 AND u.deleted_at IS NULL AND m.claimed_at IS NOT NULL FOR UPDATE OF c`, p.Username).
		Scan(&child, &salt, &hash, &locked)
	if errors.Is(err, pgx.ErrNoRows) {
		// Avoid a cheap username-existence oracle.
		_, e := learnerDerive(ctx, p.Password, make([]byte, 16))
		if e != nil {
			return nil, e
		}
		return nil, learnerAuthDenied()
	}
	if err != nil {
		return nil, status.Error(codes.Internal, "learner storage failure")
	}
	if locked {
		return nil, learnerAuthDenied()
	}
	got, err := learnerDerive(ctx, p.Password, salt)
	if err != nil {
		return nil, err
	}
	if subtle.ConstantTimeCompare(got, hash) != 1 {
		if _, err := tx.Exec(ctx, `UPDATE family_learner_credentials SET
			failed_attempts=CASE WHEN locked_until IS NOT NULL AND locked_until<=clock_timestamp() THEN 1 ELSE failed_attempts+1 END,
			locked_until=CASE WHEN (CASE WHEN locked_until IS NOT NULL AND locked_until<=clock_timestamp() THEN 1 ELSE failed_attempts+1 END)>=5
				THEN clock_timestamp()+interval '15 minutes' ELSE NULL END WHERE child_id=$1`, child); err != nil {
			return nil, status.Error(codes.Internal, "learner storage failure")
		}
		if err := tx.Commit(ctx); err != nil {
			return nil, status.Error(codes.Internal, "learner commit failure")
		}
		return nil, learnerAuthDenied()
	}
	if _, err := tx.Exec(ctx, `UPDATE family_learner_credentials SET failed_attempts=0,locked_until=NULL WHERE child_id=$1`, child); err != nil {
		return nil, status.Error(codes.Internal, "learner storage failure")
	}
	q := sqlcdb.New(tx)
	user, err := q.GetUserByID(ctx, child)
	if err != nil {
		return nil, learnerAuthDenied()
	}
	result, err := s.issueTokenPair(ctx, q, user, device)
	if err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Error(codes.Internal, "learner commit failure")
	}
	return learnerLoginJSON(result)
}

func (s *UserServer) changeLearnerCredential(f *familySession, raw []byte) (any, error) {
	var p struct {
		Current string `json:"current_password"`
		New     string `json:"new_password"`
	}
	if err := familyDecode(raw, &p); err != nil {
		return nil, err
	}
	if !learnerPassword(p.Current) || !learnerPassword(p.New) {
		return nil, familyInvalid("LEARNER_INVALID_CREDENTIALS")
	}
	var salt, hash []byte
	if err := f.tx.QueryRow(f.ctx, `SELECT password_salt,password_hash FROM family_learner_credentials
		WHERE child_id=$1 AND tenant_id=$2`, f.actor, f.tenant).Scan(&salt, &hash); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, learnerAuthDenied()
		}
		return nil, err
	}
	got, err := learnerDerive(f.ctx, p.Current, salt)
	if err != nil {
		return nil, err
	}
	if subtle.ConstantTimeCompare(got, hash) != 1 {
		return nil, learnerAuthDenied()
	}
	salt, hash, err = learnerNewPassword(f.ctx, p.New)
	if err != nil {
		return nil, err
	}
	if _, err := f.tx.Exec(f.ctx, `UPDATE family_learner_credentials SET password_salt=$2,password_hash=$3,
		failed_attempts=0,locked_until=NULL,updated_at=clock_timestamp() WHERE child_id=$1`, f.actor, salt, hash); err != nil {
		return nil, err
	}
	if err := sqlcdb.New(f.tx).RevokeRefreshTokensByUser(f.ctx, f.actor); err != nil {
		return nil, err
	}
	return map[string]string{"status": "changed"}, nil
}

func (f *familySession) noCycle(parent, child string) error {
	var cycle bool
	if err := f.tx.QueryRow(f.ctx, `WITH RECURSIVE descendants(id) AS (
		SELECT child_id FROM family_relationships WHERE tenant_id=$1 AND parent_id=$2 AND status='active'
		UNION SELECT r.child_id FROM family_relationships r JOIN descendants d ON r.parent_id=d.id
		WHERE r.tenant_id=$1 AND r.status='active')
		SELECT $2::uuid=$3::uuid OR EXISTS(SELECT 1 FROM descendants WHERE id=$3)`, f.tenant, child, parent).Scan(&cycle); err != nil {
		return err
	}
	if cycle {
		return familyDenied()
	}
	return nil
}

func (f *familySession) revokeHandoffs(child string) error {
	_, err := f.tx.Exec(f.ctx, `UPDATE family_handoffs SET status='revoked' WHERE child_id=$1 AND tenant_id=$2 AND status='pending'`, child, f.tenant)
	return err
}

func (f *familySession) handoff(op string, raw []byte) (any, error) {
	if op == "handoff.revoke" {
		var p struct {
			ID string `json:"id"`
		}
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		if !familyID(p.ID) {
			return nil, familyInvalid("FAMILY_INVALID_ID")
		}
		var state string
		err := f.tx.QueryRow(f.ctx, `SELECT status FROM family_handoffs WHERE id=$1 AND tenant_id=$2 AND creator_id=$3`, p.ID, f.tenant, f.actor).Scan(&state)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, familyDenied()
		}
		if err != nil {
			return nil, err
		}
		if state == "accepted" {
			return nil, familyConflict()
		}
		_, err = f.tx.Exec(f.ctx, `UPDATE family_handoffs SET status='revoked' WHERE id=$1`, p.ID)
		return map[string]string{"id": p.ID, "status": "revoked"}, err
	}
	var p struct {
		ChildID   string `json:"child_id"`
		Confirmed bool   `json:"confirmed"`
	}
	if err := familyDecode(raw, &p); err != nil {
		return nil, err
	}
	if !familyID(p.ChildID) || !p.Confirmed {
		return nil, familyInvalid("FAMILY_CHILD_AND_CONFIRMATION_REQUIRED")
	}
	if err := f.parent(f.actor.String()); err != nil {
		return nil, err
	}
	var relationship string
	err := f.tx.QueryRow(f.ctx, `SELECT r.id::text FROM family_managed_children m
		JOIN users u ON u.id=m.child_id JOIN family_relationships r ON r.child_id=m.child_id
		AND r.parent_id=m.creator_id AND r.tenant_id=m.tenant_id
		WHERE m.child_id=$1 AND m.creator_id=$2 AND m.tenant_id=$3 AND m.claimed_at IS NULL
		AND u.phone IS NULL AND u.deleted_at IS NULL AND r.status='active' AND r.managed_child
		AND NOT EXISTS(SELECT 1 FROM family_learner_credentials WHERE child_id=m.child_id)
		AND NOT EXISTS(SELECT 1 FROM refresh_tokens WHERE user_id=m.child_id)`, p.ChildID, f.actor, f.tenant).Scan(&relationship)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, familyDenied()
	}
	if err != nil {
		return nil, err
	}
	if err := f.noDispute(f.actor.String(), p.ChildID); err != nil {
		return nil, err
	}
	var count int
	if err := f.tx.QueryRow(f.ctx, `SELECT count(*) FROM family_handoffs WHERE creator_id=$1 AND created_at>clock_timestamp()-interval '15 minutes'`, f.actor).Scan(&count); err != nil {
		return nil, err
	}
	if count >= 10 {
		return nil, status.Error(codes.ResourceExhausted, "FAMILY_HANDOFF_LIMIT")
	}
	if err := f.revokeHandoffs(p.ChildID); err != nil {
		return nil, err
	}
	secret := make([]byte, 32)
	if _, err := rand.Read(secret); err != nil {
		return nil, err
	}
	code := base64.RawURLEncoding.EncodeToString(secret)
	hash, _ := familyCodeHash(code)
	var id string
	var expires time.Time
	err = f.tx.QueryRow(f.ctx, `INSERT INTO family_handoffs(child_id,creator_id,tenant_id,relationship_id,code_hash)
		VALUES($1,$2,$3,$4,$5) RETURNING id::text,expires_at`, p.ChildID, f.actor, f.tenant, relationship, hash).Scan(&id, &expires)
	return map[string]any{"id": id, "code": code, "expires_at": expires, "child_id": p.ChildID}, err
}
