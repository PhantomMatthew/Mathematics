package server

import (
	"context"
	"log"
	"time"
)

// RunAccountGovernanceRetention bounds each sweep to 500 records per table.
// Detailed cases are unreadable immediately at expiry even during a backlog.
func (s *UserServer) RunAccountGovernanceRetention(ctx context.Context) {
	sweep := func() {
		work, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		if err := s.PruneAccountGovernance(work); err != nil {
			log.Print("user: account-governance retention sweep failed; check database availability and migrations")
		}
	}
	sweep()
	ticker := time.NewTicker(time.Minute)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			sweep()
		}
	}
}

func (s *UserServer) PruneAccountGovernance(ctx context.Context) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, familyLockSQL); err != nil {
		return err
	}
	for _, query := range []string{
		`DELETE FROM family_adjudication_cases WHERE id IN
			(SELECT id FROM family_adjudication_cases WHERE expires_at<=clock_timestamp()
			 ORDER BY expires_at LIMIT 500)`,
		`DELETE FROM family_recovery_audit WHERE id IN
			(SELECT id FROM family_recovery_audit WHERE created_at<clock_timestamp()-interval '365 days'
			 ORDER BY id LIMIT 500)`,
		`UPDATE family_disputes SET reason='Report details removed under the retention policy.',
			details_removed_at=clock_timestamp() WHERE id IN
			(SELECT id FROM family_disputes WHERE details_removed_at IS NULL
			 AND created_at<clock_timestamp()-interval '365 days' ORDER BY created_at LIMIT 500)`,
	} {
		if _, err := tx.Exec(ctx, query); err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}
