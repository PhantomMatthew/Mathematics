package server

import (
	"context"
	"encoding/json"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

func validateCoordinationBackup(uid uuid.UUID, items []json.RawMessage) error {
	if len(items) > 20000 {
		return notebookInvalid("too many coordination audit entries")
	}
	seen := map[string]bool{}
	for _, raw := range items {
		var snapshot struct {
			ID      string          `json:"id"`
			UserID  string          `json:"user_id"`
			Kind    string          `json:"kind"`
			Payload json.RawMessage `json:"payload"`
		}
		if len(raw) > 524288 || json.Unmarshal(raw, &snapshot) != nil || snapshot.UserID != uid.String() || !notebookBackupObject(snapshot.Payload) {
			return notebookInvalid("invalid owner coordination audit")
		}
		if _, err := priorityUUID(snapshot.ID); err != nil {
			return err
		}
		if seen[snapshot.ID] {
			return notebookInvalid("duplicate coordination audit")
		}
		seen[snapshot.ID] = true
		switch snapshot.Kind {
		case "proposal", "companion", "share", "teacher_feedback", "teacher_dispute":
		default:
			return notebookInvalid("invalid coordination audit kind")
		}
		var value any
		if json.Unmarshal(snapshot.Payload, &value) != nil {
			return notebookInvalid("invalid audit payload")
		}
		if err := priorityBackupImages(uid, value); err != nil {
			return err
		}
	}
	return nil
}

func restoreCoordinationAudit(ctx context.Context, tx pgx.Tx, uid uuid.UUID, items []json.RawMessage) error {
	if err := validateCoordinationBackup(uid, items); err != nil {
		return err
	}
	ids := []uuid.UUID{}
	for _, raw := range items {
		var entry struct {
			ID uuid.UUID `json:"id"`
		}
		_ = json.Unmarshal(raw, &entry)
		ids = append(ids, entry.ID)
	}
	var count int
	if err := tx.QueryRow(ctx, `SELECT (SELECT count(*) FROM learning_coordination_archives WHERE user_id=$1)
		+(SELECT count(*) FROM unnest($2::uuid[]) incoming(id) WHERE NOT EXISTS(
			SELECT 1 FROM learning_coordination_archives a WHERE a.user_id=$1 AND a.id=incoming.id))`, uid, ids).Scan(&count); err != nil {
		return err
	}
	if count > 20000 {
		return notebookInvalid("coordination archive quota reached")
	}
	for _, raw := range items {
		var entry struct {
			ID string `json:"id"`
		}
		_ = json.Unmarshal(raw, &entry)
		var snapshot map[string]any
		if err := json.Unmarshal(raw, &snapshot); err != nil {
			return err
		}
		snapshot["actor_authenticated"] = false
		snapshot["restored_from_backup"] = true
		if payload, ok := snapshot["payload"].(map[string]any); ok {
			if _, present := payload["original_source"]; !present {
				payload["original_source"] = payload["source"]
			}
			payload["source"] = "backup_unverified"
			payload["verified"] = false
		}
		raw = notebookValue(snapshot)
		tag, err := tx.Exec(ctx, `INSERT INTO learning_coordination_archives(user_id,id,snapshot) VALUES($1,$2,$3)
			ON CONFLICT(user_id,id) DO UPDATE SET snapshot=learning_coordination_archives.snapshot
			WHERE learning_coordination_archives.snapshot=excluded.snapshot`, uid, entry.ID, raw)
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 {
			return notebookBackupConflict()
		}
	}
	return nil
}
