package server

import (
	"errors"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

type familyDispute struct {
	ID             string    `json:"id"`
	RelationshipID string    `json:"relationship_id"`
	ReporterID     string    `json:"reporter_id"`
	ParentID       string    `json:"parent_id"`
	ChildID        string    `json:"child_id"`
	Reason         string    `json:"reason"`
	CreatedAt      time.Time `json:"created_at"`
}

const familyDisputeSelect = `SELECT id::text,relationship_id::text,reporter_id::text,parent_id::text,child_id::text,reason,created_at FROM family_disputes `

func scanFamilyDispute(row pgx.Row) (familyDispute, error) {
	var d familyDispute
	err := row.Scan(&d.ID, &d.RelationshipID, &d.ReporterID, &d.ParentID, &d.ChildID, &d.Reason, &d.CreatedAt)
	return d, err
}

func (f *familySession) noDispute(parent, child string) error {
	var found bool
	err := f.tx.QueryRow(f.ctx, `SELECT EXISTS(SELECT 1 FROM family_disputes
		WHERE tenant_id=$1 AND parent_id=$2 AND child_id=$3 AND NOT new_consent_allowed)`, f.tenant, parent, child).Scan(&found)
	if err != nil {
		return err
	}
	if found {
		return familyDenied()
	}
	return nil
}

func (f *familySession) dispute(op string, raw []byte) (any, error) {
	if op == "dispute.list" {
		var p familyPage
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		if err := p.validate(); err != nil {
			return nil, err
		}
		rows, err := f.tx.Query(f.ctx, familyDisputeSelect+`WHERE tenant_id=$1 AND (parent_id=$2 OR child_id=$2) AND id>$3 ORDER BY id LIMIT $4`, f.tenant, f.actor, p.Cursor, p.Limit+1)
		if err != nil {
			return nil, err
		}
		defer rows.Close()
		items := []familyDispute{}
		for rows.Next() {
			d, err := scanFamilyDispute(rows)
			if err != nil {
				return nil, err
			}
			items = append(items, d)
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
	var p struct {
		ID             string `json:"id"`
		RelationshipID string `json:"relationship_id"`
		Reason         string `json:"reason"`
	}
	if err := familyDecode(raw, &p); err != nil {
		return nil, err
	}
	if !familyID(p.ID) || !familyID(p.RelationshipID) || !utf8.ValidString(p.Reason) || strings.TrimSpace(p.Reason) == "" || utf8.RuneCountInString(p.Reason) > 2000 {
		return nil, familyInvalid("FAMILY_INVALID_DISPUTE")
	}
	r, err := f.relationship(p.RelationshipID)
	if err != nil {
		return nil, err
	}
	existing, err := scanFamilyDispute(f.tx.QueryRow(f.ctx, familyDisputeSelect+`WHERE id=$1`, p.ID))
	if err == nil {
		var tenant string
		if err := f.tx.QueryRow(f.ctx, `SELECT tenant_id FROM family_disputes WHERE id=$1`, p.ID).Scan(&tenant); err != nil {
			return nil, err
		}
		if tenant != f.tenant || existing.RelationshipID != p.RelationshipID || existing.ReporterID != f.actor.String() || existing.Reason != p.Reason {
			return nil, familyConflict()
		}
		return existing, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	if _, err := f.tx.Exec(f.ctx, `INSERT INTO family_disputes(id,tenant_id,relationship_id,reporter_id,parent_id,child_id,reason)
		VALUES($1,$2,$3,$4,$5,$6,$7)`, p.ID, f.tenant, p.RelationshipID, f.actor, r.ParentID, r.ChildID, p.Reason); err != nil {
		return nil, err
	}
	if _, err := f.tx.Exec(f.ctx, `UPDATE family_relationships SET status='revoked',updated_at=clock_timestamp() WHERE id=$1`, r.ID); err != nil {
		return nil, err
	}
	if err := f.revokeHandoffs(r.ChildID); err != nil {
		return nil, err
	}
	// Pending invitations are bearer codes with no prospective child identity;
	// revoke this parent's outstanding codes rather than allow a consent bypass.
	if _, err := f.tx.Exec(f.ctx, `UPDATE family_invitations SET status='revoked' WHERE tenant_id=$1 AND parent_id=$2 AND status='pending'`, f.tenant, r.ParentID); err != nil {
		return nil, err
	}
	return scanFamilyDispute(f.tx.QueryRow(f.ctx, familyDisputeSelect+`WHERE id=$1`, p.ID))
}
