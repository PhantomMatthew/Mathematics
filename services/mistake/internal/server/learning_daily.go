package server

import (
	"context"
	"encoding/json"
	"fmt"
	"sort"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

type learningDailyTask struct {
	ID               string `json:"id"`
	Kind             string `json:"kind"`
	Title            string `json:"title"`
	Reason           string `json:"reason"`
	EstimatedMinutes int    `json:"estimated_minutes"`
	SubjectID        int16  `json:"subject_id"`
	ResourceID       string `json:"resource_id"`
	ActionPath       string `json:"action_path"`
	EvidenceBasis    string `json:"evidence_basis"`
}

func learningDay(date, zone string) (time.Time, time.Time, error) {
	if zone == "" || zone == "Local" {
		return time.Time{}, time.Time{}, notebookInvalid("explicit IANA time_zone required")
	}
	loc, err := time.LoadLocation(zone)
	if err != nil {
		return time.Time{}, time.Time{}, notebookInvalid("valid IANA time_zone required")
	}
	start, err := time.ParseInLocation("2006-01-02", date, loc)
	if err != nil || start.Format("2006-01-02") != date {
		return time.Time{}, time.Time{}, notebookInvalid("date must be YYYY-MM-DD")
	}
	return start, start.AddDate(0, 0, 1), nil
}

func learningDaily(ctx context.Context, tx pgx.Tx, uid uuid.UUID, payload []byte) (json.RawMessage, error) {
	var req struct {
		Date     string `json:"date"`
		TimeZone string `json:"time_zone"`
		Minutes  *int   `json:"minutes,omitempty"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	budget := 30
	if req.Minutes != nil {
		budget = *req.Minutes
	}
	if budget < 1 || budget > 240 {
		return nil, notebookInvalid("minutes must be 1..240")
	}
	_, end, err := learningDay(req.Date, req.TimeZone)
	if err != nil {
		return nil, err
	}
	tasks := []learningDailyTask{}
	seen := map[string]bool{}
	add := func(t learningDailyTask, key string) {
		if !seen[key] {
			seen[key] = true
			tasks = append(tasks, t)
		}
	}
	rows, err := tx.Query(ctx, `SELECT p.mistake_id::text,m.subject_id FROM review_plans p
		JOIN mistakes m ON m.id=p.mistake_id AND m.user_id=p.user_id
		WHERE p.user_id=$1 AND p.next_review_at<$2 AND m.deleted_at IS NULL AND m.archived_at IS NULL
		AND NOT EXISTS(SELECT 1 FROM notebook_merges n WHERE n.source_id=m.id AND n.user_id=$1)
		ORDER BY p.next_review_at,p.id LIMIT 2001`, uid, end)
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var id string
		var sid int16
		if err := rows.Scan(&id, &sid); err != nil {
			rows.Close()
			return nil, err
		}
		add(learningDailyTask{ID: "review:" + id, Kind: "review", Title: "Review due mistake", Reason: "Review queue due before local day ends", EstimatedMinutes: 5, SubjectID: sid, ResourceID: id, ActionPath: "/mistakes/" + id, EvidenceBasis: "scheduled_review_not_mastery"}, "mistake:"+id)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	rows, err = tx.Query(ctx, `SELECT a.id::text,a.title,COALESCE(ps.subject_id,c.subject_id,0),ps.id::text,ps.total_count
		FROM assignment_students ast JOIN assignments a ON a.id=ast.assignment_id AND a.withdrawn_at IS NULL
		JOIN classes c ON c.id=a.class_id AND c.org_id=a.org_id AND c.archived_at IS NULL
		JOIN orgs o ON o.id=c.org_id AND o.deleted_at IS NULL AND o.archived_at IS NULL
		JOIN class_members cm ON cm.class_id=c.id AND cm.org_id=c.org_id AND cm.user_id=ast.user_id
			AND cm.role='STUDENT' AND cm.suspended_at IS NULL AND cm.stats_consent_at IS NOT NULL
		JOIN org_members om ON om.org_id=c.org_id AND om.user_id=ast.user_id AND om.suspended_at IS NULL
		JOIN practice_sets ps ON ps.id=ast.practice_set_id AND ps.user_id=ast.user_id AND ps.status='READY'
		WHERE ast.user_id=$1 AND ast.status='ASSIGNED' AND ast.anonymized_at IS NULL AND ast.suspended_at IS NULL
		ORDER BY a.due_at NULLS LAST,a.id LIMIT 2001`, uid)
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var id, title, set string
		var sid int16
		var n int
		if err := rows.Scan(&id, &title, &sid, &set, &n); err != nil {
			rows.Close()
			return nil, err
		}
		add(learningDailyTask{ID: "practice:" + set, Kind: "assignment", Title: title, Reason: "Active class assignment with a ready practice set", EstimatedMinutes: dailyPracticeMinutes(n), SubjectID: sid, ResourceID: set, ActionPath: "/practice/" + set, EvidenceBasis: "class_assignment_not_completion"}, "practice:"+set)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	rows, err = tx.Query(ctx, `SELECT id::text,COALESCE(title,'Practice set'),COALESCE(subject_id,0),total_count FROM practice_sets ps
		WHERE user_id=$1 AND status='READY' AND check_request_id IS NULL
		AND NOT EXISTS(SELECT 1 FROM assignment_students ast WHERE ast.practice_set_id=ps.id)
		ORDER BY created_at,id LIMIT 2001`, uid)
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var id, title string
		var sid int16
		var n int
		if err := rows.Scan(&id, &title, &sid, &n); err != nil {
			rows.Close()
			return nil, err
		}
		add(learningDailyTask{ID: "practice:" + id, Kind: "practice", Title: title, Reason: "Ready practice set", EstimatedMinutes: dailyPracticeMinutes(n), SubjectID: sid, ResourceID: id, ActionPath: "/practice/" + id, EvidenceBasis: "ready_resource_not_mastery"}, "practice:"+id)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	rows, err = tx.Query(ctx, `SELECT d.id::text,m.subject_id FROM priority_learning_documents d JOIN mistakes m
		ON m.id=(d.payload->>'mistake_id')::uuid AND m.user_id=d.user_id
		WHERE d.user_id=$1 AND d.kind='check' AND m.deleted_at IS NULL AND m.archived_at IS NULL
		AND COALESCE(d.payload->>'problem_id','')<>'' AND COALESCE(d.payload->>'generation_status','ready')='ready'
		AND (d.payload->>'available_at')::timestamptz<$2 AND (d.payload->'submission' IS NULL OR d.payload->'submission'='null'::jsonb)
		AND (d.payload->'revealed_at' IS NULL OR d.payload->'revealed_at'='null'::jsonb)
		ORDER BY (d.payload->>'available_at')::timestamptz,d.id LIMIT 2001`, uid, end)
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var id string
		var sid int16
		if err := rows.Scan(&id, &sid); err != nil {
			rows.Close()
			return nil, err
		}
		add(learningDailyTask{ID: "check:" + id, Kind: "self_check", Title: "Due independent self-check", Reason: "Recorded check is available before local day ends", EstimatedMinutes: 5, SubjectID: sid, ResourceID: id, ActionPath: "/learning/checks/" + id, EvidenceBasis: "self_check_pending"}, "check:"+id)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	rows, err = tx.Query(ctx, `SELECT p.id::text,p.payload,t.value,m.subject_id FROM notebook_study_plans p
		JOIN pg_timezone_names tz ON tz.name=p.payload->>'time_zone'
		CROSS JOIN LATERAL jsonb_array_elements(COALESCE(p.payload->'tasks','[]'::jsonb)) t(value)
		JOIN mistakes m ON m.id=(t.value->>'mistake_id')::uuid AND m.user_id=p.user_id AND m.deleted_at IS NULL AND m.archived_at IS NULL
		WHERE p.user_id=$1 AND t.value->>'status'='pending'
		AND (t.value->>'date')::date::timestamp AT TIME ZONE tz.name < $2
		ORDER BY t.value->>'date',p.id,t.value->>'id' LIMIT 2001`, uid, end)
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var id string
		var raw, taskRaw []byte
		var sid int16
		if err := rows.Scan(&id, &raw, &taskRaw, &sid); err != nil {
			rows.Close()
			return nil, err
		}
		var plan studyPlan
		var t struct {
			ID               string `json:"id"`
			MistakeID        string `json:"mistake_id"`
			EstimatedMinutes int    `json:"estimated_minutes"`
		}
		if err := json.Unmarshal(raw, &plan); err != nil {
			rows.Close()
			return nil, err
		}
		if err := json.Unmarshal(taskRaw, &t); err != nil {
			rows.Close()
			return nil, err
		}
		if t.EstimatedMinutes < 1 || t.EstimatedMinutes > 60 {
			t.EstimatedMinutes = 5
		}
		add(learningDailyTask{ID: "study:" + id + ":" + t.ID, Kind: "study", Title: plan.Name, Reason: "Open study-plan task", EstimatedMinutes: t.EstimatedMinutes, SubjectID: sid, ResourceID: id, ActionPath: "/study/plans/" + id, EvidenceBasis: "reported_task_not_mastery"}, "mistake:"+t.MistakeID)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	priority := map[string]int{"review": 0, "self_check": 1, "assignment": 2, "study": 3, "practice": 4}
	sort.SliceStable(tasks, func(i, j int) bool { return priority[tasks[i].Kind] < priority[tasks[j].Kind] })
	total := len(tasks)
	if len(tasks) > 2000 {
		tasks = tasks[:2000]
	}
	selected, overflow := []learningDailyTask{}, []learningDailyTask{}
	minutes := 0
	for _, t := range tasks {
		if minutes+t.EstimatedMinutes <= budget {
			selected = append(selected, t)
			minutes += t.EstimatedMinutes
		} else {
			overflow = append(overflow, t)
		}
	}
	uncertainties := []string{"Estimates are suggestions; selecting a budget never completes tasks or proves mastery.", "Only recorded resources are included; assignment deadlines are never invented.", "Legacy study tasks without a recorded date and valid time zone cannot be scheduled; inspect their plan directly.", "This is a current-resource plan for the selected date, not a historical snapshot."}
	if total > 2000 {
		uncertainties = append(uncertainties, fmt.Sprintf("Large inbox: first 2000 of at least %d deduplicated resources shown; per-source safety limits also apply.", total))
	}
	return notebookValue(map[string]any{"date": req.Date, "time_zone": req.TimeZone, "budget_minutes": budget, "tasks": selected, "scheduled_minutes": minutes, "overflow": overflow, "uncertainties": uncertainties}), nil
}

func dailyPracticeMinutes(n int) int {
	if n < 1 {
		return 5
	}
	if n > 48 {
		return 240
	}
	return n * 5
}
