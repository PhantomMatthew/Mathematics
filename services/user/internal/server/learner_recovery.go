package server

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/user/internal/repo/sqlcdb"
)

const recoveryBatchSize = 8

func recoveryDenied() error {
	return status.Error(codes.Unauthenticated, "LEARNER_RECOVERY_FAILED")
}

func recoveryHash(code string) ([]byte, bool) {
	raw, err := base64.RawURLEncoding.DecodeString(code)
	if err != nil || len(raw) != 32 || base64.RawURLEncoding.EncodeToString(raw) != code {
		return make([]byte, 32), false
	}
	sum := sha256.Sum256(raw)
	return sum[:], true
}

func recoveryAudit(f *familySession, action string) error {
	if _, err := f.tx.Exec(f.ctx, `INSERT INTO family_recovery_audit(child_id,action) VALUES($1,$2)`, f.actor, action); err != nil {
		return err
	}
	_, err := f.tx.Exec(f.ctx, `DELETE FROM family_recovery_audit WHERE child_id=$1 AND
		(created_at<clock_timestamp()-interval '365 days' OR id NOT IN
		(SELECT id FROM family_recovery_audit WHERE child_id=$1 ORDER BY id DESC LIMIT 100))`, f.actor)
	return err
}

func (s *UserServer) recoveryManage(f *familySession, claims *auth.Claims, op string, raw []byte) (any, error) {
	if claims.Type != auth.TokenAccess || claims.DeviceID == uuid.Nil {
		return nil, learnerAuthDenied()
	}
	var live bool
	if err := f.tx.QueryRow(f.ctx, `SELECT EXISTS(SELECT 1 FROM refresh_tokens
		WHERE user_id=$1 AND device_id=$2 AND revoked_at IS NULL AND expires_at>clock_timestamp())`,
		f.actor, claims.DeviceID).Scan(&live); err != nil {
		return nil, err
	}
	if !live {
		return nil, learnerAuthDenied()
	}
	var p struct {
		Current string `json:"current_password"`
	}
	if op == "recovery.status" {
		if err := familyDecode(raw, &struct{}{}); err != nil {
			return nil, err
		}
		var remaining int
		var generated *time.Time
		err := f.tx.QueryRow(f.ctx, `SELECT c.recovery_generated_at,
			(SELECT count(*) FROM family_recovery_codes r WHERE r.child_id=c.child_id)
			FROM family_learner_credentials c WHERE c.child_id=$1 AND c.tenant_id=$2`, f.actor, f.tenant).Scan(&generated, &remaining)
		if errors.Is(err, pgx.ErrNoRows) {
			return map[string]any{"available": false, "remaining": 0, "generated_at": nil, "regenerate_required": false}, nil
		}
		return map[string]any{"available": remaining > 0, "remaining": remaining, "generated_at": generated, "regenerate_required": remaining == 0}, err
	}
	if err := familyDecode(raw, &p); err != nil {
		return nil, err
	}
	if !learnerPassword(p.Current) {
		return nil, learnerAuthDenied()
	}
	var salt, hash []byte
	var locked, recent bool
	err := f.tx.QueryRow(f.ctx, `SELECT password_salt,password_hash,
		COALESCE(recovery_locked_until>clock_timestamp(),false),
		COALESCE(recovery_generated_at>clock_timestamp()-interval '60 seconds',false)
		FROM family_learner_credentials WHERE child_id=$1 AND tenant_id=$2 FOR UPDATE`, f.actor, f.tenant).
		Scan(&salt, &hash, &locked, &recent)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, learnerAuthDenied()
	}
	if err != nil {
		return nil, err
	}
	if locked {
		return nil, learnerAuthDenied()
	}
	got, err := learnerDerive(f.ctx, p.Current, salt)
	if err != nil {
		return nil, err
	}
	if subtle.ConstantTimeCompare(got, hash) != 1 {
		// Commit denial counters even though the outer Family call returns an error.
		if err := recoveryFailure(f.ctx, f.tx, f.actor); err != nil {
			return nil, err
		}
		return nil, learnerAuthDenied()
	}
	if recent && op == "recovery.generate" {
		return nil, status.Error(codes.ResourceExhausted, "LEARNER_RECOVERY_GENERATION_COOLDOWN")
	}
	if _, err := f.tx.Exec(f.ctx, `DELETE FROM family_recovery_codes WHERE child_id=$1`, f.actor); err != nil {
		return nil, err
	}
	if op == "recovery.revoke" {
		if err := recoveryAudit(f, "revoked"); err != nil {
			return nil, err
		}
		return map[string]any{"remaining": 0, "available": false, "regenerate_required": true}, nil
	}
	result := make([]string, 0, recoveryBatchSize)
	for i := 0; i < recoveryBatchSize; i++ {
		secret := make([]byte, 32)
		if _, err := rand.Read(secret); err != nil {
			return nil, err
		}
		code := base64.RawURLEncoding.EncodeToString(secret)
		digest, _ := recoveryHash(code)
		if _, err := f.tx.Exec(f.ctx, `INSERT INTO family_recovery_codes(child_id,code_hash) VALUES($1,$2)`, f.actor, digest); err != nil {
			return nil, err
		}
		result = append(result, code)
	}
	var generated time.Time
	if err := f.tx.QueryRow(f.ctx, `UPDATE family_learner_credentials SET recovery_generated_at=clock_timestamp(),
		recovery_failed_attempts=0,recovery_locked_until=NULL WHERE child_id=$1 RETURNING recovery_generated_at`, f.actor).Scan(&generated); err != nil {
		return nil, err
	}
	if err := recoveryAudit(f, "generated"); err != nil {
		return nil, err
	}
	return map[string]any{"codes": result, "available": true, "remaining": recoveryBatchSize, "generated_at": generated, "regenerate_required": false}, nil
}

func recoveryFailure(ctx context.Context, tx pgx.Tx, child uuid.UUID) error {
	_, err := tx.Exec(ctx, `UPDATE family_learner_credentials SET
		recovery_failed_attempts=LEAST(5,CASE WHEN recovery_locked_until<=clock_timestamp()
			THEN 1 ELSE recovery_failed_attempts+1 END),
		recovery_locked_until=CASE WHEN (CASE WHEN recovery_locked_until<=clock_timestamp()
			THEN 1 ELSE recovery_failed_attempts+1 END)>=5
			THEN clock_timestamp()+interval '15 minutes' ELSE NULL END WHERE child_id=$1`, child)
	if err != nil {
		return err
	}
	if err := recoveryAudit(&familySession{ctx: ctx, tx: tx, actor: child}, "failed"); err != nil {
		return err
	}
	if err := tx.Commit(ctx); err != nil {
		return status.Error(codes.Internal, "recovery unavailable")
	}
	return nil
}

func (s *UserServer) recoverLearner(ctx context.Context, raw []byte) (*userv1.FamilyResponse, error) {
	var p struct {
		Username string `json:"username"`
		Code     string `json:"code"`
		Password string `json:"new_password"`
		DeviceID string `json:"device_id"`
	}
	if err := familyDecode(raw, &p); err != nil {
		return nil, err
	}
	username, validName := learnerUsername(p.Username)
	device, deviceErr := uuid.Parse(p.DeviceID)
	digest, _ := recoveryHash(p.Code)
	if !validName || !learnerPassword(p.Password) || deviceErr != nil || device == uuid.Nil || device.String() != p.DeviceID {
		return nil, recoveryDenied()
	}
	// All well-formed attempts pay the same password KDF cost, including unknown handles.
	salt, hash, err := learnerNewPassword(ctx, p.Password)
	if err != nil {
		return nil, err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Error(codes.Internal, "recovery unavailable")
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, familyLockSQL); err != nil {
		return nil, status.Error(codes.Internal, "recovery unavailable")
	}
	var child uuid.UUID
	var tenant string
	var locked bool
	err = tx.QueryRow(ctx, `SELECT c.child_id,c.tenant_id,COALESCE(c.recovery_locked_until>clock_timestamp(),false)
		FROM family_learner_credentials c JOIN users u ON u.id=c.child_id
		JOIN family_managed_children m ON m.child_id=c.child_id AND m.tenant_id=c.tenant_id AND m.creator_id=c.creator_id
		WHERE c.username=$1 AND u.deleted_at IS NULL AND m.claimed_at IS NOT NULL FOR UPDATE OF c`, username).
		Scan(&child, &tenant, &locked)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, recoveryDenied()
	}
	if err != nil {
		return nil, status.Error(codes.Internal, "recovery unavailable")
	}
	if locked {
		return nil, recoveryDenied()
	}
	// DELETE RETURNING is the one-time atomic consume; any later failure rolls it back.
	var consumed []byte
	err = tx.QueryRow(ctx, `DELETE FROM family_recovery_codes WHERE child_id=$1 AND code_hash=$2 RETURNING code_hash`, child, digest).Scan(&consumed)
	if errors.Is(err, pgx.ErrNoRows) {
		if err := recoveryFailure(ctx, tx, child); err != nil {
			return nil, status.Error(codes.Internal, "recovery unavailable")
		}
		return nil, recoveryDenied()
	}
	if err != nil {
		return nil, status.Error(codes.Internal, "recovery unavailable")
	}
	revokedBefore := time.Now().Unix()
	for _, statement := range []struct {
		sql  string
		args []any
	}{
		{`DELETE FROM family_recovery_codes WHERE child_id=$1`, []any{child}},
		{`UPDATE family_learner_credentials SET password_salt=$2,password_hash=$3,
			failed_attempts=0,locked_until=NULL,recovery_failed_attempts=0,recovery_locked_until=NULL,
			recovery_revoked_before=$4,updated_at=clock_timestamp() WHERE child_id=$1`, []any{child, salt, hash, revokedBefore}},
	} {
		if _, err := tx.Exec(ctx, statement.sql, statement.args...); err != nil {
			return nil, status.Error(codes.Internal, "recovery unavailable")
		}
	}
	q := sqlcdb.New(tx)
	if err := q.RevokeRefreshTokensByUser(ctx, child); err != nil {
		return nil, status.Error(codes.Internal, "recovery unavailable")
	}
	f := &familySession{ctx: ctx, tx: tx, actor: child, tenant: tenant}
	if err := recoveryAudit(f, "recovered"); err != nil {
		return nil, status.Error(codes.Internal, "recovery unavailable")
	}
	user, err := q.GetUserByID(ctx, child)
	if err != nil {
		return nil, status.Error(codes.Internal, "recovery unavailable")
	}
	// Existing access JWTs contain second-resolution iat and no session ID.
	// Mint the replacement strictly after the cutoff, even on the same device.
	timer := time.NewTimer(time.Until(time.Unix(revokedBefore+1, 0)))
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return nil, status.FromContextError(ctx.Err()).Err()
	case <-timer.C:
	}
	login, err := s.issueTokenPair(ctx, q, user, device)
	if err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Error(codes.Internal, "recovery unavailable")
	}
	return learnerLoginJSON(login)
}

func (s *UserServer) recoverySession(f *familySession, claims *auth.Claims) error {
	var revokedBefore int64
	err := f.tx.QueryRow(f.ctx, `SELECT recovery_revoked_before FROM family_learner_credentials WHERE child_id=$1`, f.actor).Scan(&revokedBefore)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && revokedBefore == 0) {
		return nil
	}
	if err != nil {
		return err
	}
	if claims.Type != auth.TokenAccess || claims.DeviceID == uuid.Nil {
		return learnerAuthDenied()
	}
	// Reverify the original bearer before reading iat. Never trust a body,
	// forwarded timestamp or an internal token synthesized without device proof.
	md, _ := metadata.FromIncomingContext(f.ctx)
	values := md.Get("authorization")
	if len(values) != 1 || !strings.HasPrefix(values[0], "Bearer ") {
		return learnerAuthDenied()
	}
	token := strings.TrimPrefix(values[0], "Bearer ")
	verified, err := s.authMgr.ParseServer(token)
	if err != nil || verified.Type != auth.TokenAccess || verified.UserID != claims.UserID || verified.DeviceID != claims.DeviceID {
		return learnerAuthDenied()
	}
	var registered jwt.RegisteredClaims
	if _, _, err := jwt.NewParser().ParseUnverified(token, &registered); err != nil ||
		registered.IssuedAt == nil || registered.IssuedAt.Unix() <= revokedBefore {
		return learnerAuthDenied()
	}
	var live bool
	err = f.tx.QueryRow(f.ctx, `SELECT EXISTS(SELECT 1 FROM refresh_tokens r
		WHERE r.user_id=$1 AND r.device_id=$2
		AND r.revoked_at IS NULL AND r.expires_at>clock_timestamp())`, f.actor, claims.DeviceID).Scan(&live)
	if err == nil && !live {
		return learnerAuthDenied()
	}
	return err
}

func (s *UserServer) checkRecoveryAccess(ctx context.Context) error {
	claims, ok := auth.ClaimsFromContext(ctx)
	if !ok || claims.UserID == uuid.Nil {
		return nil
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return status.Error(codes.Internal, "session unavailable")
	}
	defer tx.Rollback(ctx)
	f := &familySession{ctx: ctx, tx: tx, actor: claims.UserID}
	if err := s.recoverySession(f, claims); err != nil {
		if _, ok := status.FromError(err); ok {
			return err
		}
		return status.Error(codes.Internal, "session unavailable")
	}
	if err := tx.Commit(ctx); err != nil {
		return status.Error(codes.Internal, "session unavailable")
	}
	return nil
}
