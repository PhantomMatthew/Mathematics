package server

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// Called by the always-running report maintenance loop even when analytics and
// report subscriptions are disabled. This never generates background alerts.
func RunLearningSessionMaintenance(ctx context.Context, pool *pgxpool.Pool, now time.Time) error {
	cutoff := now.AddDate(0, 0, -7)
	for _, query := range []string{
		`DELETE FROM learning_session_commands WHERE request_id IN (
			SELECT request_id FROM learning_session_commands WHERE created_at<$1 ORDER BY created_at LIMIT 500)`,
		`DELETE FROM learning_sessions WHERE id IN (
			SELECT id FROM learning_sessions WHERE updated_at<$1 ORDER BY updated_at LIMIT 500)`,
	} {
		if _, err := pool.Exec(ctx, query, cutoff); err != nil {
			return err
		}
	}
	if _, err := pool.Exec(ctx, `DELETE FROM learning_session_ids WHERE id IN (
		SELECT i.id FROM learning_session_ids i WHERE i.expires_at<$1
		AND NOT EXISTS(SELECT 1 FROM learning_sessions s WHERE s.id=i.id)
		ORDER BY i.expires_at LIMIT 500)`, now); err != nil {
		return err
	}
	_, err := pool.Exec(ctx, `DELETE FROM learning_session_owners WHERE user_id IN (
		SELECT o.user_id FROM learning_session_owners o WHERE (o.last_alert_at IS NULL OR o.last_alert_at<$1)
		AND NOT EXISTS(SELECT 1 FROM learning_sessions s WHERE s.user_id=o.user_id)
		ORDER BY o.user_id LIMIT 500)`, cutoff)
	return err
}
