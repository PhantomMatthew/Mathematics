package server

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

const mnemonicRecallPolicy = "mnemonic-recall-v1"

type learningMnemonicRecall struct {
	ID              string    `json:"id"`
	DeviceID        string    `json:"device_id"`
	ConsentRevision int64     `json:"consent_revision"`
	ContentID       string    `json:"content_id"`
	Strategy        string    `json:"strategy"`
	DelayBucket     string    `json:"delay_bucket"`
	Result          string    `json:"result"`
	HintsUsed       bool      `json:"hints_used"`
	OccurredAt      time.Time `json:"occurred_at"`
}

func validMnemonicRecall(value learningMnemonicRecall) bool {
	if !validMnemonicStrategy(value.Strategy) || value.OccurredAt.IsZero() {
		return false
	}
	switch value.DelayBucket {
	case "same_day", "1_3_days", "4_7_days", "8_plus":
	default:
		return false
	}
	switch value.Result {
	case "remembered", "fuzzy", "forgot":
		return true
	default:
		return false
	}
}

func learningMnemonicRecalls(ctx context.Context, tx pgx.Tx, uid uuid.UUID, p analyticsPreferences, op string, payload []byte, now time.Time) ([]byte, error) {
	if _, err := tx.Exec(ctx, `DELETE FROM learning_mnemonic_recalls WHERE user_id=$1 AND recorded_at<$2`, uid, now.AddDate(0, 0, -90)); err != nil {
		return nil, err
	}
	if op == "learning.mnemonic.recall.summary" {
		if err := notebookDecode(payload, &struct{}{}); err != nil {
			return nil, err
		}
		if !p.MnemonicRecallsEnabled {
			return notebookValue(map[string]any{"enabled": false, "total": 0, "by_result": map[string]int{}, "by_delay_bucket": map[string]int{}, "by_strategy": map[string]int{}}), nil
		}
		rows, err := tx.Query(ctx, `SELECT result,delay_bucket,strategy,count(*) FROM learning_mnemonic_recalls
			WHERE user_id=$1 AND recorded_at>=$2 GROUP BY result,delay_bucket,strategy`, uid, now.AddDate(0, 0, -90))
		if err != nil {
			return nil, err
		}
		defer rows.Close()
		result := map[string]any{"enabled": true, "total": 0, "by_result": map[string]int{}, "by_delay_bucket": map[string]int{}, "by_strategy": map[string]int{}}
		for rows.Next() {
			var recallResult, delay, strategy string
			var count int
			if err := rows.Scan(&recallResult, &delay, &strategy, &count); err != nil {
				return nil, err
			}
			result["total"] = result["total"].(int) + count
			result["by_result"].(map[string]int)[recallResult] += count
			result["by_delay_bucket"].(map[string]int)[delay] += count
			result["by_strategy"].(map[string]int)[strategy] += count
		}
		return notebookValue(result), rows.Err()
	}
	var req learningMnemonicRecall
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	if !validMnemonicRecall(req) {
		return nil, notebookInvalid("invalid mnemonic recall")
	}
	if err := learningSessionDevice(ctx, uid, req.DeviceID); err != nil {
		return nil, err
	}
	device, _ := uuid.Parse(req.DeviceID)
	req.DeviceID = device.String()
	if !p.MnemonicRecallsEnabled || req.ConsentRevision != p.Revision {
		return nil, status.Error(codes.FailedPrecondition, "EVENT_CONSENT_CHANGED: discard pending recalls and reload preferences")
	}
	id, err := notebookUUID(req.ID)
	if err != nil {
		return nil, err
	}
	contentID, err := notebookUUID(req.ContentID)
	if err != nil {
		return nil, err
	}
	var authorized bool
	if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM knowledge_content_documents d JOIN users a ON a.id=d.author_id AND a.deleted_at IS NULL
		WHERE d.id=$1 AND d.kind='mnemonic' AND (d.author_id=$2 OR d.published_revision IS NOT NULL))`, contentID, uid).Scan(&authorized); err != nil {
		return nil, err
	}
	if !authorized {
		return nil, status.Error(codes.NotFound, "mnemonic content not found")
	}
	fingerprint := learningSessionFingerprint(struct {
		Recall   learningMnemonicRecall
		Revision int64
	}{req, p.Revision})
	var existing string
	err = tx.QueryRow(ctx, `SELECT fingerprint FROM learning_mnemonic_recalls WHERE user_id=$1 AND id=$2`, uid, id).Scan(&existing)
	if err == nil {
		if existing != fingerprint {
			return nil, status.Error(codes.AlreadyExists, "recall UUID reused with different content")
		}
		return notebookValue(map[string]any{"accepted": false, "duplicate": true, "dropped": false, "consent_revision": p.Revision}), nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	var count int
	if err := tx.QueryRow(ctx, `SELECT count(*) FROM learning_mnemonic_recalls WHERE user_id=$1`, uid).Scan(&count); err != nil {
		return nil, err
	}
	if req.OccurredAt.Before(now.Add(-24*time.Hour)) || count >= 1000 {
		return notebookValue(map[string]any{"accepted": false, "duplicate": false, "dropped": true, "consent_revision": p.Revision}), nil
	}
	if _, err := tx.Exec(ctx, `INSERT INTO learning_mnemonic_recalls
		(user_id,id,device_id,consent_revision,content_id,strategy,delay_bucket,result,hints_used,occurred_at,recorded_at,fingerprint)
		VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)`, uid, id, req.DeviceID, p.Revision, contentID, req.Strategy,
		req.DelayBucket, req.Result, req.HintsUsed, req.OccurredAt.UTC(), now, fingerprint); err != nil {
		return nil, err
	}
	return notebookValue(map[string]any{"accepted": true, "duplicate": false, "dropped": false, "consent_revision": p.Revision, "server_time": now}), nil
}
