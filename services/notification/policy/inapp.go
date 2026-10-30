// Package policy exposes the existing notification policy to in-app producers.
package policy

import (
	"context"
	"time"

	"github.com/google/uuid"
	internal "github.com/phantommatthew/mathematics/services/notification/internal/policy"
	"github.com/phantommatthew/mathematics/services/notification/internal/repo/sqlcdb"
)

// InAppReview rechecks authoritative preferences immediately before making an
// owner-only in-app reminder visible. No push token or external provider is used.
func InAppReview(ctx context.Context, db sqlcdb.DBTX, uid uuid.UUID, now, expires time.Time) (allowed, dropped bool, retry time.Time, err error) {
	deleted, err := internal.AccountDeleted(ctx, db, uid)
	if err != nil || deleted {
		return false, deleted, time.Time{}, err
	}
	prefs, _, err := internal.Load(ctx, db, uid)
	if err != nil {
		return false, false, time.Time{}, err
	}
	d := prefs.Decide(internal.CategoryReview, now, expires)
	return d.Action == internal.Send, d.Action == internal.Drop, d.DeliverAt, nil
}
