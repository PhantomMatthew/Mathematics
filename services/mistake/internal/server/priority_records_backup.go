package server

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func priorityBackupImages(uid uuid.UUID, value any) error {
	switch v := value.(type) {
	case map[string]any:
		for key, child := range v {
			if key == "images" || key == "note_images" {
				if child == nil {
					continue
				}
				array, ok := child.([]any)
				if !ok {
					return notebookInvalid("images must be arrays")
				}
				images := make([]string, len(array))
				for i, entry := range array {
					image, ok := entry.(string)
					if !ok {
						return notebookInvalid("images must contain storage references")
					}
					images[i] = image
				}
				if err := priorityImages(uid, images); err != nil {
					return err
				}
			} else if err := priorityBackupImages(uid, child); err != nil {
				return err
			}
		}
	case []any:
		for _, child := range v {
			if err := priorityBackupImages(uid, child); err != nil {
				return err
			}
		}
	}
	return nil
}

func (b notebookBackupManifest) validatePriority(uid uuid.UUID, mistakes map[string]bool) error {
	documents := map[string]priorityDocument{}
	papers := map[string]priorityPaper{}
	kps := map[int64]bool{}
	for _, kp := range b.KnowledgePoints {
		kps[kp.ID] = true
	}
	for _, d := range b.PriorityDocuments {
		if _, err := priorityUUID(d.ID); err != nil {
			return err
		}
		if d.UserID != uid.String() {
			return status.Error(codes.PermissionDenied, "foreign priority document")
		}
		if _, exists := documents[d.ID]; exists {
			return notebookInvalid("duplicate priority document")
		}
		if !notebookBackupObject(d.Payload) || d.CreatedAt.IsZero() || d.UpdatedAt.IsZero() {
			return notebookInvalid("invalid priority document")
		}
		var object map[string]any
		if json.Unmarshal(d.Payload, &object) != nil {
			return notebookInvalid("invalid priority document JSON")
		}
		payloadID, ok := object["id"].(string)
		parsedID, idErr := notebookUUID(payloadID)
		if !ok || idErr != nil || parsedID.String() != d.ID {
			return notebookInvalid("priority payload ID must match document ID")
		}
		if err := priorityBackupImages(uid, object); err != nil {
			return err
		}
		switch d.Kind {
		case "paper":
			var p priorityPaper
			if err := notebookDecode(d.Payload, &p); err != nil {
				return err
			}
			if err := p.priorityPaperInput.validate(uid); err != nil {
				return err
			}
			hash, err := hex.DecodeString(p.CreateHash)
			if err != nil || len(hash) != 32 {
				return notebookInvalid("missing paper creation fingerprint")
			}
			for _, q := range p.Questions {
				if q.MistakeID != "" && !mistakes[q.MistakeID] {
					return notebookInvalid("foreign paper mistake")
				}
			}
			papers[p.ID] = p
		case "work":
			var w priorityWork
			if err := notebookDecode(d.Payload, &w); err != nil {
				return err
			}
			if err := w.priorityWorkInput.validate(uid); err != nil {
				return err
			}
			if err := priorityValidateHistory(w, uid); err != nil {
				return err
			}
			if w.MistakeID != "" && !mistakes[w.MistakeID] {
				return notebookInvalid("foreign work mistake")
			}
		case "check":
			var check struct {
				MistakeID        string          `json:"mistake_id"`
				ProblemID        string          `json:"problem_id"`
				Kind             string          `json:"kind"`
				DelayDays        int             `json:"delay_days"`
				Problem          json.RawMessage `json:"problem"`
				ExpectedAnswer   string          `json:"expected_answer"`
				AvailableAt      time.Time       `json:"available_at"`
				CreatedAt        time.Time       `json:"created_at"`
				GenerationSetID  string          `json:"generation_set_id"`
				GenerationStatus string          `json:"generation_status"`
			}
			if json.Unmarshal(d.Payload, &check) != nil || !mistakes[check.MistakeID] ||
				(check.Kind != "transfer" && check.Kind != "delayed") || check.DelayDays < 0 || check.DelayDays > 365 ||
				!notebookBackupObject(check.Problem) || check.AvailableAt.IsZero() || check.CreatedAt.IsZero() {
				return notebookInvalid("invalid check schema or owned mistake reference")
			}
			if check.GenerationSetID != "" {
				if _, err := notebookUUID(check.GenerationSetID); err != nil {
					return err
				}
			}
			if check.ProblemID == "" {
				if (check.GenerationStatus != "pending" && check.GenerationStatus != "failed") || check.ExpectedAnswer != "" {
					return notebookInvalid("empty problem snapshots require a pending or failed generation")
				}
			} else {
				if _, err := notebookUUID(check.ProblemID); err != nil {
					return err
				}
				if check.GenerationStatus != "" && check.GenerationStatus != "ready" && check.GenerationStatus != "failed" {
					return notebookInvalid("ready problem snapshot has an invalid generation status")
				}
			}
		case "material":
			var material struct {
				KpID       int64     `json:"kp_id"`
				Provenance string    `json:"provenance"`
				Title      string    `json:"title"`
				CreatedAt  time.Time `json:"created_at"`
				UpdatedAt  time.Time `json:"updated_at"`
			}
			if json.Unmarshal(d.Payload, &material) != nil || !kps[material.KpID] ||
				material.Provenance != "personal_note" || material.Title == "" ||
				material.CreatedAt.IsZero() || material.UpdatedAt.IsZero() {
				return notebookInvalid("invalid material schema or catalog reference")
			}
		default:
			return notebookInvalid("unsupported priority document kind")
		}
		documents[d.ID] = d
	}
	for _, d := range b.PriorityDocuments {
		if d.Kind != "work" {
			continue
		}
		var w priorityWork
		_ = json.Unmarshal(d.Payload, &w)
		if w.PaperID == "" {
			continue
		}
		p, exists := papers[w.PaperID]
		if !exists {
			return notebookInvalid("missing work paper in backup")
		}
		found := false
		for _, q := range p.Questions {
			if q.ID == w.QuestionID && (w.MistakeID == "" || q.MistakeID == w.MistakeID) {
				found = true
			}
		}
		if !found {
			return notebookInvalid("invalid work question relationship")
		}
	}
	return nil
}

func notebookRestorePriority(ctx context.Context, tx pgx.Tx, uid uuid.UUID, b *notebookBackupManifest, subjects map[int16]int16, kps map[int64]int64) error {
	// Papers precede works regardless of UUID sort order.
	for _, kind := range []string{"paper", "work", "check", "material"} {
		for _, original := range b.PriorityDocuments {
			if original.Kind != kind {
				continue
			}
			d := original
			switch kind {
			case "paper":
				var p priorityPaper
				_ = json.Unmarshal(d.Payload, &p)
				subject, ok := subjects[p.SubjectID]
				if !ok {
					return notebookInvalid("missing paper subject metadata")
				}
				p.SubjectID = subject
				if err := priorityPaperReferences(ctx, tx, uid, p.priorityPaperInput, true); err != nil {
					return err
				}
				d.Payload = notebookValue(p)
			case "work":
				var w priorityWork
				_ = json.Unmarshal(d.Payload, &w)
				if err := priorityWorkReferences(ctx, tx, uid, w.priorityWorkInput, true); err != nil {
					return err
				}
			case "check":
				var check struct {
					MistakeID string `json:"mistake_id"`
				}
				_ = json.Unmarshal(d.Payload, &check)
				if err := notebookOwnMistake(ctx, tx, uid, check.MistakeID, true); err != nil {
					return err
				}
			case "material":
				var object map[string]json.RawMessage
				_ = json.Unmarshal(d.Payload, &object)
				var old int64
				_ = json.Unmarshal(object["kp_id"], &old)
				kp, ok := kps[old]
				if !ok {
					return notebookInvalid("missing material knowledge metadata")
				}
				var active bool
				if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM knowledge_points WHERE id=$1 AND NOT deprecated)`, kp).Scan(&active); err != nil {
					return err
				}
				if !active {
					return notebookInvalid("material knowledge point is unavailable")
				}
				object["kp_id"] = notebookValue(kp)
				d.Payload = notebookValue(object)
			}
			exists, err := notebookRestoreExisting(ctx, tx, "priority_learning_documents", "id", d.ID, d)
			if err != nil {
				return err
			}
			if exists {
				continue
			}
			if _, err := tx.Exec(ctx, `INSERT INTO priority_learning_documents(id,user_id,kind,payload,created_at,updated_at)
				VALUES($1,$2,$3,$4,$5,$6)`, d.ID, uid, d.Kind, d.Payload, d.CreatedAt, d.UpdatedAt); err != nil {
				return err
			}
		}
	}
	return nil
}
