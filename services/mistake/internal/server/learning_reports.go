package server

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"os"
	"strings"
	"time"
	_ "time/tzdata"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	notificationpolicy "github.com/phantommatthew/mathematics/services/notification/policy"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type learningReportSubscription struct {
	Weekly        bool       `json:"weekly"`
	Monthly       bool       `json:"monthly"`
	TimeZone      string     `json:"time_zone"`
	Revision      int64      `json:"revision"`
	WeeklyNext    *time.Time `json:"weekly_next,omitempty"`
	MonthlyNext   *time.Time `json:"monthly_next,omitempty"`
	RetentionDays int        `json:"retention_days"`
	OwnerOnly     bool       `json:"owner_only"`
	Channel       string     `json:"channel"`
}

func learningReportSubscriptionLoad(ctx context.Context, tx pgx.Tx, uid uuid.UUID) (learningReportSubscription, error) {
	sub := learningReportSubscription{TimeZone: "UTC", RetentionDays: 90, OwnerOnly: true, Channel: "in_app"}
	err := tx.QueryRow(ctx, `SELECT weekly,monthly,time_zone,revision,weekly_next,monthly_next FROM learning_report_subscriptions WHERE user_id=$1`, uid).
		Scan(&sub.Weekly, &sub.Monthly, &sub.TimeZone, &sub.Revision, &sub.WeeklyNext, &sub.MonthlyNext)
	if errors.Is(err, pgx.ErrNoRows) {
		err = nil
	}
	return sub, err
}

// End is exclusive. Calendar arithmetic deliberately does not use 7*24 hours or
// a rolling 30-day approximation of a month.
func learningReportWindow(now time.Time, loc *time.Location, period string) (start, end, next time.Time) {
	local := now.In(loc)
	end = time.Date(local.Year(), local.Month(), local.Day(), 0, 0, 0, 0, loc)
	if period == "monthly" {
		end = time.Date(local.Year(), local.Month(), 1, 0, 0, 0, 0, loc)
		return end.AddDate(0, -1, 0), end, end.AddDate(0, 1, 0)
	}
	offset := (int(end.Weekday()) + 6) % 7
	end = end.AddDate(0, 0, -offset)
	return end.AddDate(0, 0, -7), end, end.AddDate(0, 0, 7)
}

func learningReportOperation(ctx context.Context, tx pgx.Tx, uid uuid.UUID, enabled bool, op string, payload []byte, now time.Time) (json.RawMessage, error) {
	switch op {
	case "learning.report.subscription.get":
		if err := notebookDecode(payload, &struct{}{}); err != nil {
			return nil, err
		}
		sub, err := learningReportSubscriptionLoad(ctx, tx, uid)
		return notebookValue(sub), err
	case "learning.report.subscription.update":
		var req struct {
			Weekly           *bool  `json:"weekly"`
			Monthly          *bool  `json:"monthly"`
			TimeZone         string `json:"time_zone"`
			ExpectedRevision *int64 `json:"expected_revision"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if req.Weekly == nil || req.Monthly == nil || req.ExpectedRevision == nil || *req.ExpectedRevision < 0 ||
			len(req.TimeZone) == 0 || len(req.TimeZone) > 100 || strings.TrimSpace(req.TimeZone) != req.TimeZone || req.TimeZone == "Local" {
			return nil, notebookInvalid("weekly,monthly,IANA time_zone and nonnegative expected_revision required")
		}
		loc, err := time.LoadLocation(req.TimeZone)
		if err != nil {
			return nil, notebookInvalid("valid IANA time_zone required")
		}
		sub, err := learningReportSubscriptionLoad(ctx, tx, uid)
		if err != nil {
			return nil, err
		}
		if *req.ExpectedRevision != sub.Revision {
			return nil, analyticsRevisionConflict()
		}
		if (*req.Weekly || *req.Monthly) && !enabled {
			return nil, status.Error(codes.FailedPrecondition, "enable optional analytics before subscribing")
		}
		if sub.Weekly == *req.Weekly && sub.Monthly == *req.Monthly && sub.TimeZone == req.TimeZone {
			return notebookValue(sub), nil
		}
		if !enabled {
			// A disabled tombstone permits unsubscribing, never analysis.
			if _, err := tx.Exec(ctx, `INSERT INTO learning_analytics_preferences(user_id) VALUES($1) ON CONFLICT DO NOTHING`, uid); err != nil {
				return nil, err
			}
		}
		var weeklyNext, monthlyNext *time.Time
		if *req.Weekly {
			_, _, next := learningReportWindow(now, loc, "weekly")
			weeklyNext = &next
			if sub.Weekly && sub.TimeZone == req.TimeZone {
				weeklyNext = sub.WeeklyNext
			}
		}
		if *req.Monthly {
			_, _, next := learningReportWindow(now, loc, "monthly")
			monthlyNext = &next
			if sub.Monthly && sub.TimeZone == req.TimeZone {
				monthlyNext = sub.MonthlyNext
			}
		}
		_, err = tx.Exec(ctx, `INSERT INTO learning_report_subscriptions(user_id,weekly,monthly,time_zone,revision,weekly_next,monthly_next,updated_at)
			VALUES($1,$2,$3,$4,1,$5,$6,$7) ON CONFLICT(user_id) DO UPDATE SET weekly=$2,monthly=$3,time_zone=$4,
			revision=learning_report_subscriptions.revision+1,weekly_next=$5,monthly_next=$6,updated_at=$7`,
			uid, *req.Weekly, *req.Monthly, req.TimeZone, weeklyNext, monthlyNext, now)
		if err != nil {
			return nil, err
		}
		// Opt-out invalidates pending/visible reminders for that cadence.
		if _, err := tx.Exec(ctx, `DELETE FROM learning_report_notifications n USING learning_reports r
			WHERE n.report_id=r.id AND r.user_id=$1 AND ((r.period='weekly' AND NOT $2) OR (r.period='monthly' AND NOT $3))`,
			uid, *req.Weekly, *req.Monthly); err != nil {
			return nil, err
		}
		sub, err = learningReportSubscriptionLoad(ctx, tx, uid)
		return notebookValue(sub), err
	case "learning.report.list":
		var q notebookQuery
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
		if q.ID != "" || q.MistakeID != "" || q.Q != "" || q.SubjectID != 0 {
			return nil, notebookInvalid("report list accepts limit,cursor only")
		}
		if err := q.validate(false); err != nil {
			return nil, err
		}
		if q.Limit > 50 {
			return nil, notebookInvalid("report list limit must be at most 50")
		}
		if !enabled {
			return notebookValue(map[string]any{"items": []any{}, "next_cursor": ""}), nil
		}
		items, err := notebookRows(ctx, tx, `SELECT jsonb_build_object('id',r.id,'period',r.period,'time_zone',r.time_zone,
			'window_start',r.window_start,'window_end',r.window_end,'created_at',r.created_at,
			'notification',CASE WHEN n.delivered_at IS NOT NULL AND NOT n.dropped THEN jsonb_build_object(
				'kind','learning.report.ready','report_id',r.id,'channel','in_app','delivered_at',n.delivered_at) ELSE NULL END)
			FROM learning_reports r LEFT JOIN learning_report_notifications n ON n.report_id=r.id AND n.user_id=r.user_id
			WHERE r.user_id=$1 AND r.created_at >= $2 AND ($3='' OR r.id>NULLIF($3,'')::uuid) ORDER BY r.id LIMIT $4`,
			uid, now.AddDate(0, 0, -90), q.Cursor, q.Limit+1)
		if err != nil {
			return nil, err
		}
		next := ""
		if len(items) > q.Limit {
			var last struct {
				ID string `json:"id"`
			}
			_ = json.Unmarshal(items[q.Limit-1], &last)
			next, items = last.ID, items[:q.Limit]
		}
		if items == nil {
			items = []json.RawMessage{}
		}
		return notebookValue(map[string]any{"items": items, "next_cursor": next}), nil
	case "learning.report.get":
		var req struct {
			ID string `json:"id"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		id, err := notebookUUID(req.ID)
		if err != nil {
			return nil, err
		}
		if !enabled {
			return nil, pgx.ErrNoRows
		}
		var period, zone string
		var start, end, created time.Time
		err = tx.QueryRow(ctx, `SELECT period,time_zone,window_start,window_end,created_at FROM learning_reports
			WHERE id=$1 AND user_id=$2 AND created_at >= $3`, id, uid, now.AddDate(0, 0, -90)).Scan(&period, &zone, &start, &end, &created)
		if err != nil {
			return nil, err
		}
		result, err := learningReportPayload(ctx, tx, uid, start, end, zone, now)
		return notebookValue(map[string]any{"id": id, "period": period, "time_zone": zone, "window_start": start,
			"window_end": end, "created_at": created, "payload": result}), err
	default:
		return nil, notebookInvalid("unsupported analytics operation")
	}
}

func learningReportPayload(ctx context.Context, tx pgx.Tx, uid uuid.UUID, start, end time.Time, zone string, now time.Time) (analyticsResult, error) {
	loc, err := time.LoadLocation(zone)
	if err != nil {
		return analyticsResult{}, err
	}
	localStart, localEnd := start.In(loc), end.In(loc)
	// Noon UTC avoids DST-length days while counting calendar dates.
	days := int(time.Date(localEnd.Year(), localEnd.Month(), localEnd.Day(), 12, 0, 0, 0, time.UTC).
		Sub(time.Date(localStart.Year(), localStart.Month(), localStart.Day(), 12, 0, 0, 0, time.UTC)).Hours() / 24)
	result, err := analyticsBuild(ctx, tx, uid, start, end, now, days)
	result.Uncertainties = append(result.Uncertainties,
		"Report evidence is revalidated on read; deleted or unauthorized sources disappear. Historical comparisons are unknown, not fabricated improvement.",
		"Only evidence-backed review/task-budget actions are offered; no rest or task-switch reminder is inferred from unobserved time or focus.")
	return result, err
}

// StartLearningReports runs within the mistake service lifetime; there is no
// historical replay on subscribe. Every sweep and every per-user transaction is bounded.
func StartLearningReports(ctx context.Context, pool *pgxpool.Pool) <-chan struct{} {
	done := make(chan struct{})
	interval := 5 * time.Minute
	if raw := os.Getenv("LEARNING_REPORT_INTERVAL"); raw != "" {
		if value, err := time.ParseDuration(raw); err == nil && value >= time.Second && value <= 24*time.Hour {
			interval = value
		}
	}
	go func() {
		defer close(done)
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			if ctx.Err() != nil {
				return
			}
			runCtx, cancel := context.WithTimeout(ctx, 45*time.Second)
			if err := RunLearningReports(runCtx, pool, time.Now().UTC()); err != nil && ctx.Err() == nil {
				log.Printf("learning reports: %v", err)
			}
			cancel()
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
		}
	}()
	return done
}

func RunLearningReports(ctx context.Context, pool *pgxpool.Pool, now time.Time) error {
	if err := RunLearningAIMaintenance(ctx, pool, now); err != nil {
		return err
	}
	if err := RunLearningSessionMaintenance(ctx, pool, now); err != nil {
		return err
	}
	if _, err := pool.Exec(ctx, `DELETE FROM learning_semantic_events WHERE (user_id,id) IN
		(SELECT user_id,id FROM learning_semantic_events WHERE recorded_at < $1 ORDER BY recorded_at LIMIT 1000)`,
		now.AddDate(0, 0, -90)); err != nil {
		return err
	}
	if _, err := pool.Exec(ctx, `DELETE FROM learning_mnemonic_recalls WHERE (user_id,id) IN
		(SELECT user_id,id FROM learning_mnemonic_recalls WHERE recorded_at < $1 ORDER BY recorded_at LIMIT 1000)`,
		now.AddDate(0, 0, -90)); err != nil {
		return err
	}
	rows, err := pool.Query(ctx, `SELECT s.user_id FROM learning_report_subscriptions s
		JOIN learning_analytics_preferences p ON p.user_id=s.user_id AND p.enabled
		JOIN users u ON u.id=s.user_id AND u.deleted_at IS NULL
		WHERE (s.weekly AND s.weekly_next <= $1) OR (s.monthly AND s.monthly_next <= $1)
		ORDER BY LEAST(s.weekly_next,s.monthly_next),s.user_id LIMIT 50`, now)
	if err != nil {
		return err
	}
	ids := []uuid.UUID{}
	for rows.Next() {
		var id uuid.UUID
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return err
		}
		ids = append(ids, id)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	for _, uid := range ids {
		if err := learningReportGenerate(ctx, pool, uid, now); err != nil {
			return err
		}
	}
	if err := learningReportDeliver(ctx, pool, now); err != nil {
		return err
	}
	cutoff := now.AddDate(0, 0, -90)
	// Separate bounded deletes permit FK cascades without retaining expired notifications.
	if _, err := pool.Exec(ctx, `DELETE FROM learning_reports WHERE id IN (SELECT id FROM learning_reports WHERE created_at<$1 ORDER BY created_at,id LIMIT 500)`, cutoff); err != nil {
		return err
	}
	_, err = pool.Exec(ctx, `DELETE FROM learning_analytics_feedback WHERE id IN (
		SELECT id FROM learning_analytics_feedback WHERE created_at<$1 ORDER BY created_at,id LIMIT 500)`, cutoff)
	return err
}

func learningReportLock(ctx context.Context, pool *pgxpool.Pool, uid uuid.UUID) (pgx.Tx, bool, error) {
	tx, err := pool.Begin(ctx)
	if err != nil {
		return nil, false, err
	}
	var locked bool
	if err := tx.QueryRow(ctx, `SELECT pg_try_advisory_xact_lock(hashtextextended($1,34))`, uid.String()).Scan(&locked); err != nil {
		tx.Rollback(ctx)
		return nil, false, err
	}
	if !locked {
		tx.Rollback(ctx)
		return nil, false, nil
	}
	var active bool
	err = tx.QueryRow(ctx, `SELECT true FROM users WHERE id=$1 AND deleted_at IS NULL FOR SHARE`, uid).Scan(&active)
	if errors.Is(err, pgx.ErrNoRows) {
		tx.Rollback(ctx)
		return nil, false, nil
	}
	if err != nil {
		tx.Rollback(ctx)
		return nil, false, err
	}
	return tx, true, nil
}

func learningReportGenerate(ctx context.Context, pool *pgxpool.Pool, uid uuid.UUID, now time.Time) error {
	tx, locked, err := learningReportLock(ctx, pool, uid)
	if err != nil || !locked {
		return err
	}
	defer tx.Rollback(ctx)
	p, err := analyticsLoadPreferences(ctx, tx, uid)
	if err != nil || !p.Enabled {
		return err
	}
	sub, err := learningReportSubscriptionLoad(ctx, tx, uid)
	if err != nil {
		return err
	}
	loc, err := time.LoadLocation(sub.TimeZone)
	if err != nil {
		return err
	}
	for _, cadence := range []struct {
		period string
		on     bool
		due    *time.Time
	}{{"weekly", sub.Weekly, sub.WeeklyNext}, {"monthly", sub.Monthly, sub.MonthlyNext}} {
		if !cadence.on || cadence.due == nil || cadence.due.After(now) {
			continue
		}
		start, end, next := learningReportWindow(now, loc, cadence.period)
		// A future period is never synthesized, and downtime yields only the most
		// recently completed period, not a notification flood for missed history.
		if !end.Before(*cadence.due) {
			id := analyticsID(uid, "report:"+cadence.period, start.UTC().Format(time.RFC3339)+":"+end.UTC().Format(time.RFC3339))
			tag, err := tx.Exec(ctx, `INSERT INTO learning_reports(id,user_id,period,time_zone,window_start,window_end,created_at)
				VALUES($1,$2,$3,$4,$5,$6,$7) ON CONFLICT DO NOTHING`, id, uid, cadence.period, sub.TimeZone, start, end, now)
			if err != nil {
				return err
			}
			if tag.RowsAffected() == 1 {
				if _, err := tx.Exec(ctx, `INSERT INTO learning_report_notifications(report_id,user_id,deliver_after) VALUES($1,$2,$3) ON CONFLICT DO NOTHING`, id, uid, now); err != nil {
					return err
				}
			}
		}
		if cadence.period == "weekly" {
			_, err = tx.Exec(ctx, `UPDATE learning_report_subscriptions SET weekly_next=$2 WHERE user_id=$1`, uid, next)
		} else {
			_, err = tx.Exec(ctx, `UPDATE learning_report_subscriptions SET monthly_next=$2 WHERE user_id=$1`, uid, next)
		}
		if err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}

func learningReportDeliver(ctx context.Context, pool *pgxpool.Pool, now time.Time) error {
	rows, err := pool.Query(ctx, `SELECT report_id,user_id FROM learning_report_notifications
		WHERE delivered_at IS NULL AND NOT dropped AND deliver_after <= $1 ORDER BY deliver_after,report_id LIMIT 50`, now)
	if err != nil {
		return err
	}
	type pending struct{ report, uid uuid.UUID }
	items := []pending{}
	for rows.Next() {
		var p pending
		if err := rows.Scan(&p.report, &p.uid); err != nil {
			rows.Close()
			return err
		}
		items = append(items, p)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	for _, p := range items {
		if err := learningReportSend(ctx, pool, p.uid, p.report, now); err != nil {
			return err
		}
	}
	return nil
}

func learningReportSend(ctx context.Context, pool *pgxpool.Pool, uid, report uuid.UUID, now time.Time) error {
	tx, locked, err := learningReportLock(ctx, pool, uid)
	if err != nil || !locked {
		return err
	}
	defer tx.Rollback(ctx)
	var period, zone string
	var start, end, created time.Time
	err = tx.QueryRow(ctx, `SELECT r.period,r.time_zone,r.window_start,r.window_end,r.created_at
		FROM learning_report_notifications n JOIN learning_reports r ON r.id=n.report_id AND r.user_id=n.user_id
		JOIN learning_analytics_preferences p ON p.user_id=n.user_id AND p.enabled
		JOIN learning_report_subscriptions s ON s.user_id=n.user_id AND
			((r.period='weekly' AND s.weekly) OR (r.period='monthly' AND s.monthly))
		WHERE n.report_id=$1 AND n.user_id=$2 AND n.delivered_at IS NULL AND NOT n.dropped AND n.deliver_after <= $3
		FOR UPDATE OF n`, report, uid, now).Scan(&period, &zone, &start, &end, &created)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	if created.Before(now.AddDate(0, 0, -90)) {
		_, err = tx.Exec(ctx, `DELETE FROM learning_reports WHERE id=$1 AND user_id=$2`, report, uid)
		if err != nil {
			return err
		}
		return tx.Commit(ctx)
	}
	// Materialize defaults before locking so a concurrent first opt-out cannot
	// insert into a missing-row gap between the policy check and delivery.
	if _, err := tx.Exec(ctx, `INSERT INTO notification_preferences(user_id) VALUES($1) ON CONFLICT DO NOTHING`, uid); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, `SELECT user_id FROM notification_preferences WHERE user_id=$1 FOR SHARE`, uid); err != nil {
		return err
	}
	allowed, dropped, retry, err := notificationpolicy.InAppReview(ctx, tx, uid, now, created.AddDate(0, 0, 7))
	if err != nil {
		return err
	}
	if !now.Before(created.AddDate(0, 0, 7)) {
		allowed, dropped = false, true
	}
	if dropped {
		_, err = tx.Exec(ctx, `UPDATE learning_report_notifications SET dropped=true WHERE report_id=$1`, report)
	} else if !allowed {
		_, err = tx.Exec(ctx, `UPDATE learning_report_notifications SET deliver_after=$2 WHERE report_id=$1`, report, retry)
	} else {
		var last *time.Time
		if err = tx.QueryRow(ctx, `SELECT max(delivered_at) FROM learning_report_notifications WHERE user_id=$1`, uid).Scan(&last); err != nil {
			return err
		}
		if last != nil && last.Add(24*time.Hour).After(now) {
			_, err = tx.Exec(ctx, `UPDATE learning_report_notifications SET deliver_after=$2 WHERE report_id=$1`, report, last.Add(24*time.Hour))
		} else {
			// Revalidate the actual source access, not an old payload or family
			// read_progress grant. The visible notification contains only report ID.
			if _, err := learningReportPayload(ctx, tx, uid, start, end, zone, now); err != nil {
				return err
			}
			_, err = tx.Exec(ctx, `UPDATE learning_report_notifications SET delivered_at=$2 WHERE report_id=$1`, report, now)
		}
	}
	if err != nil {
		return err
	}
	return tx.Commit(ctx)
}
