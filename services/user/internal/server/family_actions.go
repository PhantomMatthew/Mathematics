package server

import (
	"encoding/hex"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

type familyAction struct {
	ID             string    `json:"id"`
	ActorID        string    `json:"actor_id"`
	ActorName      string    `json:"actor_name"`
	ChildID        string    `json:"child_id"`
	RelationshipID string    `json:"relationship_id"`
	Action         string    `json:"action"`
	Status         string    `json:"status"`
	Attempt        int       `json:"attempt"`
	ResourceID     string    `json:"resource_id,omitempty"`
	CreatedAt      time.Time `json:"created_at"`
	UpdatedAt      time.Time `json:"updated_at"`
	hash           string
	tenant         string
}

const familyActionSelect = `SELECT a.id::text,a.actor_id::text,COALESCE(p.display_name,''),a.child_id::text,a.relationship_id::text,
	a.action,a.status,COALESCE(a.resource_id::text,''),a.created_at,a.updated_at,a.payload_hash,a.tenant_id,a.attempt FROM family_actions a
	LEFT JOIN family_profiles p ON p.tenant_id=a.tenant_id AND p.user_id=a.actor_id `

func scanFamilyAction(row pgx.Row) (familyAction, error) {
	var a familyAction
	err := row.Scan(&a.ID, &a.ActorID, &a.ActorName, &a.ChildID, &a.RelationshipID, &a.Action, &a.Status,
		&a.ResourceID, &a.CreatedAt, &a.UpdatedAt, &a.hash, &a.tenant, &a.Attempt)
	return a, err
}

func (f *familySession) authorizeAction(child, action string) (string, error) {
	if err := f.parent(f.actor.String()); err != nil {
		return "", err
	}
	if err := f.active(child); err != nil {
		return "", err
	}
	var id string
	err := f.tx.QueryRow(f.ctx, `SELECT id::text FROM family_relationships WHERE tenant_id=$1 AND parent_id=$2 AND child_id=$3 AND status='active' AND $4=ANY(granted_scopes)`,
		f.tenant, f.actor, child, action).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", familyDenied()
	}
	return id, err
}

func (f *familySession) action(op string, raw []byte) (any, error) {
	switch op {
	case "action.begin":
		var p struct {
			ID         string `json:"id"`
			ChildID    string `json:"child_id"`
			Action     string `json:"action"`
			ResourceID string `json:"resource_id"`
			Hash       string `json:"payload_hash"`
		}
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		hashBytes, err := hex.DecodeString(p.Hash)
		if !familyID(p.ID) || !familyID(p.ChildID) || p.ResourceID != "" && !familyID(p.ResourceID) ||
			!sortContains(familyScopes, p.Action) || err != nil || len(hashBytes) != 32 || hex.EncodeToString(hashBytes) != p.Hash {
			return nil, familyInvalid("FAMILY_INVALID_ACTION")
		}
		relationship, err := f.authorizeAction(p.ChildID, p.Action)
		if err != nil {
			return nil, err
		}
		a, err := scanFamilyAction(f.tx.QueryRow(f.ctx, familyActionSelect+`WHERE a.id=$1`, p.ID))
		if err == nil {
			if a.tenant != f.tenant || a.ActorID != f.actor.String() || a.ChildID != p.ChildID || a.Action != p.Action || a.hash != p.Hash {
				return nil, familyConflict()
			}
			// A completion may bind the previously optional result resource.
			if p.ResourceID != "" && a.ResourceID != p.ResourceID {
				return nil, familyConflict()
			}
			if a.Status == "failed" {
				if _, err := f.tx.Exec(f.ctx, `UPDATE family_actions SET status='pending',attempt=attempt+1,relationship_id=$2,updated_at=clock_timestamp() WHERE id=$1`, p.ID, relationship); err != nil {
					return nil, err
				}
				return scanFamilyAction(f.tx.QueryRow(f.ctx, familyActionSelect+`WHERE a.id=$1`, p.ID))
			}
			return a, nil
		}
		if !errors.Is(err, pgx.ErrNoRows) {
			return nil, err
		}
		if _, err := f.tx.Exec(f.ctx, `INSERT INTO family_actions(id,tenant_id,actor_id,child_id,relationship_id,action,payload_hash,resource_id)
			VALUES($1,$2,$3,$4,$5,$6,$7,NULLIF($8,'')::uuid)`, p.ID, f.tenant, f.actor, p.ChildID, relationship, p.Action, p.Hash, p.ResourceID); err != nil {
			return nil, err
		}
		return scanFamilyAction(f.tx.QueryRow(f.ctx, familyActionSelect+`WHERE a.id=$1`, p.ID))
	case "action.finish":
		var p struct {
			ID         string `json:"id"`
			Status     string `json:"status"`
			ResourceID string `json:"resource_id"`
			Attempt    int    `json:"attempt"`
		}
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		if !familyID(p.ID) || p.Status != "succeeded" && p.Status != "failed" || p.ResourceID != "" && !familyID(p.ResourceID) || p.Attempt < 1 {
			return nil, familyInvalid("FAMILY_INVALID_ACTION_RESULT")
		}
		a, err := scanFamilyAction(f.tx.QueryRow(f.ctx, familyActionSelect+`WHERE a.id=$1 AND a.tenant_id=$2 AND a.actor_id=$3`, p.ID, f.tenant, f.actor))
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, familyDenied()
		}
		if err != nil {
			return nil, err
		}
		if a.Attempt != p.Attempt {
			return nil, familyConflict()
		}
		if a.ResourceID != "" && p.ResourceID != "" && p.ResourceID != a.ResourceID {
			return nil, familyConflict()
		}
		if a.Status != "pending" {
			if a.Status != p.Status || p.ResourceID != "" && a.ResourceID != p.ResourceID {
				return nil, familyConflict()
			}
			return a, nil
		}
		if _, err := f.tx.Exec(f.ctx, `UPDATE family_actions SET status=$2,resource_id=COALESCE(resource_id,NULLIF($3,'')::uuid),updated_at=clock_timestamp() WHERE id=$1`, p.ID, p.Status, p.ResourceID); err != nil {
			return nil, err
		}
		if _, err := f.tx.Exec(f.ctx, `INSERT INTO family_action_attempts(action_id,attempt,status,resource_id)
			SELECT id,attempt,status,resource_id FROM family_actions WHERE id=$1`, p.ID); err != nil {
			return nil, err
		}
		return scanFamilyAction(f.tx.QueryRow(f.ctx, familyActionSelect+`WHERE a.id=$1`, p.ID))
	case "action.list":
		var p struct {
			familyPage
			ChildID string `json:"child_id"`
		}
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		if err := p.validate(); err != nil {
			return nil, err
		}
		if p.ChildID != "" && !familyID(p.ChildID) {
			return nil, familyInvalid("FAMILY_INVALID_CHILD_ID")
		}
		rows, err := f.tx.Query(f.ctx, familyActionSelect+`WHERE a.tenant_id=$1 AND (a.actor_id=$2 OR a.child_id=$2)
			AND ($3='' OR a.child_id=NULLIF($3,'')::uuid) AND a.id>$4 ORDER BY a.id LIMIT $5`,
			f.tenant, f.actor, p.ChildID, p.Cursor, p.Limit+1)
		if err != nil {
			return nil, err
		}
		defer rows.Close()
		items := []familyAction{}
		for rows.Next() {
			a, err := scanFamilyAction(rows)
			if err != nil {
				return nil, err
			}
			items = append(items, a)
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
	return nil, familyInvalid("FAMILY_UNKNOWN_OPERATION")
}
