package server

import (
	"context"
	"encoding/json"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Each row is an activity, not a mastery assertion. Owner-entered correctness is
// deliberately separate from objective practice grading and check eligibility.
const learningActivitySQL = `WITH events AS (
	SELECT a.created_at AS at,m.subject_id,'attempt' AS kind,'reported' AS evidence,a.is_correct
	FROM mistake_attempts a JOIN mistakes m ON m.id=a.mistake_id AND m.user_id=a.user_id AND m.deleted_at IS NULL
	WHERE a.user_id=$1
	UNION ALL SELECT (h->>'at')::timestamptz,m.subject_id,'study_task','reported',NULL::boolean
	FROM notebook_study_plans p CROSS JOIN LATERAL jsonb_array_elements(COALESCE(p.payload->'completion_history','[]'::jsonb)) h
	JOIN mistakes m ON m.id=(h->>'mistake_id')::uuid AND m.user_id=p.user_id AND m.deleted_at IS NULL
	WHERE p.user_id=$1 AND h->>'completed'='true'
	UNION ALL SELECT l.reviewed_at,m.subject_id,'review','reported',NULL::boolean
	FROM review_logs l JOIN mistakes m ON m.id=l.mistake_id AND m.user_id=l.user_id AND m.deleted_at IS NULL WHERE l.user_id=$1
	UNION ALL SELECT a.attempted_at,COALESCE(p.subject_id,0),'practice',
		CASE WHEN a.graded_by='AUTO' AND NOT a.reported THEN 'objective' ELSE 'reported' END,a.is_correct
	FROM practice_attempts a JOIN practice_items i ON i.id=a.item_id JOIN practice_sets p ON p.id=i.set_id AND p.user_id=a.user_id WHERE a.user_id=$1
	UNION ALL SELECT d.created_at,COALESCE(m.subject_id,(paper.payload->>'subject_id')::smallint,0),'work',
		CASE WHEN EXISTS(SELECT 1 FROM learning_coordination lc WHERE lc.work_id=d.id AND lc.kind='companion')
			OR EXISTS(SELECT 1 FROM learning_coordination_archives a WHERE a.user_id=d.user_id AND a.snapshot->>'work_id'=d.id::text AND a.snapshot->>'kind'='companion')
			THEN 'parent_assisted' ELSE 'reported' END,NULL::boolean
	FROM priority_learning_documents d LEFT JOIN mistakes m ON m.id=NULLIF(d.payload->>'mistake_id','')::uuid AND m.user_id=d.user_id
	LEFT JOIN priority_learning_documents paper ON paper.id=NULLIF(d.payload->>'paper_id','')::uuid AND paper.user_id=d.user_id AND paper.kind='paper'
	WHERE d.user_id=$1 AND d.kind='work' AND (m.id IS NULL OR m.deleted_at IS NULL)
	UNION ALL SELECT (d.payload->'submission'->>'submitted_at')::timestamptz,m.subject_id,'self_check',
		CASE WHEN d.id=ANY($4::uuid[]) THEN 'objective_self_check' ELSE 'self_check' END,
		(d.payload->'submission'->>'is_correct')::boolean
	FROM priority_learning_documents d JOIN mistakes m ON m.id=(d.payload->>'mistake_id')::uuid AND m.user_id=d.user_id AND m.deleted_at IS NULL
	WHERE d.user_id=$1 AND d.kind='check' AND d.payload->'submission' IS NOT NULL AND d.payload->'submission'<>'null'::jsonb
), filtered AS (SELECT * FROM events WHERE at>=(date_trunc('day',now() AT TIME ZONE 'UTC')-(($2::int-1)*interval '1 day')) AT TIME ZONE 'UTC'
	AND at<=now() AND ($3::smallint=0 OR subject_id=$3)) `

func learningProgress(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	var req struct {
		Days      int   `json:"days,omitempty"`
		SubjectID int16 `json:"subject_id,omitempty"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	if req.Days == 0 {
		req.Days = 30
	}
	if (req.Days != 7 && req.Days != 30 && req.Days != 90) || req.SubjectID < 0 {
		return nil, notebookInvalid("days must be 7,30,90 and subject_id nonnegative")
	}
	objectiveChecks, err := learningObjectiveChecks(ctx, tx, uid, req.Days)
	if err != nil {
		return nil, err
	}
	counts, err := notebookRows(ctx, tx, learningActivitySQL+`SELECT jsonb_build_object('kind',kind,'evidence_basis',evidence,'completed',count(*),
		'correct',count(*) FILTER(WHERE is_correct=true),'assessed',count(is_correct)) FROM filtered GROUP BY kind,evidence ORDER BY kind,evidence`, uid, req.Days, req.SubjectID, objectiveChecks)
	if err != nil {
		return nil, err
	}
	subjects, err := notebookRows(ctx, tx, learningActivitySQL+`, activity AS (
		SELECT subject_id,count(*) AS completed,count(*) FILTER(WHERE evidence='reported') AS reported,
		count(*) FILTER(WHERE evidence IN ('objective','objective_self_check')) AS objective,
		count(*) FILTER(WHERE kind='self_check') AS self_check,count(*) FILTER(WHERE evidence='parent_assisted') AS parent_assisted
		FROM filtered GROUP BY subject_id), inventory AS (
		SELECT m.subject_id,count(*) AS mistake_count FROM mistakes m WHERE m.user_id=$1 AND m.deleted_at IS NULL AND m.archived_at IS NULL
		AND ($3::smallint=0 OR m.subject_id=$3) AND NOT EXISTS(SELECT 1 FROM notebook_merges n WHERE n.source_id=m.id AND n.user_id=$1)
		GROUP BY m.subject_id)
		SELECT jsonb_build_object('subject_id',COALESCE(a.subject_id,i.subject_id),'subject_name',COALESCE(s.name,'Unspecified'),
		'completed',COALESCE(a.completed,0),'reported',COALESCE(a.reported,0),'objective',COALESCE(a.objective,0),
		'self_check',COALESCE(a.self_check,0),'parent_assisted',COALESCE(a.parent_assisted,0),'mistake_count',COALESCE(i.mistake_count,0))
		FROM activity a FULL JOIN inventory i ON i.subject_id=a.subject_id
		LEFT JOIN subjects s ON s.id=COALESCE(a.subject_id,i.subject_id) ORDER BY COALESCE(a.subject_id,i.subject_id)`, uid, req.Days, req.SubjectID, objectiveChecks)
	if err != nil {
		return nil, err
	}
	trends, err := notebookRows(ctx, tx, learningActivitySQL+`SELECT jsonb_build_object('date',day::date::text,'completed',count(f.at),
		'objective',count(f.at) FILTER(WHERE evidence IN ('objective','objective_self_check')),
		'reported',count(f.at) FILTER(WHERE evidence='reported'),'self_check',count(f.at) FILTER(WHERE kind='self_check'))
		FROM generate_series((now() AT TIME ZONE 'UTC')::date-($2::int-1),(now() AT TIME ZONE 'UTC')::date,interval '1 day') day
		LEFT JOIN filtered f ON (f.at AT TIME ZONE 'UTC')::date=day::date GROUP BY day ORDER BY day`, uid, req.Days, req.SubjectID, objectiveChecks)
	if err != nil {
		return nil, err
	}

	pending, err := notebookJSON(ctx, tx, `SELECT jsonb_build_object(
		'reviews',(SELECT count(*) FROM review_plans p JOIN mistakes m ON m.id=p.mistake_id AND m.user_id=p.user_id WHERE p.user_id=$1 AND p.next_review_at<=now() AND m.deleted_at IS NULL AND m.archived_at IS NULL AND ($2::smallint=0 OR m.subject_id=$2)
			AND NOT EXISTS(SELECT 1 FROM notebook_merges n WHERE n.source_id=m.id AND n.user_id=$1)),
		'practice',(SELECT count(*) FROM practice_sets p WHERE user_id=$1 AND status IN ('READY','IN_PROGRESS') AND check_request_id IS NULL AND ($2::smallint=0 OR subject_id=$2)
			AND (NOT EXISTS(SELECT 1 FROM assignment_students link WHERE link.practice_set_id=p.id) OR EXISTS(
				SELECT 1 FROM assignment_students ast JOIN assignments a ON a.id=ast.assignment_id AND a.withdrawn_at IS NULL
				JOIN classes c ON c.id=a.class_id AND c.org_id=a.org_id AND c.archived_at IS NULL
				JOIN orgs o ON o.id=c.org_id AND o.deleted_at IS NULL AND o.archived_at IS NULL
				JOIN class_members cm ON cm.class_id=c.id AND cm.org_id=c.org_id AND cm.user_id=ast.user_id
					AND cm.role='STUDENT' AND cm.suspended_at IS NULL AND cm.stats_consent_at IS NOT NULL
				JOIN org_members om ON om.org_id=c.org_id AND om.user_id=ast.user_id AND om.suspended_at IS NULL
				WHERE ast.practice_set_id=p.id AND ast.user_id=$1 AND ast.status='ASSIGNED' AND ast.anonymized_at IS NULL AND ast.suspended_at IS NULL))),
		'study_tasks',(SELECT count(*) FROM notebook_study_plans p CROSS JOIN LATERAL jsonb_array_elements(COALESCE(p.payload->'tasks','[]'::jsonb)) t
		 JOIN mistakes m ON m.id=(t->>'mistake_id')::uuid AND m.user_id=p.user_id AND m.deleted_at IS NULL WHERE p.user_id=$1 AND t->>'status'='pending' AND ($2::smallint=0 OR m.subject_id=$2)),
		'reported_study_tasks_completed',(SELECT count(*) FROM notebook_study_plans p CROSS JOIN LATERAL jsonb_array_elements(COALESCE(p.payload->'tasks','[]'::jsonb)) t
		 JOIN mistakes m ON m.id=(t->>'mistake_id')::uuid AND m.user_id=p.user_id AND m.deleted_at IS NULL WHERE p.user_id=$1 AND t->>'status'='done' AND ($2::smallint=0 OR m.subject_id=$2)),
		'self_checks',(SELECT count(*) FROM priority_learning_documents d JOIN mistakes m ON m.id=(d.payload->>'mistake_id')::uuid AND m.user_id=d.user_id AND m.deleted_at IS NULL
		 WHERE d.user_id=$1 AND d.kind='check' AND (d.payload->'submission' IS NULL OR d.payload->'submission'='null'::jsonb) AND ($2::smallint=0 OR m.subject_id=$2)))`, uid, req.SubjectID)
	if err != nil {
		return nil, err
	}
	weak, err := notebookRows(ctx, tx, `SELECT jsonb_build_object('kp_id',k.id,'name',k.name,'subject_id',k.subject_id,'mistake_count',count(DISTINCT m.id),
		'evidence_basis','owner_confirmed_kp_link_not_mastery')
		FROM mistake_kps mk JOIN mistakes m ON m.id=mk.mistake_id AND m.user_id=$1 AND m.deleted_at IS NULL AND m.archived_at IS NULL
		JOIN knowledge_points k ON k.id=mk.kp_id AND NOT k.deprecated
		WHERE mk.confirmed AND mk.deleted_at IS NULL AND ($2::smallint=0 OR m.subject_id=$2)
		AND NOT EXISTS(SELECT 1 FROM notebook_merges n WHERE n.source_id=m.id AND n.user_id=$1)
		GROUP BY k.id ORDER BY count(DISTINCT m.id) DESC,k.id LIMIT 100`, uid, req.SubjectID)
	if err != nil {
		return nil, err
	}
	recommendations := []map[string]any{{"source": "recorded_activity", "reason": "Use objective grading, independent checks and delayed retries together; task completion and time spent are not mastery.", "action_path": "/notebook"}}
	if len(weak) > 0 {
		recommendations = append(recommendations, map[string]any{"source": "owner_confirmed_kp_links", "reason": "Review concepts attached to your confirmed mistake links, then try an independent self-check.", "action_path": "/notebook"})
	}
	var pendingView map[string]any
	if err := json.Unmarshal(pending, &pendingView); err != nil {
		return nil, err
	}
	reportedCompleted := pendingView["reported_study_tasks_completed"]
	delete(pendingView, "reported_study_tasks_completed")
	result := map[string]any{"window_days": req.Days, "subject_id": req.SubjectID, "completed": counts, "pending": pendingView, "subjects": subjects,
		"reported_study_completion_snapshot": map[string]any{"count": reportedCompleted, "window": "current_plan_status_all_time", "evidence_basis": "reported_not_mastery"},
		"weak_confirmed_kps":                 weak, "daily_trends": trends, "trend_time_zone": "UTC", "recommendations": recommendations,
		"uncertainties": []string{"Reported correctness and completion are not objective mastery evidence.", "Parent-assisted work is never independent evidence.", "Missing records mean unknown, not zero ability.", "Study completion trends use timestamped actions only; older status-only history remains a separate snapshot."}, "mastery_changed": false}
	if op == "learning.diagnosis.get" {
		links, err := notebookRows(ctx, tx, `SELECT DISTINCT jsonb_build_object('kp_id',e.to_kp,'prerequisite_id',e.from_kp,'name',k.name,'reviewed',true,'source','reviewed_knowledge_graph')
			FROM knowledge_edges e JOIN knowledge_points k ON k.id=e.from_kp AND NOT k.deprecated
			JOIN mistake_kps mk ON mk.kp_id=e.to_kp AND mk.confirmed AND mk.deleted_at IS NULL
			JOIN mistakes m ON m.id=mk.mistake_id AND m.user_id=$1 AND m.deleted_at IS NULL AND m.archived_at IS NULL
			WHERE e.type='PREREQUISITE' AND e.reviewed AND ($2::smallint=0 OR m.subject_id=$2) LIMIT 200`, uid, req.SubjectID)
		if err != nil {
			return nil, err
		}
		causes, err := notebookRows(ctx, tx, `SELECT jsonb_build_object('code',cause->>'code','count',count(*),'evidence_basis','owner_confirmed_cause')
			FROM mistake_learning_records r JOIN mistakes m ON m.id=r.mistake_id AND m.user_id=r.user_id AND m.deleted_at IS NULL
			CROSS JOIN LATERAL jsonb_array_elements(COALESCE(r.dossier->'causes','[]'::jsonb)) cause
			WHERE r.user_id=$1 AND cause->>'confirmed'='true' AND ($2::smallint=0 OR m.subject_id=$2) GROUP BY cause->>'code' ORDER BY cause->>'code'`, uid, req.SubjectID)
		if err != nil {
			return nil, err
		}
		confidence, err := notebookJSON(ctx, tx, `WITH observations AS (
			SELECT CASE WHEN lc.id IS NOT NULL THEN (lc.payload->>'reported_confidence')::numeric
				WHEN archive.id IS NOT NULL THEN CASE WHEN jsonb_typeof(archive.snapshot->'payload'->'reported_confidence')='number'
					THEN CASE WHEN (archive.snapshot->'payload'->>'reported_confidence')::numeric BETWEEN 0 AND 100
					THEN (archive.snapshot->'payload'->>'reported_confidence')::numeric END END
				ELSE (d.payload->>'confidence')::numeric END AS confidence,d.payload->>'independent'='true' AS independent
			FROM priority_learning_documents d LEFT JOIN mistakes m ON m.id=NULLIF(d.payload->>'mistake_id','')::uuid AND m.user_id=d.user_id
			LEFT JOIN priority_learning_documents p ON p.id=NULLIF(d.payload->>'paper_id','')::uuid AND p.user_id=d.user_id AND p.kind='paper'
			LEFT JOIN learning_coordination lc ON lc.work_id=d.id AND lc.user_id=d.user_id AND lc.kind='companion'
			LEFT JOIN LATERAL (SELECT a.id,a.snapshot FROM learning_coordination_archives a WHERE a.user_id=d.user_id
				AND a.snapshot->>'work_id'=d.id::text AND a.snapshot->>'kind'='companion' ORDER BY a.id LIMIT 1) archive ON true
			WHERE d.user_id=$1 AND d.kind='work' AND (m.id IS NULL OR m.deleted_at IS NULL)
			AND ($2::smallint=0 OR COALESCE(m.subject_id,(p.payload->>'subject_id')::smallint)=$2))
			SELECT jsonb_build_object('total_work_count',count(*),'reported_work_count',count(confidence),'mean_reported_confidence',avg(confidence),
			'independent_report_count',count(*) FILTER(WHERE independent AND confidence IS NOT NULL),'window','all_time_recorded_work','evidence_basis','reported_confidence_not_accuracy') FROM observations`, uid, req.SubjectID)
		if err != nil {
			return nil, err
		}
		var grade *int16
		if err := tx.QueryRow(ctx, `SELECT grade FROM users WHERE id=$1`, uid).Scan(&grade); err != nil {
			return nil, err
		}
		minutes := 20
		if grade != nil {
			if *grade <= 6 {
				minutes = 15
			} else if *grade >= 10 {
				minutes = 30
			}
		}
		result["prerequisite_links"] = links
		result["confirmed_causes"] = causes
		result["confidence"] = confidence
		result["suggested_workload"] = map[string]any{"minutes": minutes, "grade": grade, "source": "grade_based_optional_starting_point", "user_adjustable": true}
	}
	return notebookValue(result), nil
}
