package server

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type familyInvitation struct {
	ID           string    `json:"id"`
	Code         string    `json:"code,omitempty"`
	ParentName   string    `json:"parent_name"`
	Relationship string    `json:"relationship"`
	Scopes       []string  `json:"requested_scopes"`
	Verification string    `json:"verification"`
	Status       string    `json:"status"`
	ExpiresAt    time.Time `json:"expires_at"`
	CreatedAt    time.Time `json:"created_at"`
	parentID     string
}

const familyInvitationSelect = `SELECT i.id::text,i.parent_id::text,p.display_name,i.relationship,
	i.requested_scopes,i.status,i.expires_at,i.created_at FROM family_invitations i
	JOIN family_profiles p ON p.tenant_id=i.tenant_id AND p.user_id=i.parent_id
	JOIN users u ON u.id=i.parent_id `

func scanFamilyInvitation(row pgx.Row) (familyInvitation, error) {
	var i familyInvitation
	err := row.Scan(&i.ID, &i.parentID, &i.ParentName, &i.Relationship, &i.Scopes, &i.Status, &i.ExpiresAt, &i.CreatedAt)
	i.Verification = "self_declared"
	if i.Status == "pending" && !time.Now().Before(i.ExpiresAt) {
		i.Status = "expired"
	}
	return i, err
}

func familyCodeHash(code string) (string, error) {
	data, err := base64.RawURLEncoding.DecodeString(code)
	if err != nil || len(data) != 32 || base64.RawURLEncoding.EncodeToString(data) != code {
		return "", familyInvalid("FAMILY_INVALID_CODE")
	}
	sum := sha256.Sum256([]byte(code))
	return hex.EncodeToString(sum[:]), nil
}

func (f *familySession) invitation(op string, raw []byte) (any, error) {
	switch op {
	case "invitation.create":
		var p struct {
			Scopes       []string `json:"requested_scopes"`
			Relationship string   `json:"relationship"`
		}
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		scopes, err := familyValidateScopes(p.Scopes)
		if err != nil {
			return nil, err
		}
		if p.Relationship != "parent" && p.Relationship != "guardian" {
			return nil, familyInvalid("FAMILY_INVALID_RELATIONSHIP")
		}
		if err := f.parent(f.actor.String()); err != nil {
			return nil, err
		}
		var count int
		if err := f.tx.QueryRow(f.ctx, `SELECT count(*) FROM family_invitations WHERE tenant_id=$1 AND parent_id=$2 AND status='pending' AND expires_at>clock_timestamp()`, f.tenant, f.actor).Scan(&count); err != nil {
			return nil, err
		}
		if count >= 10 {
			return nil, status.Error(codes.ResourceExhausted, "FAMILY_INVITATION_LIMIT")
		}
		codeBytes := make([]byte, 32)
		if _, err := rand.Read(codeBytes); err != nil {
			return nil, err
		}
		code := base64.RawURLEncoding.EncodeToString(codeBytes)
		hash, _ := familyCodeHash(code)
		var id string
		if err := f.tx.QueryRow(f.ctx, `INSERT INTO family_invitations(tenant_id,parent_id,code_hash,relationship,requested_scopes)
			VALUES($1,$2,$3,$4,$5) RETURNING id::text`, f.tenant, f.actor, hash, p.Relationship, scopes).Scan(&id); err != nil {
			return nil, err
		}
		i, err := scanFamilyInvitation(f.tx.QueryRow(f.ctx, familyInvitationSelect+`WHERE i.id=$1`, id))
		i.Code = code
		return i, err
	case "invitation.list":
		var p familyPage
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		if err := p.validate(); err != nil {
			return nil, err
		}
		if err := f.parent(f.actor.String()); err != nil {
			return nil, err
		}
		rows, err := f.tx.Query(f.ctx, familyInvitationSelect+`WHERE i.tenant_id=$1 AND i.parent_id=$2 AND i.id>$3 ORDER BY i.id LIMIT $4`,
			f.tenant, f.actor, p.Cursor, p.Limit+1)
		if err != nil {
			return nil, err
		}
		defer rows.Close()
		items := []familyInvitation{}
		for rows.Next() {
			i, err := scanFamilyInvitation(rows)
			if err != nil {
				return nil, err
			}
			items = append(items, i)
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
	case "invitation.revoke":
		var p struct {
			ID string `json:"id"`
		}
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		if !familyID(p.ID) {
			return nil, familyInvalid("FAMILY_INVALID_ID")
		}
		if err := f.parent(f.actor.String()); err != nil {
			return nil, err
		}
		var state string
		err := f.tx.QueryRow(f.ctx, `SELECT status FROM family_invitations WHERE id=$1 AND tenant_id=$2 AND parent_id=$3`, p.ID, f.tenant, f.actor).Scan(&state)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, familyDenied()
		}
		if err != nil {
			return nil, err
		}
		if state == "accepted" {
			return nil, familyConflict()
		}
		_, err = f.tx.Exec(f.ctx, `UPDATE family_invitations SET status='revoked' WHERE id=$1`, p.ID)
		return map[string]string{"id": p.ID, "status": "revoked"}, err
	case "invitation.preview", "invitation.accept":
		var code string
		var scopes []string
		if op == "invitation.preview" {
			var p struct {
				Code string `json:"code"`
			}
			if err := familyDecode(raw, &p); err != nil {
				return nil, err
			}
			code = p.Code
		} else {
			var p struct {
				Code      string   `json:"code"`
				Scopes    []string `json:"granted_scopes"`
				Confirmed bool     `json:"confirmed"`
			}
			if err := familyDecode(raw, &p); err != nil {
				return nil, err
			}
			if !p.Confirmed {
				return nil, familyInvalid("FAMILY_CONFIRMATION_REQUIRED")
			}
			var err error
			scopes, err = familyValidateScopes(p.Scopes)
			if err != nil {
				return nil, err
			}
			code = p.Code
		}
		hash, err := familyCodeHash(code)
		if err != nil {
			return nil, err
		}
		i, err := scanFamilyInvitation(f.tx.QueryRow(f.ctx, familyInvitationSelect+
			`WHERE i.tenant_id=$1 AND i.code_hash=$2 AND i.status='pending' AND i.expires_at>clock_timestamp() AND p.enabled AND u.deleted_at IS NULL`, f.tenant, hash))
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, familyDenied()
		}
		if err != nil {
			return nil, err
		}
		if err := f.parent(i.parentID); err != nil {
			return nil, err
		}
		if op == "invitation.preview" {
			return map[string]any{"id": i.ID, "parent_name": i.ParentName, "relationship": i.Relationship,
				"requested_scopes": i.Scopes, "verification": i.Verification, "expires_at": i.ExpiresAt}, nil
		}
		if i.parentID == f.actor.String() {
			return nil, familyDenied()
		}
		// Phone-free managed learners cannot manufacture independent mutual consent.
		var managed bool
		if err := f.tx.QueryRow(f.ctx, `SELECT EXISTS(SELECT 1 FROM family_managed_children m JOIN users u ON u.id=m.child_id
			WHERE m.child_id=$1 AND m.claimed_at IS NULL AND u.phone IS NULL)`, f.actor).Scan(&managed); err != nil {
			return nil, err
		}
		if managed {
			return nil, familyDenied()
		}
		if err := f.noDispute(i.parentID, f.actor.String()); err != nil {
			return nil, err
		}
		for _, scope := range scopes {
			if !sortContains(i.Scopes, scope) {
				return nil, familyDenied()
			}
		}
		if err := f.capacity(i.parentID); err != nil {
			return nil, err
		}
		var cycle bool
		if err := f.tx.QueryRow(f.ctx, `WITH RECURSIVE descendants(id) AS (
			SELECT child_id FROM family_relationships WHERE tenant_id=$1 AND parent_id=$2 AND status='active'
			UNION SELECT r.child_id FROM family_relationships r JOIN descendants d ON r.parent_id=d.id
			WHERE r.tenant_id=$1 AND r.status='active')
			SELECT EXISTS(SELECT 1 FROM descendants WHERE id=$3)`, f.tenant, f.actor, i.parentID).Scan(&cycle); err != nil {
			return nil, err
		}
		if cycle {
			return nil, familyDenied()
		}
		var existing string
		err = f.tx.QueryRow(f.ctx, `SELECT status FROM family_relationships WHERE tenant_id=$1 AND parent_id=$2 AND child_id=$3`, f.tenant, i.parentID, f.actor).Scan(&existing)
		if err == nil && existing == "active" {
			return nil, familyConflict()
		}
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return nil, err
		}
		var id string
		err = f.tx.QueryRow(f.ctx, `INSERT INTO family_relationships(tenant_id,parent_id,child_id,relationship,managed_child,verification,granted_scopes)
			VALUES($1,$2,$3,$4,false,'mutual_confirmation',$5)
			ON CONFLICT(tenant_id,parent_id,child_id) DO UPDATE SET relationship=excluded.relationship,
			status='active',verification='mutual_confirmation',granted_scopes=excluded.granted_scopes,updated_at=clock_timestamp()
			RETURNING id::text`, f.tenant, i.parentID, f.actor, i.Relationship, scopes).Scan(&id)
		if err != nil {
			return nil, err
		}
		tag, err := f.tx.Exec(f.ctx, `UPDATE family_invitations SET status='accepted',accepted_by=$2 WHERE id=$1 AND status='pending' AND expires_at>clock_timestamp()`, i.ID, f.actor)
		if err != nil {
			return nil, err
		}
		if tag.RowsAffected() != 1 {
			return nil, familyConflict()
		}
		return f.relationship(id)
	}
	return nil, familyInvalid("FAMILY_UNKNOWN_OPERATION")
}
