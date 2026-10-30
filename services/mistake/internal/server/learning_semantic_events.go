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

const semanticEventsPolicy = "material-open-v1"

type learningSemanticEvent struct {
	ID         string    `json:"id"`
	Kind       string    `json:"kind"`
	SourceID   string    `json:"source_id"`
	OccurredAt time.Time `json:"occurred_at"`
}

func learningSemanticEvents(ctx context.Context, tx pgx.Tx, uid uuid.UUID, p analyticsPreferences, op string, payload []byte, now time.Time) ([]byte, error) {
	if _, err := tx.Exec(ctx, `DELETE FROM learning_semantic_events WHERE user_id=$1 AND recorded_at < $2`, uid, now.AddDate(0, 0, -90)); err != nil {
		return nil, err
	}
	if op == "learning.analytics.events.list" {
		var q notebookQuery
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
		if err := q.validate(false); err != nil {
			return nil, err
		}
		if q.ID != "" || q.MistakeID != "" || q.Q != "" || q.SubjectID != 0 || q.Limit > 50 {
			return nil, notebookInvalid("events accept only cursor and limit <=50")
		}
		if !p.SemanticEventsEnabled {
			return notebookPage(nil, q.Limit), nil
		}
		items, err := notebookRows(ctx, tx, `SELECT jsonb_build_object('id',e.id,'kind',e.kind,'source_id',e.source_id,
			'occurred_at',e.occurred_at,'recorded_at',e.recorded_at,'clock_adjusted',e.clock_adjusted,
			'consent_revision',e.consent_revision,'evidence_basis','self_reported_material_open')
			FROM learning_semantic_events e JOIN priority_learning_documents d ON d.id=e.source_id AND d.user_id=e.user_id AND d.kind='material'
			WHERE e.user_id=$1 AND ($2='' OR e.id>NULLIF($2,'')::uuid) ORDER BY e.id LIMIT $3`, uid, q.Cursor, q.Limit+1)
		if err != nil {
			return nil, err
		}
		return notebookPage(items, q.Limit), nil
	}
	var req struct {
		DeviceID        string                  `json:"device_id"`
		ConsentRevision *int64                  `json:"consent_revision"`
		Events          []learningSemanticEvent `json:"events"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	if len(req.Events) < 1 || len(req.Events) > 20 || req.ConsentRevision == nil {
		return nil, notebookInvalid("consent_revision and 1..20 events required")
	}
	if err := learningSessionDevice(ctx, uid, req.DeviceID); err != nil {
		return nil, err
	}
	device, _ := uuid.Parse(req.DeviceID)
	req.DeviceID = device.String()
	if !p.SemanticEventsEnabled || *req.ConsentRevision != p.Revision {
		return nil, status.Error(codes.FailedPrecondition, "EVENT_CONSENT_CHANGED: discard pending events and reload preferences")
	}
	var count int
	if err := tx.QueryRow(ctx, `SELECT count(*) FROM learning_semantic_events WHERE user_id=$1`, uid).Scan(&count); err != nil {
		return nil, err
	}
	accepted, duplicates, dropped := 0, 0, 0
	for _, event := range req.Events {
		id, err := notebookUUID(event.ID)
		if err != nil {
			return nil, err
		}
		source, err := notebookUUID(event.SourceID)
		if err != nil {
			return nil, err
		}
		if event.Kind != "material.opened" || event.OccurredAt.IsZero() {
			return nil, notebookInvalid("only material.opened with occurred_at is accepted")
		}
		event.ID, event.SourceID = id.String(), source.String()
		event.OccurredAt = event.OccurredAt.UTC()
		fingerprint := learningSessionFingerprint(struct {
			Event    learningSemanticEvent
			Device   string
			Revision int64
		}{event, req.DeviceID, p.Revision})
		var existing string
		err = tx.QueryRow(ctx, `SELECT fingerprint FROM learning_semantic_events WHERE user_id=$1 AND id=$2`, uid, id).Scan(&existing)
		if err == nil {
			if existing != fingerprint {
				return nil, status.Error(codes.AlreadyExists, "event UUID reused with different content")
			}
			duplicates++
			continue
		}
		if !errors.Is(err, pgx.ErrNoRows) {
			return nil, err
		}
		var authorized bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM priority_learning_documents WHERE id=$1 AND user_id=$2 AND kind='material')`, source, uid).Scan(&authorized); err != nil {
			return nil, err
		}
		if !authorized {
			return nil, status.Error(codes.NotFound, "material not found")
		}
		if event.OccurredAt.Before(now.Add(-24*time.Hour)) || count >= 1000 {
			dropped++
			continue
		}
		_, err = tx.Exec(ctx, `INSERT INTO learning_semantic_events
			(user_id,id,device_id,consent_revision,kind,source_id,occurred_at,recorded_at,clock_adjusted,fingerprint)
			VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)`, uid, id, req.DeviceID, p.Revision, event.Kind, source,
			event.OccurredAt, now, event.OccurredAt.After(now.Add(5*time.Minute)), fingerprint)
		if err != nil {
			return nil, err
		}
		accepted++
		count++
	}
	return notebookValue(map[string]any{"accepted": accepted, "duplicates": duplicates, "dropped": dropped,
		"consent_revision": p.Revision, "server_time": now}), nil
}
