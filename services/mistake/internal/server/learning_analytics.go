package server

import (
	"context"
	"encoding/json"
	"errors"
	"sort"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

const analyticsSourceLimit = 200
const analyticsPolicy = "in-app-v1"

type analyticsPreferences struct {
	Enabled                     bool   `json:"enabled"`
	Revision                    int64  `json:"revision"`
	PolicyVersion               string `json:"policy_version"`
	RetentionDays               int    `json:"retention_days"`
	RawEventsCollected          bool   `json:"raw_events_collected"`
	EventsPolicyVersion         string `json:"events_policy_version"`
	SemanticEventsEnabled       bool   `json:"semantic_events_enabled"`
	MnemonicRecallPolicyVersion string `json:"mnemonic_recall_policy_version"`
	MnemonicRecallsEnabled      bool   `json:"mnemonic_recalls_enabled"`
}

func analyticsLoadPreferences(ctx context.Context, tx pgx.Tx, uid uuid.UUID) (analyticsPreferences, error) {
	p := analyticsPreferences{PolicyVersion: analyticsPolicy, RetentionDays: 90}
	err := tx.QueryRow(ctx, `SELECT enabled,revision,events_policy_version,mnemonic_recall_policy_version FROM learning_analytics_preferences WHERE user_id=$1 FOR UPDATE`, uid).Scan(&p.Enabled, &p.Revision, &p.EventsPolicyVersion, &p.MnemonicRecallPolicyVersion)
	if errors.Is(err, pgx.ErrNoRows) {
		err = nil
	}
	if !p.Enabled {
		p.EventsPolicyVersion = ""
		p.MnemonicRecallPolicyVersion = ""
	}
	p.SemanticEventsEnabled = p.Enabled && p.EventsPolicyVersion == semanticEventsPolicy
	p.MnemonicRecallsEnabled = p.Enabled && p.MnemonicRecallPolicyVersion == mnemonicRecallPolicy
	p.RawEventsCollected = p.SemanticEventsEnabled || p.MnemonicRecallsEnabled
	return p, err
}

func analyticsRevisionConflict() error {
	return status.Error(codes.Aborted, "REVISION_CONFLICT: reload current preferences")
}

func learningAnalyticsOperation(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte, now time.Time) (json.RawMessage, error) {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	if err := coordinationOwner(ctx, uid); err != nil {
		return nil, err
	}
	p, err := analyticsLoadPreferences(ctx, tx, uid)
	if err != nil {
		return nil, err
	}
	switch op {
	case "learning.analytics.preferences.get", "learning.analytics.delete":
		if err := notebookDecode(payload, &struct{}{}); err != nil {
			return nil, err
		}
		if op == "learning.analytics.delete" {
			_, err = tx.Exec(ctx, `INSERT INTO learning_analytics_preferences(user_id,enabled,revision) VALUES($1,false,1)
				ON CONFLICT(user_id) DO UPDATE SET enabled=false,events_policy_version='',mnemonic_recall_policy_version='',revision=learning_analytics_preferences.revision+1,updated_at=$2`, uid, now)
			if err != nil {
				return nil, err
			}
			p, err = analyticsLoadPreferences(ctx, tx, uid)
		}
		return notebookValue(p), err
	case "learning.analytics.preferences.update":
		var req struct {
			Enabled                     *bool   `json:"enabled"`
			ExpectedRevision            *int64  `json:"expected_revision"`
			EventsPolicyVersion         *string `json:"events_policy_version,omitempty"`
			MnemonicRecallPolicyVersion *string `json:"mnemonic_recall_policy_version,omitempty"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if req.Enabled == nil || req.ExpectedRevision == nil || *req.ExpectedRevision < 0 {
			return nil, notebookInvalid("enabled and nonnegative expected_revision required")
		}
		if *req.ExpectedRevision != p.Revision {
			return nil, analyticsRevisionConflict()
		}
		policy := p.EventsPolicyVersion
		if req.EventsPolicyVersion != nil {
			policy = *req.EventsPolicyVersion
			if policy != "" && policy != semanticEventsPolicy {
				return nil, notebookInvalid("unsupported events_policy_version")
			}
		}
		mnemonicPolicy := p.MnemonicRecallPolicyVersion
		if req.MnemonicRecallPolicyVersion != nil {
			mnemonicPolicy = *req.MnemonicRecallPolicyVersion
			if mnemonicPolicy != "" && mnemonicPolicy != mnemonicRecallPolicy {
				return nil, notebookInvalid("unsupported mnemonic_recall_policy_version")
			}
		}
		if !*req.Enabled {
			policy = ""
			mnemonicPolicy = ""
		}
		if *req.Enabled != p.Enabled || policy != p.EventsPolicyVersion || mnemonicPolicy != p.MnemonicRecallPolicyVersion {
			_, err = tx.Exec(ctx, `INSERT INTO learning_analytics_preferences(user_id,enabled,revision,updated_at,events_policy_version,mnemonic_recall_policy_version) VALUES($1,$2,1,$3,$4,$5)
				ON CONFLICT(user_id) DO UPDATE SET enabled=$2,revision=learning_analytics_preferences.revision+1,updated_at=$3,events_policy_version=$4,mnemonic_recall_policy_version=$5`, uid, *req.Enabled, now, policy, mnemonicPolicy)
			if err != nil {
				return nil, err
			}
			p, err = analyticsLoadPreferences(ctx, tx, uid)
		}
		return notebookValue(p), err
	case "learning.analytics.get":
		var req struct {
			Days int `json:"days,omitempty"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if req.Days == 0 {
			req.Days = 30
		}
		if req.Days != 7 && req.Days != 30 && req.Days != 90 {
			return nil, notebookInvalid("days must be 7,30,90")
		}
		if !p.Enabled {
			return notebookValue(analyticsDisabled(req.Days)), nil
		}
		result, err := analyticsBuild(ctx, tx, uid, now.AddDate(0, 0, -req.Days), now, now, req.Days)
		return notebookValue(result), err
	case "learning.analytics.events.record", "learning.analytics.events.list":
		return learningSemanticEvents(ctx, tx, uid, p, op, payload, now)
	case "learning.mnemonic.recall", "learning.mnemonic.recall.summary":
		return learningMnemonicRecalls(ctx, tx, uid, p, op, payload, now)
	case "learning.analytics.feedback":
		if !p.Enabled {
			return nil, status.Error(codes.FailedPrecondition, "optional learning analytics are disabled")
		}
		return analyticsFeedback(ctx, tx, uid, payload, now)
	case "learning.analytics.feedback.list":
		var req struct {
			Limit  int    `json:"limit,omitempty"`
			Cursor string `json:"cursor,omitempty"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		q := notebookQuery{Limit: req.Limit, Cursor: req.Cursor}
		if err := q.validate(false); err != nil {
			return nil, err
		}
		if q.Limit > 50 {
			return nil, notebookInvalid("feedback list limit must be at most 50")
		}
		items := []json.RawMessage{}
		if p.Enabled {
			items, err = notebookRows(ctx, tx, `SELECT jsonb_build_object('id',id,'recommendation_id',recommendation_id,
				'response',response,'note',note,'created_at',created_at) FROM learning_analytics_feedback
				WHERE user_id=$1 AND created_at >= $2 AND ($3='' OR id>NULLIF($3,'')::uuid) ORDER BY id LIMIT $4`,
				uid, now.AddDate(0, 0, -90), q.Cursor, q.Limit+1)
			if err != nil {
				return nil, err
			}
		}
		next := ""
		if len(items) > q.Limit {
			var last struct {
				ID string `json:"id"`
			}
			_ = json.Unmarshal(items[q.Limit-1], &last)
			next, items = last.ID, items[:q.Limit]
		}
		if items == nil {
			items = []json.RawMessage{}
		}
		return notebookValue(map[string]any{"items": items, "next_cursor": next}), nil
	default:
		return learningReportOperation(ctx, tx, uid, p.Enabled, op, payload, now)
	}
}

type analyticsEvidence struct {
	ID            string    `json:"id"`
	Kind          string    `json:"kind"`
	SourceID      string    `json:"source_id"`
	SourceKind    string    `json:"source_kind"`
	At            time.Time `json:"at"`
	EvidenceBasis string    `json:"evidence_basis"`
	MistakeID     string    `json:"mistake_id,omitempty"`
	IsCorrect     *bool     `json:"is_correct,omitempty"`
	Independent   bool      `json:"independent"`
	HintsUsed     bool      `json:"hints_used"`
	Eligible      bool      `json:"eligible"`
}

type analyticsFinding struct {
	ID            string   `json:"id"`
	Code          string   `json:"code"`
	Reason        string   `json:"reason"`
	EvidenceIDs   []string `json:"evidence_ids"`
	Uncertainties []string `json:"uncertainties"`
}

type analyticsAction struct {
	Kind string `json:"kind"`
	ID   string `json:"id,omitempty"`
}

type analyticsRecommendation struct {
	ID            string          `json:"id"`
	Kind          string          `json:"kind"`
	Title         string          `json:"title"`
	Reason        string          `json:"reason"`
	EvidenceIDs   []string        `json:"evidence_ids"`
	Action        analyticsAction `json:"action"`
	Uncertainties []string        `json:"uncertainties"`
	Status        string          `json:"status"`
}

type analyticsCoverage struct {
	WindowStart   time.Time `json:"window_start"`
	WindowEnd     time.Time `json:"window_end"`
	LoadedRecords int       `json:"loaded_records"`
	Limit         int       `json:"limit"`
	Truncated     bool      `json:"truncated"`
	Scope         string    `json:"scope"`
}

type analyticsResult struct {
	Enabled         bool                      `json:"enabled"`
	Status          string                    `json:"status"`
	WindowDays      int                       `json:"window_days"`
	Evidence        []analyticsEvidence       `json:"evidence"`
	Findings        []analyticsFinding        `json:"findings"`
	Recommendations []analyticsRecommendation `json:"recommendations"`
	Uncertainties   []string                  `json:"uncertainties"`
	MasteryChanged  bool                      `json:"mastery_changed"`
	Coverage        *analyticsCoverage        `json:"coverage,omitempty"`
}

func analyticsDisabled(days int) analyticsResult {
	return analyticsResult{Status: "disabled", WindowDays: days, Evidence: []analyticsEvidence{}, Findings: []analyticsFinding{},
		Recommendations: []analyticsRecommendation{}, Uncertainties: []string{"Optional analysis is disabled; existing learning records and progress APIs are unchanged."}}
}

func analyticsID(uid uuid.UUID, rule, source string) string {
	return uuid.NewSHA1(uid, []byte(analyticsPolicy+":"+rule+":"+source)).String()
}

// Only metadata from the existing business records enters the analysis result.
// Each branch is bounded before union/sort; large accounts are explicitly partial.
const analyticsSourcesSQL = `WITH sources AS (
	(SELECT a.created_at AS at,a.id::text AS id,'attempt' AS source_kind,
		jsonb_build_object('kind',a.kind,'mistake_id',m.id,'is_correct',a.is_correct,
			'independent',a.independent,'hints_used',a.hints_used,'evidence_basis','self_reported') AS metadata
	 FROM mistake_attempts a JOIN mistakes m ON m.id=a.mistake_id AND m.user_id=a.user_id
	 WHERE a.user_id=$1 AND m.deleted_at IS NULL AND m.archived_at IS NULL AND a.created_at >= $2 AND a.created_at < $3
	 AND NOT EXISTS(SELECT 1 FROM notebook_merges n WHERE n.source_id=m.id AND n.user_id=$1)
	 ORDER BY a.created_at DESC,a.id DESC LIMIT 201)
	UNION ALL
	(SELECT d.created_at,d.id::text,d.kind,
		jsonb_build_object('kind','work','mistake_id',d.payload->>'mistake_id',
			'independent',d.payload->'independent','hints_used',d.payload->'hints_used',
			'evidence_basis',CASE
			 WHEN EXISTS(SELECT 1 FROM learning_coordination lc WHERE lc.work_id=d.id AND lc.user_id=d.user_id AND lc.kind='companion') THEN 'parent_assisted'
			 WHEN EXISTS(SELECT 1 FROM learning_coordination_archives a WHERE a.user_id=d.user_id AND a.snapshot->>'work_id'=d.id::text AND a.snapshot->>'kind'='companion') THEN 'restored_unverified_assistance'
			 WHEN d.payload->>'independent' IS DISTINCT FROM 'true' OR d.payload->>'hints_used'='true' THEN 'reported_assisted'
			 ELSE 'self_reported' END)
	 FROM priority_learning_documents d
	 WHERE d.user_id=$1 AND d.kind='work' AND d.created_at >= $2 AND d.created_at < $3
	 AND ((NULLIF(d.payload->>'mistake_id','') IS NOT NULL AND EXISTS(
		SELECT 1 FROM mistakes m WHERE m.id::text=d.payload->>'mistake_id' AND m.user_id=$1 AND m.deleted_at IS NULL AND m.archived_at IS NULL
		AND NOT EXISTS(SELECT 1 FROM notebook_merges n WHERE n.source_id=m.id AND n.user_id=$1)))
	  OR (NULLIF(d.payload->>'mistake_id','') IS NULL AND EXISTS(
		SELECT 1 FROM priority_learning_documents p WHERE p.id::text=d.payload->>'paper_id' AND p.user_id=$1 AND p.kind='paper')))
	 ORDER BY d.created_at DESC,d.id DESC LIMIT 201)
	UNION ALL
	(SELECT COALESCE((d.payload->'submission'->>'submitted_at')::timestamptz,d.created_at),d.id::text,'check',d.payload
	 FROM priority_learning_documents d JOIN mistakes m ON m.id::text=d.payload->>'mistake_id' AND m.user_id=d.user_id
	 WHERE d.user_id=$1 AND d.kind='check' AND m.deleted_at IS NULL AND m.archived_at IS NULL
	 AND COALESCE((d.payload->'submission'->>'submitted_at')::timestamptz,d.created_at) >= $2
	 AND COALESCE((d.payload->'submission'->>'submitted_at')::timestamptz,d.created_at) < $3
	 AND NOT EXISTS(SELECT 1 FROM notebook_merges n WHERE n.source_id=m.id AND n.user_id=$1)
	 ORDER BY 1 DESC,d.id DESC LIMIT 201)
	UNION ALL
	(SELECT p.next_review_at,p.id::text,'review_plan',
		jsonb_build_object('kind','review_due','mistake_id',m.id,'evidence_basis','recorded_review_schedule')
	 FROM review_plans p JOIN mistakes m ON m.id=p.mistake_id AND m.user_id=p.user_id
	 WHERE p.user_id=$1 AND m.deleted_at IS NULL AND m.archived_at IS NULL
	 AND p.next_review_at >= $2 AND p.next_review_at < $3
	 AND NOT EXISTS(SELECT 1 FROM notebook_merges n WHERE n.source_id=m.id AND n.user_id=$1)
	 ORDER BY p.next_review_at DESC,p.id DESC LIMIT 201)
	UNION ALL
	(SELECT e.recorded_at,e.id::text,'semantic_event',
		jsonb_build_object('kind',e.kind,'evidence_basis','self_reported_material_open')
	 FROM learning_semantic_events e
	 JOIN priority_learning_documents d ON d.id=e.source_id AND d.user_id=e.user_id AND d.kind='material'
	 JOIN learning_analytics_preferences p ON p.user_id=e.user_id AND p.enabled AND p.events_policy_version='material-open-v1'
	 WHERE e.user_id=$1 AND e.recorded_at >= $2 AND e.recorded_at < $3
	 ORDER BY e.recorded_at DESC,e.id DESC LIMIT 20)
) SELECT at,id,source_kind,metadata FROM sources ORDER BY at DESC,id DESC LIMIT 201`

func analyticsBuild(ctx context.Context, tx pgx.Tx, uid uuid.UUID, start, end, now time.Time, days int) (analyticsResult, error) {
	out := analyticsDisabled(days)
	out.Enabled, out.Status = true, "ready"
	out.Uncertainties = []string{
		"Only existing authorized in-app records are used; missing records are unknown, not zero activity or ability.",
		"Correctness, correction and assistance declarations are self-reported unless explicitly objectively validated.",
		"No mastery, attention, psychological, ability or time-spent inference is made.",
		"Explicitly consented material-open events only record an opening declaration, not reading, completion or learning.",
		"Review schedules are a current snapshot, not historical task-load or completion totals.",
	}
	retentionStart := now.AddDate(0, 0, -90)
	if start.Before(retentionStart) {
		start = retentionStart
		out.Uncertainties = append(out.Uncertainties, "Older source dates are outside the fixed 90-day analysis window.")
	}
	out.Coverage = &analyticsCoverage{WindowStart: start, WindowEnd: end, Limit: analyticsSourceLimit, Scope: "authorized_recorded_sources_only"}
	if _, err := tx.Exec(ctx, `SELECT set_config('statement_timeout','5000',true)`); err != nil {
		return out, err
	}
	rows, err := tx.Query(ctx, analyticsSourcesSQL, uid, start, end)
	if err != nil {
		return out, err
	}
	type source struct {
		e   analyticsEvidence
		raw []byte
	}
	sources := []source{}
	for rows.Next() {
		var v source
		if err := rows.Scan(&v.e.At, &v.e.SourceID, &v.e.SourceKind, &v.raw); err != nil {
			rows.Close()
			return out, err
		}
		sources = append(sources, v)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return out, err
	}
	if len(sources) > analyticsSourceLimit {
		sources = sources[:analyticsSourceLimit]
		out.Coverage.Truncated = true
		out.Uncertainties = append(out.Uncertainties, "Source limit reached: this is a partial sample, not complete totals; narrow the window.")
	}
	out.Coverage.LoadedRecords = len(sources)
	for _, v := range sources {
		e := v.e
		if e.SourceKind == "check" {
			var check evidenceCheck
			if err := json.Unmarshal(v.raw, &check); err != nil {
				return out, err
			}
			e.Kind, e.MistakeID, e.EvidenceBasis = "independent_check", check.MistakeID, "eligibility_unknown"
			authorized, err := evidenceSourceValid(ctx, tx, uid, check, false)
			if err != nil {
				return out, err
			}
			if !authorized {
				// Invalidated problem authorization is never a cached source.
				continue
			}
			if sub := check.Submission; sub != nil {
				e.Independent, e.HintsUsed, e.IsCorrect = sub.Independent, sub.HintsUsed, sub.IsCorrect
				correct, objective := evidenceObjective(check.Problem, check.ExpectedAnswer, sub.Answer)
				active, err := evidenceSourceActive(ctx, tx, uid, check)
				if err != nil {
					return out, err
				}
				e.Eligible = active && sub.Eligible && sub.GradedBy == "objective" && sub.Independent && !sub.HintsUsed &&
					check.RevealedAt == nil && !sub.SubmittedAt.Before(check.AvailableAt) && !sub.SubmittedAt.After(now) &&
					objective && sub.IsCorrect != nil && *sub.IsCorrect == correct
				e.EvidenceBasis = "self_reported_check_not_independent_evidence"
				if e.Eligible {
					e.EvidenceBasis = "objective_independent_check"
				}
			}
		} else if err := json.Unmarshal(v.raw, &e); err != nil {
			return out, err
		}
		e.ID = analyticsID(uid, "evidence:"+e.SourceKind, e.SourceID)
		out.Evidence = append(out.Evidence, e)
	}
	sort.Slice(out.Evidence, func(i, j int) bool {
		if out.Evidence[i].At.Equal(out.Evidence[j].At) {
			return out.Evidence[i].ID < out.Evidence[j].ID
		}
		return out.Evidence[i].At.Before(out.Evidence[j].At)
	})
	analyticsRules(uid, &out)
	statuses, err := tx.Query(ctx, `SELECT DISTINCT ON(recommendation_id) recommendation_id,response
		FROM learning_analytics_feedback WHERE user_id=$1 AND created_at >= $2
		ORDER BY recommendation_id,created_at DESC,id DESC LIMIT 2001`, uid, retentionStart)
	if err != nil {
		return out, err
	}
	defer statuses.Close()
	feedback := map[string]string{}
	for statuses.Next() {
		var id, response string
		if err := statuses.Scan(&id, &response); err != nil {
			return out, err
		}
		feedback[id] = response
	}
	if err := statuses.Err(); err != nil {
		return out, err
	}
	for i := range out.Recommendations {
		switch feedback[out.Recommendations[i].ID] {
		case "dismiss":
			out.Recommendations[i].Status = "dismissed"
		case "correct":
			out.Recommendations[i].Status = "corrected"
		}
	}
	return out, nil
}

func analyticsRules(uid uuid.UUID, out *analyticsResult) {
	corrections := map[string]analyticsEvidence{}
	checks := map[string][]analyticsEvidence{}
	for _, e := range out.Evidence {
		if e.SourceKind == "check" && e.Eligible {
			checks[e.MistakeID] = append(checks[e.MistakeID], e)
		}
	}
	add := func(code, source, title, reason string, ids []string, action analyticsAction, uncertainty string) {
		if len(out.Recommendations) >= 30 {
			if !strings.Contains(strings.Join(out.Uncertainties, " "), "Recommendation limit") {
				out.Uncertainties = append(out.Uncertainties, "Recommendation limit reached; additional actions may exist.")
			}
			return
		}
		id := analyticsID(uid, code, source)
		out.Findings = append(out.Findings, analyticsFinding{ID: id, Code: code, Reason: reason, EvidenceIDs: ids, Uncertainties: []string{uncertainty}})
		out.Recommendations = append(out.Recommendations, analyticsRecommendation{ID: id, Kind: code, Title: title,
			Reason: reason, EvidenceIDs: ids, Action: action, Uncertainties: []string{uncertainty}, Status: "active"})
	}
	due := []analyticsEvidence{}
	for _, e := range out.Evidence {
		switch {
		case e.SourceKind == "attempt" && e.Kind == "correction":
			corrections[e.MistakeID] = e
		case e.SourceKind == "attempt" && e.Kind == "redo" && e.IsCorrect != nil && !*e.IsCorrect:
			if c, ok := corrections[e.MistakeID]; ok && c.At.Before(e.At) {
				add("reported_recurrence", c.SourceID+":"+e.SourceID, "Review the correction, then try independently",
					"A later redo was reported incorrect after a recorded correction of the same mistake.",
					[]string{c.ID, e.ID}, analyticsAction{Kind: "remediation", ID: e.MistakeID},
					"This is a self-reported recurrence, not an objective diagnosis or a confirmed cause.")
			}
		case e.SourceKind == "work" && e.EvidenceBasis != "self_reported":
			verifiedLater := false
			for _, check := range checks[e.MistakeID] {
				if check.At.After(e.At) {
					verifiedLater = true
					break
				}
			}
			if !verifiedLater {
				action := analyticsAction{Kind: "work", ID: e.SourceID}
				if e.MistakeID != "" {
					action = analyticsAction{Kind: "mistake", ID: e.MistakeID}
				}
				add("assisted_needs_independent_check", e.SourceID, "Try an independent check after assisted work",
					"Assistance is recorded and no later eligible objective independent check was found in this window.",
					[]string{e.ID}, action,
					"Restored assistance is unverified; independent evidence may exist outside this bounded window.")
			}
		case e.SourceKind == "check" && !e.Eligible:
			add("check_eligibility_unknown", e.SourceID, "Use a fresh, unexposed independent check",
				"This check is unsubmitted or does not meet the existing objective independent-evidence criteria.",
				[]string{e.ID}, analyticsAction{Kind: "check", ID: e.SourceID},
				"Unknown or assisted eligibility is not failed mastery; exposed answers cannot certify independence.")
		case e.SourceKind == "review_plan":
			due = append(due, e)
		}
	}
	if len(due) > 0 {
		e := due[0]
		add("review_due", e.SourceID, "Review a scheduled mistake", "An existing review schedule is due in this window.",
			[]string{e.ID}, analyticsAction{Kind: "mistake", ID: e.MistakeID},
			"The schedule is not evidence that the learner forgot or spent any particular time studying.")
	}
	if len(due) >= 8 {
		ids := []string{}
		for _, e := range due[:8] {
			ids = append(ids, e.ID)
		}
		add("review_budget", strings.Join(ids, ":"), "Choose a small review batch",
			"At least eight recorded reviews are due; choose a manageable subset in the daily task view.",
			ids, analyticsAction{Kind: "daily"},
			"This is an optional task-count budget, not detected fatigue, focus, elapsed time or a required break.")
	}
}

func analyticsFeedback(ctx context.Context, tx pgx.Tx, uid uuid.UUID, payload []byte, now time.Time) (json.RawMessage, error) {
	var req struct {
		ID               string `json:"id"`
		RecommendationID string `json:"recommendation_id"`
		Response         string `json:"response"`
		Note             string `json:"note,omitempty"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	id, err := notebookUUID(req.ID)
	if err != nil {
		return nil, err
	}
	if _, err := notebookUUID(req.RecommendationID); err != nil {
		return nil, notebookInvalid("real recommendation_id required")
	}
	if (req.Response != "dismiss" && req.Response != "correct") || utf8.RuneCountInString(req.Note) > 500 {
		return nil, notebookInvalid("response must be dismiss/correct and note at most 500 characters")
	}
	req.ID = id.String()
	// UUID replay is append-only, including response/note. No source supplied by
	// the caller can be promoted to an authorized recommendation.
	var oldRecommendation, oldResponse, oldNote string
	var created time.Time
	err = tx.QueryRow(ctx, `SELECT recommendation_id,response,note,created_at FROM learning_analytics_feedback WHERE id=$1 AND user_id=$2`, id, uid).
		Scan(&oldRecommendation, &oldResponse, &oldNote, &created)
	if err == nil {
		if oldRecommendation != req.RecommendationID || oldResponse != req.Response || oldNote != req.Note {
			return nil, status.Error(codes.AlreadyExists, "feedback UUID already used with different content")
		}
		if created.Before(now.AddDate(0, 0, -90)) {
			return nil, status.Error(codes.NotFound, "feedback expired")
		}
	} else if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	result, buildErr := analyticsBuild(ctx, tx, uid, now.AddDate(0, 0, -90), now, now, 90)
	if buildErr != nil {
		return nil, buildErr
	}
	found := false
	for _, r := range result.Recommendations {
		if r.ID == req.RecommendationID {
			found = true
			break
		}
	}
	if !found {
		return nil, status.Error(codes.NotFound, "current authorized recommendation not found in the bounded 90-day window")
	}
	if errors.Is(err, pgx.ErrNoRows) {
		var n int
		if err := tx.QueryRow(ctx, `SELECT count(*) FROM (SELECT 1 FROM learning_analytics_feedback WHERE user_id=$1 LIMIT 2000) bounded`, uid).Scan(&n); err != nil {
			return nil, err
		}
		if n >= 2000 {
			return nil, status.Error(codes.ResourceExhausted, "feedback quota reached")
		}
		created = now
		if err := tx.QueryRow(ctx, `INSERT INTO learning_analytics_feedback(id,user_id,recommendation_id,response,note,created_at) VALUES($1,$2,$3,$4,$5,$6) RETURNING created_at`,
			id, uid, req.RecommendationID, req.Response, req.Note, created).Scan(&created); err != nil {
			return nil, err
		}
	}
	return notebookValue(map[string]any{"id": req.ID, "recommendation_id": req.RecommendationID, "response": req.Response,
		"note": req.Note, "created_at": created.UTC(), "status": map[string]string{"dismiss": "dismissed", "correct": "corrected"}[req.Response]}), nil
}
