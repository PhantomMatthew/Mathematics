package server

import (
	"context"
	"encoding/json"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

func learningObjectiveChecks(ctx context.Context, tx pgx.Tx, uid uuid.UUID, days int) ([]uuid.UUID, error) {
	rows, err := tx.Query(ctx, `SELECT payload FROM priority_learning_documents WHERE user_id=$1 AND kind='check'
		AND payload->'submission' IS NOT NULL AND payload->'submission'<>'null'::jsonb
		AND (payload->'submission'->>'submitted_at')::timestamptz>=(date_trunc('day',now() AT TIME ZONE 'UTC')-(($2::int-1)*interval '1 day')) AT TIME ZONE 'UTC'
		ORDER BY id LIMIT 20001`, uid, days)
	if err != nil {
		return nil, err
	}
	checks := []evidenceCheck{}
	for rows.Next() {
		var raw []byte
		if err := rows.Scan(&raw); err != nil {
			rows.Close()
			return nil, err
		}
		var check evidenceCheck
		if err := json.Unmarshal(raw, &check); err != nil {
			rows.Close()
			return nil, err
		}
		checks = append(checks, check)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	eligible := []uuid.UUID{}
	for _, c := range checks {
		sub := c.Submission
		if sub == nil || !sub.Eligible || sub.GradedBy != "objective" || !sub.Independent || sub.HintsUsed || c.RevealedAt != nil ||
			sub.SubmittedAt.Before(c.AvailableAt) || sub.SubmittedAt.After(time.Now()) {
			continue
		}
		correct, objective := evidenceObjective(c.Problem, c.ExpectedAnswer, sub.Answer)
		if !objective || sub.IsCorrect == nil || *sub.IsCorrect != correct {
			continue
		}
		active, err := evidenceSourceActive(ctx, tx, uid, c)
		if err != nil {
			return nil, err
		}
		if active {
			if id, err := uuid.Parse(c.ID); err == nil {
				eligible = append(eligible, id)
			}
		}
	}
	return eligible, nil
}
