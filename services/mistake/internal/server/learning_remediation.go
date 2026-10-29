package server

import (
	"context"
	"encoding/json"
	"errors"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func evidenceValidateMaterial(m evidenceMaterial) error {
	if _, err := notebookUUID(m.ID); err != nil {
		return err
	}
	if m.KpID <= 0 || strings.TrimSpace(m.Title) == "" || utf8.RuneCountInString(m.Title) > 200 ||
		utf8.RuneCountInString(m.SourceTitle) > 500 {
		return notebookInvalid("material requires a knowledge point and 1..200 character title")
	}
	if strings.TrimSpace(m.Explanation) == "" {
		return notebookInvalid("material explanation is required")
	}
	for _, text := range []string{m.Explanation, m.WorkedExample, m.PracticePrompt, m.PracticeAnswer} {
		if utf8.RuneCountInString(text) > 20000 {
			return notebookInvalid("material text exceeds 20000 characters")
		}
	}
	if m.Provenance != "" && m.Provenance != "personal_note" {
		return notebookInvalid("personal materials cannot claim reviewed provenance")
	}
	return nil
}

func evidenceSameMaterial(a, b evidenceMaterial) bool {
	return a.ID == b.ID && a.KpID == b.KpID && a.Title == b.Title &&
		a.Explanation == b.Explanation && a.WorkedExample == b.WorkedExample &&
		a.PracticePrompt == b.PracticePrompt && a.PracticeAnswer == b.PracticeAnswer && a.SourceTitle == b.SourceTitle
}

func evidenceMaterialAction(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	if op == "evidence.material.list" {
		var q notebookQuery
		if err := notebookDecode(payload, &q); err != nil {
			return nil, err
		}
		if err := q.validate(false); err != nil {
			return nil, err
		}
		items, err := notebookRows(ctx, tx, `SELECT d.payload || jsonb_build_object('id',d.id,'created_at',d.created_at,'updated_at',d.updated_at)
			FROM priority_learning_documents d JOIN knowledge_points k ON k.id=(d.payload->>'kp_id')::bigint
			WHERE d.user_id=$1 AND d.kind='material' AND NOT k.deprecated
			AND ($2='' OR d.id>NULLIF($2,'')::uuid) AND ($3::smallint=0 OR k.subject_id=$3)
			AND ($4='' OR position(lower($4) in lower(d.payload->>'title'))>0)
			ORDER BY d.id LIMIT $5`, uid, q.Cursor, q.SubjectID, q.Q, q.Limit+1)
		return notebookPage(items, q.Limit), err
	}
	var req struct {
		evidenceMaterial
		BaseUpdatedAt *time.Time `json:"base_updated_at,omitempty"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	id, err := notebookUUID(req.ID)
	if err != nil {
		return nil, err
	}
	req.ID = id.String()
	var saved evidenceMaterial
	err = evidenceDocument(ctx, tx, uid, req.ID, "material", &saved)
	if op == "evidence.material.get" {
		return notebookValue(saved), err
	}
	if op == "evidence.material.complete" {
		if err != nil {
			return nil, err
		}
		if !saved.Completed {
			saved.Completed = true
			if err := evidenceSave(ctx, tx, uid, req.ID, "material", saved, false); err != nil {
				return nil, err
			}
		}
		if err := evidenceDocument(ctx, tx, uid, req.ID, "material", &saved); err != nil {
			return nil, err
		}
		return notebookValue(saved), nil
	}
	req.Title, req.SourceTitle = strings.TrimSpace(req.Title), strings.TrimSpace(req.SourceTitle)
	if err := evidenceValidateMaterial(req.evidenceMaterial); err != nil {
		return nil, err
	}
	var kpExists bool
	if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM knowledge_points WHERE id=$1 AND NOT deprecated)`, req.KpID).Scan(&kpExists); err != nil {
		return nil, err
	}
	if !kpExists {
		return nil, notebookInvalid("knowledge point is missing or deprecated")
	}
	if op == "evidence.material.create" {
		if err == nil {
			if !evidenceSameMaterial(saved, req.evidenceMaterial) {
				return nil, status.Error(codes.AlreadyExists, "MATERIAL_ID_CONFLICT")
			}
			return notebookValue(saved), nil
		}
		if !errors.Is(err, pgx.ErrNoRows) {
			return nil, err
		}
		if req.Completed {
			return nil, notebookInvalid("complete material through the completion action")
		}
		req.Provenance, req.Completed = "personal_note", false
		req.CreatedAt, req.UpdatedAt = time.Now().UTC(), time.Now().UTC()
		if err := evidenceSave(ctx, tx, uid, req.ID, "material", req.evidenceMaterial, true); err != nil {
			return nil, err
		}
	} else {
		if err != nil {
			return nil, err
		}
		// An acknowledged-but-lost response can be replayed without advancing the version again.
		if evidenceSameMaterial(saved, req.evidenceMaterial) {
			return notebookValue(saved), nil
		}
		if req.BaseUpdatedAt == nil || !saved.UpdatedAt.Equal(*req.BaseUpdatedAt) {
			return nil, status.Error(codes.Aborted, "MATERIAL_VERSION_CONFLICT: reload before applying edits")
		}
		req.Provenance, req.Completed, req.CreatedAt = "personal_note", saved.Completed, saved.CreatedAt
		if err := evidenceSave(ctx, tx, uid, req.ID, "material", req.evidenceMaterial, false); err != nil {
			return nil, err
		}
	}
	if err := evidenceDocument(ctx, tx, uid, req.ID, "material", &saved); err != nil {
		return nil, err
	}
	return notebookValue(saved), nil
}

type evidenceKnowledge struct {
	ID            int64               `json:"id"`
	Name          string              `json:"name"`
	Summary       string              `json:"summary"`
	Detail        json.RawMessage     `json:"detail"`
	ContentStatus string              `json:"content_status"`
	Prerequisites []evidenceKnowledge `json:"prerequisites"`
	Materials     []evidenceMaterial  `json:"materials"`
}

func evidenceRemediation(ctx context.Context, tx pgx.Tx, uid uuid.UUID, mistakeID string) (json.RawMessage, error) {
	rawNodes, err := notebookRows(ctx, tx, `SELECT jsonb_build_object('id',k.id,'name',k.name,'summary',coalesce(k.summary,''),
		'detail',k.detail,'content_status',coalesce(c.metadata->>'review_status','unspecified'))
		FROM knowledge_points k JOIN mistake_kps m ON m.kp_id=k.id LEFT JOIN curricula c ON c.id=k.curriculum_id
		WHERE m.mistake_id=$1 AND m.confirmed AND m.deleted_at IS NULL AND NOT k.deprecated ORDER BY k.sort_order,k.id LIMIT 101`, mistakeID)
	if err != nil {
		return nil, err
	}
	nodes := []evidenceKnowledge{}
	warnings := []string{}
	if len(rawNodes) > 100 {
		rawNodes = rawNodes[:100]
		warnings = append(warnings, "Only the first 100 confirmed knowledge points are shown.")
	}
	for _, raw := range rawNodes {
		var node evidenceKnowledge
		if err := json.Unmarshal(raw, &node); err != nil {
			return nil, err
		}
		node.Prerequisites, node.Materials = []evidenceKnowledge{}, []evidenceMaterial{}
		prereqs, err := notebookRows(ctx, tx, `SELECT jsonb_build_object('id',k.id,'name',k.name,'summary',coalesce(k.summary,''),
			'detail',k.detail,'content_status',coalesce(c.metadata->>'review_status','unspecified'))
			FROM knowledge_edges e JOIN knowledge_points k ON k.id=e.from_kp LEFT JOIN curricula c ON c.id=k.curriculum_id
			WHERE e.to_kp=$1 AND e.type='PREREQUISITE' AND e.reviewed AND NOT k.deprecated ORDER BY k.id LIMIT 50`, node.ID)
		if err != nil {
			return nil, err
		}
		for _, raw := range prereqs {
			var prerequisite evidenceKnowledge
			if err := json.Unmarshal(raw, &prerequisite); err != nil {
				return nil, err
			}
			prerequisite.Prerequisites, prerequisite.Materials = []evidenceKnowledge{}, []evidenceMaterial{}
			node.Prerequisites = append(node.Prerequisites, prerequisite)
		}
		materials, err := notebookRows(ctx, tx, `SELECT payload || jsonb_build_object('id',id,'created_at',created_at,'updated_at',updated_at)
			FROM priority_learning_documents WHERE user_id=$1 AND kind='material' AND payload->>'kp_id'=$2
			ORDER BY created_at DESC,id LIMIT 50`, uid, strconv.FormatInt(node.ID, 10))
		if err != nil {
			return nil, err
		}
		for _, raw := range materials {
			var material evidenceMaterial
			if err := json.Unmarshal(raw, &material); err != nil {
				return nil, err
			}
			node.Materials = append(node.Materials, material)
		}
		if strings.TrimSpace(node.Summary) == "" && len(node.Materials) == 0 {
			warnings = append(warnings, "No explanation is available for "+node.Name+"; add a sourced personal material or ask a teacher.")
		}
		nodes = append(nodes, node)
	}
	if len(nodes) == 0 {
		warnings = append(warnings, "Confirm the mistake's knowledge points before selecting a remediation path.")
	}
	return notebookValue(map[string]any{"mistake_id": mistakeID, "knowledge_points": nodes, "warnings": warnings,
		"next_action":     "Read the concept and reviewed prerequisites, study an example, try a short exercise, then return to the original question and an independent check.",
		"mastery_changed": false, "materials_provenance": "personal_note",
		"limits": map[string]int{"knowledge_points": 100, "prerequisites_per_point": 50, "materials_per_point": 50}}), nil
}
