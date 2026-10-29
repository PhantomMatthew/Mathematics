package policy

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/phantommatthew/mathematics/services/notification/internal/repo/sqlcdb"
)

func fromRow(r sqlcdb.NotificationPreference) (Prefs, error) {
	p := Default()
	p.Enabled[CategoryReview] = r.ReviewEnabled
	p.Enabled[CategoryAssignment] = r.AssignmentEnabled
	p.Enabled[CategorySystem] = r.SystemEnabled
	if r.QuietStart.Valid && r.QuietEnd.Valid && r.QuietTimezone.Valid {
		q, err := NewQuietHours(r.QuietStart.String, r.QuietEnd.String, r.QuietTimezone.String)
		if err != nil {
			return Prefs{}, err
		}
		p.Quiet = q
	}
	return p, nil
}

// Load 读取用户偏好；无记录返回默认（全开、无免打扰）。updatedAt 为零值表示从未保存。
func Load(ctx context.Context, db sqlcdb.DBTX, uid uuid.UUID) (p Prefs, updatedAt time.Time, err error) {
	row, err := sqlcdb.New(db).GetNotificationPreferences(ctx, uid)
	if errors.Is(err, pgx.ErrNoRows) {
		return Default(), time.Time{}, nil
	}
	if err != nil {
		return Prefs{}, time.Time{}, err
	}
	p, err = fromRow(row)
	return p, row.UpdatedAt, err
}

// Save 整体替换用户偏好。
func Save(ctx context.Context, db sqlcdb.DBTX, uid uuid.UUID, p Prefs) (time.Time, error) {
	arg := sqlcdb.UpsertNotificationPreferencesParams{
		UserID:            uid,
		ReviewEnabled:     p.Enabled[CategoryReview],
		AssignmentEnabled: p.Enabled[CategoryAssignment],
		SystemEnabled:     p.Enabled[CategorySystem],
	}
	if p.Quiet != nil {
		arg.QuietStart = pgtype.Text{String: p.Quiet.Start, Valid: true}
		arg.QuietEnd = pgtype.Text{String: p.Quiet.End, Valid: true}
		arg.QuietTimezone = pgtype.Text{String: p.Quiet.Timezone, Valid: true}
	}
	row, err := sqlcdb.New(db).UpsertNotificationPreferences(ctx, arg)
	if err != nil {
		return time.Time{}, err
	}
	return row.UpdatedAt, nil
}

// AccountDeleted 账号是否处于注销状态（users.deleted_at 非空：冷静期内或已最终清除）。
// 用户行不存在视为未注销（无对账依据，不误拦）。
func AccountDeleted(ctx context.Context, db sqlcdb.DBTX, uid uuid.UUID) (bool, error) {
	d, err := sqlcdb.New(db).GetAccountDeletedAt(ctx, uid)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return d.Valid, nil
}

// Enqueue 把推送延后到 deliverAt（db 可为事务，与 processed_events 标记同事务落库）。
func Enqueue(ctx context.Context, db sqlcdb.DBTX, uid uuid.UUID, cat Category, title, body string, data map[string]string, deliverAt, expiresAt time.Time) error {
	raw, err := json.Marshal(data)
	if err != nil {
		return err
	}
	if data == nil {
		raw = []byte("{}")
	}
	arg := sqlcdb.InsertDeferredNotificationParams{
		UserID: uid, Category: string(cat), Title: title, Body: body, Data: raw, DeliverAt: deliverAt,
	}
	if !expiresAt.IsZero() {
		arg.ExpiresAt = pgtype.Timestamptz{Time: expiresAt, Valid: true}
	}
	return sqlcdb.New(db).InsertDeferredNotification(ctx, arg)
}
