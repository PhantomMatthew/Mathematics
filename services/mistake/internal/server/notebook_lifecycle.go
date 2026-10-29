package server

import (
	"context"
	"encoding/json"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func (s *MistakeServer) notebookLifecycle(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	var input struct {
		notebookQuery
		TargetID string `json:"target_id,omitempty"`
	}
	if err := notebookDecode(payload, &input); err != nil {
		return nil, err
	}
	q := input.notebookQuery
	if err := q.validate(op != "recycle.list"); err != nil {
		return nil, err
	}
	if op == "recycle.list" {
		items, err := notebookRows(ctx, tx, `SELECT to_jsonb(m) FROM mistakes m WHERE user_id=$1 AND deleted_at IS NOT NULL
			AND ($2='' OR id>NULLIF($2,'')::uuid) AND ($3::smallint=0 OR subject_id=$3)
			AND ($4='' OR strpos(lower(content->>'stem_text'),lower($4))>0) ORDER BY id LIMIT $5`,
			uid, q.Cursor, q.SubjectID, q.Q, q.Limit+1)
		return notebookPage(items, q.Limit), err
	}
	if op == "duplicates.merge" {
		return s.notebookMerge(ctx, tx, uid, q.ID, input.TargetID)
	}
	if err := notebookOwnMistake(ctx, tx, uid, q.ID, op == "recycle.restore"); err != nil {
		return nil, err
	}
	if op == "recycle.restore" {
		// The existing row is the tombstone: clearing deleted_at emits a newer sync upsert.
		_, err := tx.Exec(ctx, `UPDATE mistakes SET deleted_at=NULL WHERE id=$1 AND user_id=$2 AND deleted_at IS NOT NULL`, q.ID, uid)
		if err != nil {
			return nil, err
		}
		return notebookJSON(ctx, tx, `SELECT to_jsonb(m) FROM mistakes m WHERE id=$1 AND user_id=$2`, q.ID, uid)
	}
	// Conservative exact normalized stems, same subject/tenant. Generated variants are excluded.
	items, err := notebookRows(ctx, tx, `WITH original AS (
		SELECT subject_id,regexp_replace(lower(coalesce(content->>'stem_text','')),'[[:space:]]','','g') stem
		FROM mistakes m WHERE id=$2 AND user_id=$1
		AND upper(coalesce(source,'')) NOT IN ('VARIANT','PRACTICE','GENERATED','PRACTICE_VARIANT')
		AND NOT EXISTS(SELECT 1 FROM generated_problems gp WHERE gp.id=m.id OR gp.id::text=m.content->>'generated_problem_id')),
		candidates AS (SELECT m.* FROM mistakes m,original o
		 WHERE m.user_id=$1 AND m.subject_id=o.subject_id AND m.id<>$2 AND m.deleted_at IS NULL
		 AND m.archived_at IS NULL AND ($3='' OR m.id>NULLIF($3,'')::uuid)
		 ORDER BY m.id LIMIT 2000)
		SELECT to_jsonb(m) || jsonb_build_object('match_reason','normalized_stem') FROM candidates m,original o
		WHERE o.stem<>''
		AND upper(coalesce(m.source,'')) NOT IN ('VARIANT','PRACTICE','GENERATED','PRACTICE_VARIANT')
		AND NOT EXISTS(SELECT 1 FROM generated_problems gp WHERE gp.id=m.id OR gp.id::text=m.content->>'generated_problem_id')
		AND NOT EXISTS(SELECT 1 FROM notebook_merges WHERE source_id=m.id AND user_id=$1)
		AND regexp_replace(lower(coalesce(m.content->>'stem_text','')),'[[:space:]]','','g')=o.stem
		ORDER BY m.id LIMIT $4`, uid, q.ID, q.Cursor, q.Limit+1)
	return notebookPage(items, q.Limit), err
}

func (s *MistakeServer) notebookMerge(ctx context.Context, tx pgx.Tx, uid uuid.UUID, source, target string) (json.RawMessage, error) {
	if _, err := notebookUUID(target); err != nil {
		return nil, err
	}
	if source == target {
		return nil, notebookInvalid("source and target must differ")
	}
	// Canonical lock order also composes with existing mutation row locks.
	rows, err := tx.Query(ctx, `SELECT id::text,subject_id FROM mistakes
		WHERE id=ANY($1::uuid[]) AND user_id=$2 AND deleted_at IS NULL ORDER BY id FOR UPDATE`,
		[]string{source, target}, uid)
	if err != nil {
		return nil, err
	}
	subjects := map[string]int16{}
	for rows.Next() {
		var id string
		var subject int16
		if err := rows.Scan(&id, &subject); err != nil {
			rows.Close()
			return nil, err
		}
		subjects[id] = subject
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	if len(subjects) != 2 {
		return nil, pgx.ErrNoRows
	}
	if subjects[source] != subjects[target] {
		return nil, notebookInvalid("merge requires the same subject")
	}
	var prior string
	err = tx.QueryRow(ctx, `SELECT target_id::text FROM notebook_merges WHERE source_id=$1 AND user_id=$2`, source, uid).Scan(&prior)
	if err == nil {
		if prior != target {
			return nil, status.Error(codes.AlreadyExists, "source already merged into another mistake")
		}
		return notebookValue(map[string]string{"source_id": source, "target_id": target}), nil
	}
	if err != pgx.ErrNoRows {
		return nil, err
	}
	var targetMerged bool
	if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM notebook_merges WHERE source_id=$1 AND user_id=$2)`,
		target, uid).Scan(&targetMerged); err != nil {
		return nil, err
	}
	if targetMerged {
		return nil, notebookInvalid("merge target is itself a merged source")
	}
	var mergedTagCount int
	if err := tx.QueryRow(ctx, `SELECT count(DISTINCT mt.tag_id) FROM mistake_tags mt JOIN tags t ON t.id=mt.tag_id
		WHERE mt.mistake_id=ANY($1::uuid[]) AND mt.deleted_at IS NULL AND t.deleted_at IS NULL
		AND (t.user_id=$2 OR t.user_id IS NULL)`, []string{source, target}, uid).Scan(&mergedTagCount); err != nil {
		return nil, err
	}
	if mergedTagCount > maxTagsPerMistake {
		return nil, errTooManyTags.status()
	}
	for _, stmt := range []string{
		`INSERT INTO mistake_tags(mistake_id,tag_id) SELECT $2,mt.tag_id FROM mistake_tags mt
		 JOIN tags t ON t.id=mt.tag_id WHERE mt.mistake_id=$1 AND mt.deleted_at IS NULL AND t.deleted_at IS NULL
		 AND (t.user_id=$3 OR t.user_id IS NULL)
		 ON CONFLICT(mistake_id,tag_id) DO UPDATE SET deleted_at=NULL`,
		`INSERT INTO mistake_kps(mistake_id,kp_id,confirmed) SELECT $2,kp_id,confirmed FROM mistake_kps
		 WHERE mistake_id=$1 AND deleted_at IS NULL AND EXISTS(SELECT 1 FROM mistakes WHERE id=$2 AND user_id=$3)
		 ON CONFLICT(mistake_id,kp_id) DO UPDATE SET deleted_at=NULL,confirmed=mistake_kps.confirmed OR excluded.confirmed`,
		`INSERT INTO notebook_mistakes(notebook_id,mistake_id) SELECT nm.notebook_id,$2 FROM notebook_mistakes nm
		 JOIN notebooks n ON n.id=nm.notebook_id WHERE nm.mistake_id=$1 AND n.user_id=$3 ON CONFLICT DO NOTHING`,
		`UPDATE mistakes target SET content=jsonb_set(target.content,'{images}',
		 (SELECT coalesce(jsonb_agg(image ORDER BY first_seen),'[]'::jsonb) FROM
		   (SELECT image,min(ord) first_seen FROM jsonb_array_elements(
		      CASE WHEN jsonb_typeof(target.content->'images')='array' THEN target.content->'images' ELSE '[]'::jsonb END ||
		      coalesce((SELECT CASE WHEN jsonb_typeof(content->'images')='array' THEN content->'images' ELSE '[]'::jsonb END
		        FROM mistakes WHERE id=$1 AND user_id=$3),'[]'::jsonb))
		    WITH ORDINALITY AS images(image,ord) GROUP BY image) unique_images))
		 WHERE target.id=$2 AND target.user_id=$3`,
		`UPDATE notebook_merges SET target_id=$2 WHERE target_id=$1 AND user_id=$3`,
		`INSERT INTO notebook_merges(source_id,target_id,user_id) VALUES($1,$2,$3)`,
	} {
		if _, err := tx.Exec(ctx, stmt, source, target, uid); err != nil {
			return nil, err
		}
	}
	var changed bool
	if err := tx.QueryRow(ctx, `SELECT archived_at IS NULL FROM mistakes WHERE id=$1 AND user_id=$2`, source, uid).Scan(&changed); err != nil {
		return nil, err
	}
	if changed {
		if _, err := tx.Exec(ctx, `UPDATE mistakes SET archived_at=now() WHERE id=$1 AND user_id=$2`, source, uid); err != nil {
			return nil, err
		}
		id, _ := uuid.Parse(source)
		if err := s.publishArchiveEvent(ctx, tx, uid, id, true); err != nil {
			return nil, err
		}
	}
	return notebookValue(map[string]string{"source_id": source, "target_id": target}), nil
}
