package server

import (
	"bytes"
	"context"
	"encoding/json"
	"reflect"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Decode database rows through the same typed schema before comparing, so omitted
// optional dossier fields and JSON object ordering do not create false collisions.
func notebookBackupEqual[T any](actual []byte, expected T) bool {
	var decoded T
	if json.Unmarshal(actual, &decoded) != nil {
		return false
	}
	normalize := func(v T) any {
		var object map[string]any
		dec := json.NewDecoder(bytes.NewReader(notebookValue(v)))
		dec.UseNumber()
		if dec.Decode(&object) != nil {
			return nil
		}
		delete(object, "updated_at")
		delete(object, "created_at")
		return object
	}
	return reflect.DeepEqual(normalize(decoded), normalize(expected))
}

func notebookRestoreExisting[T any](ctx context.Context, tx pgx.Tx, table, idColumn, id string, expected T) (bool, error) {
	// Only compile-time callers supply identifiers; never accept table names from JSON.
	switch table {
	case "mistakes", "mistake_learning_records", "mistake_attempts", "notebooks", "tags", "review_plans", "review_logs", "notebook_merges", "notebook_study_plans", "priority_learning_documents":
	default:
		return false, notebookInvalid("unsupported backup entity")
	}
	raw, err := notebookJSON(ctx, tx, `SELECT to_jsonb(t) FROM `+table+` t WHERE `+idColumn+`=$1 FOR UPDATE`, id)
	if err == pgx.ErrNoRows {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if !notebookBackupEqual(raw, expected) {
		return true, notebookBackupConflict()
	}
	return true, nil
}

func (s *MistakeServer) notebookRestoreManifest(ctx context.Context, tx pgx.Tx, uid uuid.UUID, b *notebookBackupManifest) (json.RawMessage, error) {
	subjectMap := map[int16]int16{}
	kpMap := map[int64]int64{}
	tagMap := map[string]string{}
	for _, subject := range b.Subjects {
		if subject.ID <= 0 || subject.Name == "" {
			return nil, notebookInvalid("invalid subject metadata")
		}
		var id int16
		if err := tx.QueryRow(ctx, `SELECT id FROM subjects WHERE name=$1`, subject.Name).Scan(&id); err != nil {
			return nil, notebookInvalid("backup subject is not available in this catalog")
		}
		if _, exists := subjectMap[subject.ID]; exists {
			return nil, notebookInvalid("duplicate subject metadata")
		}
		subjectMap[subject.ID] = id
	}
	for _, kp := range b.KnowledgePoints {
		subject, ok := subjectMap[kp.SubjectID]
		if !ok || kp.ID <= 0 || kp.Name == "" {
			return nil, notebookInvalid("invalid knowledge metadata")
		}
		if _, exists := kpMap[kp.ID]; exists {
			return nil, notebookInvalid("duplicate knowledge metadata")
		}
		var ids []int64
		if err := tx.QueryRow(ctx, `SELECT coalesce(array_agg(id),'{}'::bigint[]) FROM knowledge_points
			WHERE subject_id=$1 AND (($2::text IS NOT NULL AND $2<>'' AND code=$2) OR
			(($2::text IS NULL OR $2='') AND name=$3))`, subject, kp.Code, kp.Name).Scan(&ids); err != nil {
			return nil, err
		}
		if len(ids) != 1 {
			return nil, notebookInvalid("missing or ambiguous catalog knowledge point")
		}
		kpMap[kp.ID] = ids[0]
	}
	for _, tag := range b.Tags {
		if tag.UserID == nil {
			var foreign bool
			if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM tags WHERE id=$1 AND user_id IS NOT NULL AND user_id<>$2)`,
				tag.ID, uid).Scan(&foreign); err != nil {
				return nil, err
			}
			if foreign {
				return nil, notebookBackupConflict()
			}
			var ids []string
			if err := tx.QueryRow(ctx, `SELECT coalesce(array_agg(id::text),'{}'::text[]) FROM tags
				WHERE user_id IS NULL AND name=$1 AND type=$2 AND deleted_at IS NULL`, tag.Name, tag.Type).Scan(&ids); err != nil {
				return nil, err
			}
			if len(ids) != 1 {
				return nil, notebookInvalid("missing or ambiguous system tag")
			}
			tagMap[tag.ID] = ids[0]
			continue
		}
		exists, err := notebookRestoreExisting(ctx, tx, "tags", "id", tag.ID, tag)
		if err != nil {
			return nil, err
		}
		if !exists {
			if _, err := tx.Exec(ctx, `INSERT INTO tags(id,user_id,name,type,sort_order,created_at,updated_at,deleted_at)
				VALUES($1,$2,$3,$4,$5,$6,$7,$8)`, tag.ID, uid, tag.Name, tag.Type, tag.SortOrder, tag.CreatedAt, tag.UpdatedAt, tag.DeletedAt); err != nil {
				return nil, err
			}
		}
		tagMap[tag.ID] = tag.ID
	}
	recordMap := map[string]notebookBackupRecord{}
	mistakeMap := map[string]notebookBackupMistake{}
	newMistakes := map[string]bool{}
	touchMistakes := map[string]bool{}
	for _, r := range b.Records {
		recordMap[r.MistakeID] = r
	}
	for _, m := range b.Mistakes {
		subject, ok := subjectMap[m.SubjectID]
		if !ok {
			return nil, notebookInvalid("missing subject metadata")
		}
		m.SubjectID = subject
		mistakeMap[m.ID] = m
		exists, err := notebookRestoreExisting(ctx, tx, "mistakes", "id", m.ID, m)
		if err != nil {
			return nil, err
		}
		if exists {
			continue
		}
		var provenance []byte
		if len(m.Provenance) > 0 {
			provenance = []byte(m.Provenance)
		}
		if _, err := tx.Exec(ctx, `INSERT INTO mistakes
			(id,user_id,subject_id,content,mastery,ocr_status,source,difficulty,created_at,updated_at,deleted_at,archived_at,mastery_changed_at,ocr_result_applied,ocr_confirmed,provenance)
			VALUES($1,$2,$3,$4,$5::mastery_status,$6::ocr_status,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16)`,
			m.ID, uid, m.SubjectID, m.Content, m.Mastery, m.OcrStatus, m.Source, m.Difficulty, m.CreatedAt, m.UpdatedAt, m.DeletedAt, m.ArchivedAt, m.MasteryChangedAt, m.OcrResultApplied, m.OcrConfirmed, provenance); err != nil {
			return nil, err
		}
		// Only freshly created captures can be replaced by the backed-up immutable capture.
		// Existing records are never deleted or overwritten during restore.
		if _, err := tx.Exec(ctx, `DELETE FROM mistake_learning_records WHERE mistake_id=$1 AND user_id=$2`, m.ID, uid); err != nil {
			return nil, err
		}
		r := recordMap[m.ID]
		if _, err := tx.Exec(ctx, `INSERT INTO mistake_learning_records
			(mistake_id,user_id,original_content,dossier,provenance,created_at,updated_at) VALUES($1,$2,$3,$4,$5,$6,$7)`,
			r.MistakeID, uid, r.OriginalContent, notebookValue(r.Dossier), r.Provenance, r.CreatedAt, r.UpdatedAt); err != nil {
			return nil, err
		}
		newMistakes[m.ID] = true
	}
	for _, r := range b.Records {
		if newMistakes[r.MistakeID] {
			continue
		}
		if exists, err := notebookRestoreExisting(ctx, tx, "mistake_learning_records", "mistake_id", r.MistakeID, r); err != nil {
			return nil, err
		} else if !exists {
			return nil, notebookBackupConflict()
		}
	}
	for _, a := range b.Attempts {
		exists, err := notebookRestoreExisting(ctx, tx, "mistake_attempts", "id", a.ID, a)
		if err != nil {
			return nil, err
		}
		if exists {
			continue
		}
		if _, err := tx.Exec(ctx, `INSERT INTO mistake_attempts
			(id,user_id,mistake_id,kind,answer,note,is_correct,independent,hints_used,duration_seconds,created_at)
			VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)`, a.ID, uid, a.MistakeID, a.Kind, a.Answer, a.Note, a.IsCorrect, a.Independent, a.HintsUsed, a.DurationSeconds, a.CreatedAt); err != nil {
			return nil, err
		}
	}
	for _, link := range b.MistakeTags {
		tag, ok := tagMap[link.TagID]
		if !ok {
			return nil, notebookInvalid("missing tag metadata")
		}
		result, err := tx.Exec(ctx, `INSERT INTO mistake_tags(mistake_id,tag_id,deleted_at) VALUES($1,$2,$3)
			ON CONFLICT(mistake_id,tag_id) DO NOTHING`, link.MistakeID, tag, link.DeletedAt)
		if err != nil {
			return nil, err
		}
		if result.RowsAffected() > 0 {
			touchMistakes[link.MistakeID] = true
		}
		var matches bool
		if err := tx.QueryRow(ctx, `SELECT deleted_at IS NOT DISTINCT FROM $3::timestamptz FROM mistake_tags WHERE mistake_id=$1 AND tag_id=$2`, link.MistakeID, tag, link.DeletedAt).Scan(&matches); err != nil {
			return nil, err
		}
		if !matches {
			return nil, notebookBackupConflict()
		}
	}
	for _, link := range b.MistakeKps {
		kp, ok := kpMap[link.KpID]
		if !ok {
			return nil, notebookInvalid("missing knowledge metadata")
		}
		var subject int16
		if err := tx.QueryRow(ctx, `SELECT subject_id FROM knowledge_points WHERE id=$1`, kp).Scan(&subject); err != nil {
			return nil, err
		}
		if subject != mistakeMap[link.MistakeID].SubjectID {
			return nil, notebookInvalid("cross-subject knowledge relationship")
		}
		result, err := tx.Exec(ctx, `INSERT INTO mistake_kps(mistake_id,kp_id,confirmed,deleted_at) VALUES($1,$2,$3,$4)
			ON CONFLICT(mistake_id,kp_id) DO NOTHING`, link.MistakeID, kp, link.Confirmed, link.DeletedAt)
		if err != nil {
			return nil, err
		}
		if result.RowsAffected() > 0 {
			touchMistakes[link.MistakeID] = true
		}
		var matches bool
		if err := tx.QueryRow(ctx, `SELECT confirmed=$3 AND deleted_at IS NOT DISTINCT FROM $4::timestamptz FROM mistake_kps
			WHERE mistake_id=$1 AND kp_id=$2`, link.MistakeID, kp, link.Confirmed, link.DeletedAt).Scan(&matches); err != nil {
			return nil, err
		}
		if !matches {
			return nil, notebookBackupConflict()
		}
	}
	for _, n := range b.Notebooks {
		if n.Filters.SubjectID != 0 {
			subject, ok := subjectMap[n.Filters.SubjectID]
			if !ok {
				return nil, notebookInvalid("unknown smart subject")
			}
			n.Filters.SubjectID = subject
		}
		for i, old := range n.Filters.TagIDs {
			id, ok := tagMap[old]
			if !ok {
				return nil, notebookInvalid("unknown smart tag")
			}
			n.Filters.TagIDs[i] = id
		}
		for i, old := range n.Filters.KpIDs {
			id, ok := kpMap[old]
			if !ok {
				return nil, notebookInvalid("unknown smart knowledge point")
			}
			n.Filters.KpIDs[i] = id
		}
		if n.Filters.KpID != 0 {
			id, ok := kpMap[n.Filters.KpID]
			if !ok {
				return nil, notebookInvalid("unknown smart knowledge point")
			}
			n.Filters.KpID = id
		}
		if err := n.Filters.validateReferences(ctx, tx, uid, true); err != nil {
			return nil, err
		}
		if n.Kind == "manual" && string(notebookValue(n.Filters)) != "{}" {
			return nil, notebookInvalid("manual notebook has filters")
		}
		exists, err := notebookRestoreExisting(ctx, tx, "notebooks", "id", n.ID, n)
		if err != nil {
			return nil, err
		}
		if exists {
			continue
		}
		if _, err := tx.Exec(ctx, `INSERT INTO notebooks(id,user_id,name,kind,filters,created_at,updated_at,deleted_at)
			VALUES($1,$2,$3,$4,$5,$6,$7,$8)`, n.ID, uid, n.Name, n.Kind, notebookValue(n.Filters), n.CreatedAt, n.UpdatedAt, n.DeletedAt); err != nil {
			return nil, err
		}
	}
	for _, link := range b.NotebookMistakes {
		if _, err := tx.Exec(ctx, `INSERT INTO notebook_mistakes(notebook_id,mistake_id) VALUES($1,$2) ON CONFLICT DO NOTHING`, link.NotebookID, link.MistakeID); err != nil {
			return nil, err
		}
	}
	for _, p := range b.ReviewPlans {
		exists, err := notebookRestoreExisting(ctx, tx, "review_plans", "id", p.ID, p)
		if err != nil {
			return nil, err
		}
		if exists {
			continue
		}
		if _, err := tx.Exec(ctx, `INSERT INTO review_plans
			(id,user_id,mistake_id,next_review_at,interval_days,ease_factor,review_count,lapse_count,consecutive_remembered,created_at,updated_at)
			VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)`, p.ID, uid, p.MistakeID, p.NextReviewAt, p.IntervalDays, p.EaseFactor, p.ReviewCount, p.LapseCount, p.ConsecutiveRemembered, p.CreatedAt, p.UpdatedAt); err != nil {
			return nil, err
		}
	}
	for _, l := range b.ReviewLogs {
		var owned bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM review_plans WHERE id=$1 AND user_id=$2 AND mistake_id=$3)`, l.PlanID, uid, l.MistakeID).Scan(&owned); err != nil {
			return nil, err
		}
		if !owned {
			return nil, notebookInvalid("foreign review relationship")
		}
		exists, err := notebookRestoreExisting(ctx, tx, "review_logs", "id", l.ID, l)
		if err != nil {
			return nil, err
		}
		if exists {
			continue
		}
		if _, err := tx.Exec(ctx, `INSERT INTO review_logs(id,plan_id,user_id,mistake_id,grade,duration_ms,reviewed_at)
			VALUES($1,$2,$3,$4,$5::review_grade,$6,$7)`, l.ID, l.PlanID, uid, l.MistakeID, l.Grade, l.DurationMs, l.ReviewedAt); err != nil {
			return nil, err
		}
	}
	for _, p := range b.StudyPlans {
		var plan studyPlan
		if err := json.Unmarshal(p.Payload, &plan); err != nil {
			return nil, notebookInvalid("invalid study payload")
		}
		var object map[string]json.RawMessage
		var request map[string]json.RawMessage
		_ = json.Unmarshal(p.Payload, &object)
		_ = json.Unmarshal(object["request"], &request)
		if request == nil {
			return nil, notebookInvalid("study request required")
		}
		if len(p.CreateRequest) == 0 || string(p.CreateRequest) == "null" {
			p.CreateRequest = notebookValue(request)
		}
		if plan.Request.SubjectID != 0 {
			subject, ok := subjectMap[int16(plan.Request.SubjectID)]
			if !ok {
				return nil, notebookInvalid("unknown study subject")
			}
			request["subject_id"] = notebookValue(subject)
		}
		kps := make([]int64, len(plan.Request.KpIDs))
		for i, old := range plan.Request.KpIDs {
			id, ok := kpMap[old]
			if !ok {
				return nil, notebookInvalid("unknown study knowledge point")
			}
			kps[i] = id
		}
		if len(kps) > 0 {
			request["kp_ids"] = notebookValue(kps)
		}
		object["request"] = notebookValue(request)
		p.Payload = notebookValue(object)
		var create studyRequest
		if err := json.Unmarshal(p.CreateRequest, &create); err != nil {
			return nil, notebookInvalid("invalid immutable study creation request")
		}
		if create.SubjectID != 0 {
			subject, ok := subjectMap[int16(create.SubjectID)]
			if !ok {
				return nil, notebookInvalid("unknown creation subject")
			}
			create.SubjectID = studyInt(subject)
		}
		for i, old := range create.KpIDs {
			kp, ok := kpMap[old]
			if !ok {
				return nil, notebookInvalid("unknown creation knowledge point")
			}
			create.KpIDs[i] = kp
		}
		p.CreateRequest = notebookValue(create)
		exists, err := notebookRestoreExisting(ctx, tx, "notebook_study_plans", "id", p.ID, p)
		if err != nil {
			return nil, err
		}
		if exists {
			continue
		}
		if _, err := tx.Exec(ctx, `INSERT INTO notebook_study_plans(id,user_id,payload,created_at,updated_at,create_request)
				VALUES($1,$2,$3,$4,$5,$6)`, p.ID, uid, p.Payload, p.CreatedAt, p.UpdatedAt, p.CreateRequest); err != nil {
			return nil, err
		}
	}
	if err := notebookRestorePriority(ctx, tx, uid, b, subjectMap, kpMap); err != nil {
		return nil, err
	}
	for _, m := range b.Merges {
		source, target := mistakeMap[m.SourceID], mistakeMap[m.TargetID]
		if source.SubjectID != target.SubjectID || source.ArchivedAt == nil {
			return nil, notebookInvalid("invalid archived merge source")
		}
		exists, err := notebookRestoreExisting(ctx, tx, "notebook_merges", "source_id", m.SourceID, m)
		if err != nil {
			return nil, err
		}
		if exists {
			continue
		}
		var nested bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM notebook_merges
			WHERE source_id=$1 OR target_id=$2)`, m.TargetID, m.SourceID).Scan(&nested); err != nil {
			return nil, err
		}
		if nested {
			return nil, notebookBackupConflict()
		}
		if _, err := tx.Exec(ctx, `INSERT INTO notebook_merges(source_id,target_id,user_id,created_at) VALUES($1,$2,$3,$4)`,
			m.SourceID, m.TargetID, uid, m.CreatedAt); err != nil {
			return nil, err
		}
	}
	for id := range touchMistakes {
		if _, err := tx.Exec(ctx, `UPDATE mistakes SET updated_at=now() WHERE id=$1 AND user_id=$2`, id, uid); err != nil {
			return nil, err
		}
	}
	// Newly restored archived rows need the existing archive event for downstream consumers.
	for id := range newMistakes {
		if mistakeMap[id].ArchivedAt != nil {
			parsed, _ := uuid.Parse(id)
			if err := s.publishArchiveEvent(ctx, tx, uid, parsed, true); err != nil {
				return nil, err
			}
		}
	}
	return notebookValue(map[string]any{"restored": true, "mistakes": len(b.Mistakes), "attempts": len(b.Attempts), "notebooks": len(b.Notebooks), "priority_documents": len(b.PriorityDocuments)}), nil
}
