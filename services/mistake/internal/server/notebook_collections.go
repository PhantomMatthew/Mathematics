package server

import (
	"context"
	"encoding/json"
	"strings"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type notebookFilters struct {
	SubjectID int16    `json:"subject_id,omitempty"`
	Mastery   string   `json:"mastery,omitempty"`
	TagIDs    []string `json:"tag_ids,omitempty"`
	KpID      int64    `json:"kp_id,omitempty"`
	KpIDs     []int64  `json:"kp_ids,omitempty"`
	Causes    []string `json:"causes,omitempty"`
	Q         string   `json:"q,omitempty"`
	Archived  string   `json:"archived,omitempty"`
}

func (f notebookFilters) validate(ctx context.Context, tx pgx.Tx, uid uuid.UUID) error {
	return f.validateReferences(ctx, tx, uid, false)
}

func (f notebookFilters) validateReferences(ctx context.Context, tx pgx.Tx, uid uuid.UUID, includeDeleted bool) error {
	if f.SubjectID < 0 || f.KpID < 0 || (f.KpID != 0 && len(f.KpIDs) > 0) || len(f.TagIDs) > 10 || len(f.KpIDs) > 30 || len(f.Causes) > 7 || utf8.RuneCountInString(f.Q) > 100 {
		return notebookInvalid("invalid smart filters")
	}
	if f.Mastery != "" && f.Mastery != "UNMASTERED" && f.Mastery != "REVIEWING" && f.Mastery != "MASTERED" {
		return notebookInvalid("invalid mastery")
	}
	if f.Archived != "" && f.Archived != "exclude" && f.Archived != "include" && f.Archived != "only" {
		return notebookInvalid("invalid archived filter")
	}
	for _, code := range f.Causes {
		if err := (notebookDossier{Causes: []notebookCause{{Code: code, Confirmed: true}}}).validate(); err != nil {
			return err
		}
	}
	if f.SubjectID != 0 {
		var id int16
		if err := tx.QueryRow(ctx, `SELECT id FROM subjects WHERE id=$1`, f.SubjectID).Scan(&id); err != nil {
			return notebookInvalid("unknown subject")
		}
	}
	for _, raw := range f.TagIDs {
		if _, err := notebookUUID(raw); err != nil {
			return err
		}
		var exists bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM tags WHERE id=$1
			AND (user_id=$2 OR user_id IS NULL) AND ($3 OR deleted_at IS NULL))`, raw, uid, includeDeleted).Scan(&exists); err != nil {
			return err
		}
		if !exists {
			return notebookInvalid("unknown or foreign tag filter")
		}
	}
	for _, id := range f.knowledgeIDs() {
		var exists bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM knowledge_points WHERE id=$1
			AND ($2::smallint=0 OR subject_id=$2))`, id, f.SubjectID).Scan(&exists); err != nil {
			return err
		}
		if !exists {
			return notebookInvalid("unknown or cross-subject knowledge point filter")
		}
	}
	return nil
}

func (s *MistakeServer) notebookCollection(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	var q notebookQuery
	var name, kind string
	var filters notebookFilters
	if op == "notebook.create" || op == "notebook.update" {
		var input struct {
			notebookQuery
			Name    string          `json:"name"`
			Kind    string          `json:"kind"`
			Filters notebookFilters `json:"filters"`
		}
		if err := notebookDecode(payload, &input); err != nil {
			return nil, err
		}
		q, name, kind, filters = input.notebookQuery, strings.TrimSpace(input.Name), input.Kind, input.Filters
		if op == "notebook.create" && q.ID == "" {
			q.ID = uuid.NewString()
		}
		if name == "" || utf8.RuneCountInString(name) > 100 || (kind != "manual" && kind != "smart") {
			return nil, notebookInvalid("name (1–100 characters) and kind manual/smart required")
		}
		if err := filters.validate(ctx, tx, uid); err != nil {
			return nil, err
		}
		if kind == "manual" && string(notebookValue(filters)) != "{}" {
			return nil, notebookInvalid("manual notebooks cannot have smart filters")
		}
	} else if err := notebookDecode(payload, &q); err != nil {
		return nil, err
	}
	if err := q.validate(op != "notebook.list"); err != nil {
		return nil, err
	}
	if op == "notebook.list" {
		items, err := notebookRows(ctx, tx, `SELECT to_jsonb(n) FROM notebooks n WHERE user_id=$1 AND deleted_at IS NULL
			AND ($2='' OR id>NULLIF($2,'')::uuid) AND ($3='' OR strpos(lower(name),lower($3))>0)
			ORDER BY id LIMIT $4`, uid, q.Cursor, q.Q, q.Limit+1)
		return notebookPage(items, q.Limit), err
	}
	if op == "notebook.create" {
		_, err := tx.Exec(ctx, `INSERT INTO notebooks(id,user_id,name,kind,filters) VALUES ($1,$2,$3,$4,$5)
			ON CONFLICT(id) DO NOTHING`,
			q.ID, uid, name, kind, notebookValue(filters))
		if err != nil {
			return nil, err
		}
		raw, err := notebookJSON(ctx, tx, `SELECT to_jsonb(n) FROM notebooks n
			WHERE id=$1 AND user_id=$2 AND name=$3 AND kind=$4 AND filters=$5::jsonb AND deleted_at IS NULL`,
			q.ID, uid, name, kind, notebookValue(filters))
		if err == pgx.ErrNoRows {
			return nil, status.Error(codes.AlreadyExists, "notebook UUID already used with a different payload")
		}
		return raw, err
	} else {
		var raw []byte
		if err := tx.QueryRow(ctx, `SELECT kind,filters FROM notebooks WHERE id=$1 AND user_id=$2
			AND deleted_at IS NULL FOR UPDATE`, q.ID, uid).Scan(&kind, &raw); err != nil {
			return nil, err
		}
		if op == "notebook.update" {
			var input struct {
				notebookQuery
				Name    string          `json:"name"`
				Kind    string          `json:"kind"`
				Filters notebookFilters `json:"filters"`
			}
			_ = notebookDecode(payload, &input)
			if input.Kind != kind {
				return nil, notebookInvalid("notebook kind is immutable")
			}
			if _, err := tx.Exec(ctx, `UPDATE notebooks SET name=$3,filters=$4 WHERE id=$1 AND user_id=$2`,
				q.ID, uid, name, notebookValue(input.Filters)); err != nil {
				return nil, err
			}
		} else if err := json.Unmarshal(raw, &filters); err != nil {
			return nil, err
		}
	}
	switch op {
	case "notebook.delete":
		_, err := tx.Exec(ctx, `UPDATE notebooks SET deleted_at=now() WHERE id=$1 AND user_id=$2`, q.ID, uid)
		return notebookValue(map[string]bool{"deleted": true}), err
	case "notebook.add", "notebook.remove":
		if kind != "manual" {
			return nil, notebookInvalid("smart notebook membership is computed, not editable")
		}
		if err := notebookOwnMistake(ctx, tx, uid, q.MistakeID, false); err != nil {
			return nil, err
		}
		var err error
		if op == "notebook.add" {
			_, err = tx.Exec(ctx, `INSERT INTO notebook_mistakes(notebook_id,mistake_id) VALUES ($1,$2)
				ON CONFLICT DO NOTHING`, q.ID, q.MistakeID)
		} else {
			_, err = tx.Exec(ctx, `DELETE FROM notebook_mistakes WHERE notebook_id=$1 AND mistake_id=$2`, q.ID, q.MistakeID)
		}
		return notebookValue(map[string]bool{"changed": true}), err
	case "notebook.items":
		items, err := notebookItemRows(ctx, tx, uid, q, kind, filters, false)
		return notebookPage(items, q.Limit), err
	default:
		return notebookJSON(ctx, tx, `SELECT to_jsonb(n) FROM notebooks n WHERE id=$1 AND user_id=$2`, q.ID, uid)
	}
}

func notebookItemRows(ctx context.Context, tx pgx.Tx, uid uuid.UUID, q notebookQuery, kind string, filters notebookFilters, idsOnly bool) ([]json.RawMessage, error) {
	projection := "to_jsonb(m)"
	if idsOnly {
		projection = "jsonb_build_object('id',m.id)"
	}
	// All tags are ANDed; KPs and causes each use OR within their group.
	return notebookRows(ctx, tx, `SELECT `+projection+` FROM mistakes m
			WHERE m.user_id=$1 AND m.deleted_at IS NULL
			AND NOT EXISTS(SELECT 1 FROM notebook_merges nm WHERE nm.source_id=m.id AND nm.user_id=$1)
			AND ($2='' OR m.id>NULLIF($2,'')::uuid)
			AND ($3::smallint=0 OR m.subject_id=$3)
			AND ($4='' OR strpos(lower(m.content->>'stem_text'),lower($4))>0)
			AND (($5='manual' AND EXISTS(SELECT 1 FROM notebook_mistakes WHERE notebook_id=$6 AND mistake_id=m.id))
			 OR ($5='smart'
			  AND ($7::smallint=0 OR m.subject_id=$7) AND ($8='' OR m.mastery::text=$8)
			  AND ($9='include' OR ($9='only' AND m.archived_at IS NOT NULL) OR ($9 IN ('','exclude') AND m.archived_at IS NULL))
			  AND ($10='' OR strpos(lower(m.content->>'stem_text'),lower($10))>0)
			  AND NOT EXISTS(SELECT 1 FROM unnest($11::uuid[]) t WHERE NOT EXISTS(
			    SELECT 1 FROM mistake_tags mt JOIN tags tag ON tag.id=mt.tag_id
			    WHERE mt.mistake_id=m.id AND mt.tag_id=t AND mt.deleted_at IS NULL AND tag.deleted_at IS NULL
			      AND (tag.user_id=$1 OR tag.user_id IS NULL)))
			  AND (cardinality($12::bigint[])=0 OR EXISTS(SELECT 1 FROM mistake_kps
			    WHERE mistake_id=m.id AND deleted_at IS NULL AND confirmed AND kp_id=ANY($12::bigint[])))
			  AND (cardinality($13::text[])=0 OR EXISTS(SELECT 1 FROM mistake_learning_records r,
			    jsonb_array_elements(CASE WHEN jsonb_typeof(r.dossier->'causes')='array'
			      THEN r.dossier->'causes' ELSE '[]'::jsonb END) c
			    WHERE r.mistake_id=m.id AND r.user_id=$1 AND c->>'code'=ANY($13::text[]) AND c->>'confirmed'='true'))))
			ORDER BY m.id LIMIT $14`, uid, q.Cursor, q.SubjectID, q.Q, kind, q.ID,
		filters.SubjectID, filters.Mastery, filters.Archived, filters.Q,
		notebookStrings(filters.TagIDs), notebookInt64s(filters.knowledgeIDs()), notebookStrings(filters.Causes), q.Limit+1)
}

func (f notebookFilters) knowledgeIDs() []int64 {
	if f.KpID != 0 {
		return []int64{f.KpID}
	}
	return f.KpIDs
}

func notebookStrings(v []string) []string {
	if v == nil {
		return []string{}
	}
	return v
}

func notebookInt64s(v []int64) []int64 {
	if v == nil {
		return []int64{}
	}
	return v
}
