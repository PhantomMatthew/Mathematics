package server

import (
	"bytes"
	"context"
	"encoding/json"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/phantommatthew/mathematics/pkg/competition"
)

// Version 1 is a storage-reference manifest. Asset bytes are packaged by the gateway.
type notebookBackupManifest struct {
	FormatVersion        int                        `json:"format_version"`
	OwnerID              string                     `json:"owner_id"`
	Subjects             []notebookBackupSubject    `json:"subjects"`
	KnowledgePoints      []notebookBackupKP         `json:"knowledge_points"`
	Mistakes             []notebookBackupMistake    `json:"mistakes"`
	Records              []notebookBackupRecord     `json:"records"`
	Attempts             []notebookBackupAttempt    `json:"attempts"`
	Tags                 []notebookBackupTag        `json:"tags"`
	MistakeTags          []notebookBackupTagLink    `json:"mistake_tags"`
	MistakeKps           []notebookBackupKPLink     `json:"mistake_kps"`
	Notebooks            []notebookBackupCollection `json:"notebooks"`
	NotebookMistakes     []notebookBackupMembership `json:"notebook_mistakes"`
	ReviewPlans          []notebookBackupReviewPlan `json:"review_plans"`
	ReviewLogs           []notebookBackupReviewLog  `json:"review_logs"`
	Merges               []notebookBackupMerge      `json:"merges"`
	StudyPlans           []notebookBackupStudyPlan  `json:"study_plans"`
	PriorityDocuments    []priorityDocument         `json:"priority_documents"`
	CoordinationAudit    []json.RawMessage          `json:"coordination_audit,omitempty"`
	CoordinationBoundary string                     `json:"coordination_boundary,omitempty"`
}

type notebookBackupSubject struct {
	ID   int16  `json:"id"`
	Name string `json:"name"`
}
type notebookBackupKP struct {
	ID        int64   `json:"id"`
	SubjectID int16   `json:"subject_id"`
	Code      *string `json:"code"`
	Name      string  `json:"name"`
}
type notebookBackupTimes struct {
	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
}
type notebookBackupMistake struct {
	notebookBackupTimes
	ID               string             `json:"id"`
	UserID           string             `json:"user_id"`
	SubjectID        int16              `json:"subject_id"`
	Content          json.RawMessage    `json:"content"`
	Mastery          string             `json:"mastery"`
	OcrStatus        string             `json:"ocr_status"`
	Source           *string            `json:"source"`
	Difficulty       *int16             `json:"difficulty"`
	DeletedAt        *time.Time         `json:"deleted_at"`
	ArchivedAt       *time.Time         `json:"archived_at"`
	MasteryChangedAt *time.Time         `json:"mastery_changed_at"`
	OcrResultApplied bool               `json:"ocr_result_applied"`
	OcrConfirmed     bool               `json:"ocr_confirmed"`
	Provenance       notebookProvenance `json:"provenance"`
}

// notebookProvenance 把缺失和 JSON null 都当成空出处，避免旧备份和数据库 NULL 被判成冲突。
type notebookProvenance []byte

func (p *notebookProvenance) UnmarshalJSON(b []byte) error {
	trimmed := bytes.TrimSpace(b)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		*p = nil
		return nil
	}
	*p = append((*p)[:0], trimmed...)
	return nil
}

func (p notebookProvenance) MarshalJSON() ([]byte, error) {
	if len(p) == 0 {
		return []byte("null"), nil
	}
	return p, nil
}

func validateMistakeProvenance(raw notebookProvenance) error {
	if len(raw) == 0 {
		return nil
	}
	if _, err := competition.DecodeMistakeProvenance(raw); err != nil {
		return notebookInvalid("invalid mistake provenance")
	}
	return nil
}

type notebookBackupRecord struct {
	notebookBackupTimes
	MistakeID       string          `json:"mistake_id"`
	UserID          string          `json:"user_id"`
	OriginalContent json.RawMessage `json:"original_content"`
	Dossier         notebookDossier `json:"dossier"`
	Provenance      string          `json:"provenance"`
}
type notebookBackupAttempt struct {
	ID              string    `json:"id"`
	UserID          string    `json:"user_id"`
	MistakeID       string    `json:"mistake_id"`
	Kind            string    `json:"kind"`
	Answer          string    `json:"answer"`
	Note            string    `json:"note"`
	IsCorrect       *bool     `json:"is_correct"`
	Independent     bool      `json:"independent"`
	HintsUsed       bool      `json:"hints_used"`
	DurationSeconds int       `json:"duration_seconds"`
	CreatedAt       time.Time `json:"created_at"`
}
type notebookBackupTag struct {
	notebookBackupTimes
	ID        string     `json:"id"`
	UserID    *string    `json:"user_id"`
	Name      string     `json:"name"`
	Type      string     `json:"type"`
	SortOrder int        `json:"sort_order"`
	DeletedAt *time.Time `json:"deleted_at"`
}
type notebookBackupTagLink struct {
	MistakeID string     `json:"mistake_id"`
	TagID     string     `json:"tag_id"`
	DeletedAt *time.Time `json:"deleted_at"`
}
type notebookBackupKPLink struct {
	MistakeID string     `json:"mistake_id"`
	KpID      int64      `json:"kp_id"`
	Confirmed bool       `json:"confirmed"`
	DeletedAt *time.Time `json:"deleted_at"`
}
type notebookBackupCollection struct {
	notebookBackupTimes
	ID        string          `json:"id"`
	UserID    string          `json:"user_id"`
	Name      string          `json:"name"`
	Kind      string          `json:"kind"`
	Filters   notebookFilters `json:"filters"`
	DeletedAt *time.Time      `json:"deleted_at"`
}
type notebookBackupMembership struct {
	NotebookID string `json:"notebook_id"`
	MistakeID  string `json:"mistake_id"`
}
type notebookBackupReviewPlan struct {
	notebookBackupTimes
	ID                    string    `json:"id"`
	UserID                string    `json:"user_id"`
	MistakeID             string    `json:"mistake_id"`
	NextReviewAt          time.Time `json:"next_review_at"`
	IntervalDays          float64   `json:"interval_days"`
	EaseFactor            float64   `json:"ease_factor"`
	ReviewCount           int       `json:"review_count"`
	LapseCount            int       `json:"lapse_count"`
	ConsecutiveRemembered int       `json:"consecutive_remembered"`
}
type notebookBackupReviewLog struct {
	ID         string    `json:"id"`
	PlanID     string    `json:"plan_id"`
	UserID     string    `json:"user_id"`
	MistakeID  string    `json:"mistake_id"`
	Grade      string    `json:"grade"`
	DurationMs *int      `json:"duration_ms"`
	ReviewedAt time.Time `json:"reviewed_at"`
}
type notebookBackupMerge struct {
	SourceID  string    `json:"source_id"`
	TargetID  string    `json:"target_id"`
	UserID    string    `json:"user_id"`
	CreatedAt time.Time `json:"created_at"`
}
type notebookBackupStudyPlan struct {
	notebookBackupTimes
	ID            string          `json:"id"`
	UserID        string          `json:"user_id"`
	Payload       json.RawMessage `json:"payload"`
	CreateRequest json.RawMessage `json:"create_request,omitempty"`
}

func (s *MistakeServer) notebookBackup(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	if op == "backup.restore" {
		var manifest notebookBackupManifest
		if err := notebookDecode(payload, &manifest); err != nil {
			return nil, err
		}
		if err := manifest.validate(uid); err != nil {
			return nil, err
		}
		if err := restoreCoordinationAudit(ctx, tx, uid, manifest.CoordinationAudit); err != nil {
			return nil, err
		}
		return s.notebookRestoreManifest(ctx, tx, uid, &manifest)
	}
	var q notebookQuery
	if err := notebookDecode(payload, &q); err != nil {
		return nil, err
	}
	if err := q.validate(false); err != nil {
		return nil, err
	}
	// Export complete manifests only; a paginated subset cannot safely represent relationships.
	if q.Cursor != "" || q.Q != "" || q.SubjectID != 0 {
		return nil, notebookInvalid("backup exports cannot be filtered")
	}
	queries := map[string]string{
		"subjects": `SELECT to_jsonb(s) - 'sort_order' FROM subjects s WHERE $1::uuid IS NOT NULL ORDER BY id`,
		"knowledge_points": `SELECT jsonb_build_object('id',id,'subject_id',subject_id,'code',code,'name',name)
		 FROM knowledge_points WHERE id IN (SELECT kp_id FROM mistake_kps mk JOIN mistakes m ON m.id=mk.mistake_id WHERE m.user_id=$1)
		 OR id IN (SELECT jsonb_array_elements_text(coalesce(filters->'kp_ids','[]'))::bigint FROM notebooks WHERE user_id=$1)
		 OR id IN (SELECT (filters->>'kp_id')::bigint FROM notebooks WHERE user_id=$1 AND filters ? 'kp_id')
		 OR id IN (SELECT jsonb_array_elements_text(coalesce(payload->'request'->'kp_ids','[]'))::bigint FROM notebook_study_plans WHERE user_id=$1)
		 OR id IN (SELECT jsonb_array_elements_text(coalesce(create_request->'kp_ids','[]'))::bigint FROM notebook_study_plans WHERE user_id=$1)
		 OR id IN (SELECT (payload->>'kp_id')::bigint FROM priority_learning_documents WHERE user_id=$1 AND kind='material') ORDER BY id`,
		"mistakes": `SELECT to_jsonb(m)-'search_vector'-'sync_seq' FROM mistakes m WHERE user_id=$1 ORDER BY id`,
		"records":  `SELECT to_jsonb(r) FROM mistake_learning_records r JOIN mistakes m ON m.id=r.mistake_id WHERE r.user_id=$1 AND m.user_id=$1 ORDER BY r.mistake_id`,
		"attempts": `SELECT to_jsonb(a) FROM mistake_attempts a JOIN mistakes m ON m.id=a.mistake_id WHERE a.user_id=$1 AND m.user_id=$1 ORDER BY a.id`,
		"tags": `SELECT to_jsonb(t)-'sync_seq' FROM tags t WHERE t.user_id=$1 OR (t.user_id IS NULL AND t.id IN
		 (SELECT tag_id FROM mistake_tags mt JOIN mistakes m ON m.id=mt.mistake_id WHERE m.user_id=$1))
		 OR (t.user_id IS NULL AND t.id IN (SELECT jsonb_array_elements_text(coalesce(filters->'tag_ids','[]'))::uuid FROM notebooks WHERE user_id=$1)) ORDER BY id`,
		"mistake_tags": `SELECT to_jsonb(mt)-'sync_seq' FROM mistake_tags mt JOIN mistakes m ON m.id=mt.mistake_id
		 JOIN tags t ON t.id=mt.tag_id WHERE m.user_id=$1 AND (t.user_id=$1 OR t.user_id IS NULL) ORDER BY mt.mistake_id,mt.tag_id`,
		"mistake_kps": `SELECT to_jsonb(mk)-'sync_seq' FROM mistake_kps mk JOIN mistakes m ON m.id=mk.mistake_id WHERE m.user_id=$1 ORDER BY mk.mistake_id,mk.kp_id`,
		"notebooks":   `SELECT to_jsonb(n) FROM notebooks n WHERE user_id=$1 ORDER BY id`,
		"notebook_mistakes": `SELECT to_jsonb(nm) FROM notebook_mistakes nm JOIN notebooks n ON n.id=nm.notebook_id
		 JOIN mistakes m ON m.id=nm.mistake_id WHERE n.user_id=$1 AND m.user_id=$1 ORDER BY nm.notebook_id,nm.mistake_id`,
		"review_plans": `SELECT to_jsonb(p)-'sync_seq' FROM review_plans p JOIN mistakes m ON m.id=p.mistake_id WHERE p.user_id=$1 AND m.user_id=$1 ORDER BY p.id`,
		"review_logs": `SELECT to_jsonb(l)-'sync_seq' FROM review_logs l JOIN review_plans p ON p.id=l.plan_id
		 JOIN mistakes m ON m.id=l.mistake_id WHERE l.user_id=$1 AND p.user_id=$1 AND m.user_id=$1 AND p.mistake_id=l.mistake_id ORDER BY l.id`,
		"merges": `SELECT to_jsonb(nm) FROM notebook_merges nm JOIN mistakes s ON s.id=nm.source_id
		 JOIN mistakes t ON t.id=nm.target_id WHERE nm.user_id=$1 AND s.user_id=$1 AND t.user_id=$1 ORDER BY nm.source_id`,
		"study_plans":        `SELECT to_jsonb(p) FROM notebook_study_plans p WHERE user_id=$1 ORDER BY id`,
		"priority_documents": `SELECT to_jsonb(p) FROM priority_learning_documents p WHERE user_id=$1 ORDER BY id`,
		"coordination_audit": `SELECT snapshot FROM (
			SELECT id,to_jsonb(c) AS snapshot FROM learning_coordination c WHERE user_id=$1
			UNION ALL SELECT a.id,a.snapshot FROM learning_coordination_archives a WHERE a.user_id=$1
			AND NOT EXISTS(SELECT 1 FROM learning_coordination c WHERE c.user_id=$1 AND c.id=a.id)
			) audit ORDER BY id`,
	}
	result := map[string]any{"format_version": 1, "owner_id": uid.String()}
	result["coordination_boundary"] = "Coordination audit is portable unverified history only. Restore does not recreate teacher grants, authenticated feedback, parent attribution, or pending plan proposals; explicit new consent and authenticated actors are required."
	for key, query := range queries {
		items, err := notebookRows(ctx, tx, "SELECT * FROM ("+query+") notebook_export LIMIT 20001", uid)
		if err != nil {
			return nil, err
		}
		if len(items) > 20000 {
			return nil, notebookInvalid("backup exceeds 20000 entities/relationships")
		}
		result[key] = items
	}
	raw := notebookValue(result)
	var manifest notebookBackupManifest
	if err := notebookDecode(raw, &manifest); err != nil {
		return nil, err
	}
	if err := manifest.validate(uid); err != nil {
		return nil, err
	}
	return raw, nil
}

func notebookBackupConflict() error {
	return status.Error(codes.AlreadyExists, "backup UUID/reference conflicts with existing data; nothing restored")
}

func notebookBackupObject(raw json.RawMessage) bool {
	var object map[string]json.RawMessage
	return len(raw) > 0 && json.Unmarshal(raw, &object) == nil && object != nil
}

func (b notebookBackupManifest) validate(uid uuid.UUID) error {
	if b.FormatVersion != 1 {
		return notebookInvalid("unsupported backup format_version")
	}
	if b.OwnerID != uid.String() {
		return status.Error(codes.PermissionDenied, "backup owner must match the authenticated user")
	}
	total := len(b.Subjects) + len(b.KnowledgePoints) + len(b.Mistakes) + len(b.Records) + len(b.Attempts) + len(b.Tags) + len(b.Notebooks) + len(b.ReviewPlans) + len(b.ReviewLogs) + len(b.MistakeTags) + len(b.MistakeKps) + len(b.NotebookMistakes) + len(b.Merges) + len(b.StudyPlans) + len(b.PriorityDocuments) + len(b.CoordinationAudit)
	if total > 20000 {
		return notebookInvalid("backup exceeds 20000 entities/relationships")
	}
	check := func(id, owner string) error {
		if _, err := notebookUUID(id); err != nil {
			return err
		}
		if owner != uid.String() {
			return status.Error(codes.PermissionDenied, "foreign backup entity")
		}
		return nil
	}
	seen := map[string]bool{}
	unique := func(kind, id string) error {
		key := kind + ":" + id
		if seen[key] {
			return notebookInvalid("duplicate backup entity")
		}
		seen[key] = true
		return nil
	}
	mistakes := map[string]bool{}
	records := map[string]bool{}
	books := map[string]string{}
	plans := map[string]string{}
	for _, m := range b.Mistakes {
		if err := check(m.ID, m.UserID); err != nil {
			return err
		}
		if err := unique("mistake", m.ID); err != nil {
			return err
		}
		if !notebookBackupObject(m.Content) || m.SubjectID <= 0 || (m.Mastery != "UNMASTERED" && m.Mastery != "REVIEWING" && m.Mastery != "MASTERED") ||
			(m.OcrStatus != "NONE" && m.OcrStatus != "RECOGNIZING" && m.OcrStatus != "DONE" && m.OcrStatus != "FAILED") ||
			(m.Difficulty != nil && (*m.Difficulty < 1 || *m.Difficulty > 5)) || (m.Source != nil && utf8.RuneCountInString(*m.Source) > 50) ||
			m.CreatedAt.IsZero() || m.UpdatedAt.IsZero() {
			return notebookInvalid("invalid backup mistake")
		}
		var content struct {
			Images []string `json:"images"`
		}
		if json.Unmarshal(m.Content, &content) != nil || len(content.Images) > 100 {
			return notebookInvalid("invalid mistake image references")
		}
		if err := validateMistakeProvenance(m.Provenance); err != nil {
			return err
		}
		mistakes[m.ID] = true
	}
	for _, r := range b.Records {
		if err := check(r.MistakeID, r.UserID); err != nil {
			return err
		}
		if !mistakes[r.MistakeID] || records[r.MistakeID] || !notebookBackupObject(r.OriginalContent) {
			return notebookInvalid("invalid original record relationship")
		}
		if r.Provenance != "captured_at_insert" && r.Provenance != "migration_snapshot" && r.Provenance != "backup" {
			return notebookInvalid("invalid original provenance")
		}
		if err := r.Dossier.validate(); err != nil {
			return err
		}
		if r.Dossier.OriginalAnswer == nil || r.CreatedAt.IsZero() || r.UpdatedAt.IsZero() {
			return notebookInvalid("incomplete original record")
		}
		records[r.MistakeID] = true
	}
	if len(records) != len(mistakes) {
		return notebookInvalid("one immutable record required per mistake")
	}
	for _, a := range b.Attempts {
		if err := check(a.ID, a.UserID); err != nil {
			return err
		}
		if err := unique("attempt", a.ID); err != nil {
			return err
		}
		if !mistakes[a.MistakeID] || a.CreatedAt.IsZero() {
			return notebookInvalid("invalid attempt relationship")
		}
		if err := (notebookAttemptInput{AttemptID: a.ID, Kind: a.Kind, Answer: a.Answer, Note: a.Note, DurationSeconds: a.DurationSeconds}).validate(); err != nil {
			return err
		}
	}
	for _, n := range b.Notebooks {
		if err := check(n.ID, n.UserID); err != nil {
			return err
		}
		if err := unique("notebook", n.ID); err != nil {
			return err
		}
		if utf8.RuneCountInString(n.Name) < 1 || utf8.RuneCountInString(n.Name) > 100 || (n.Kind != "manual" && n.Kind != "smart") || n.CreatedAt.IsZero() {
			return notebookInvalid("invalid backup notebook")
		}
		books[n.ID] = n.Kind
	}
	for _, p := range b.ReviewPlans {
		if err := check(p.ID, p.UserID); err != nil {
			return err
		}
		if err := unique("plan", p.ID); err != nil {
			return err
		}
		if !mistakes[p.MistakeID] || p.NextReviewAt.IsZero() || p.CreatedAt.IsZero() || p.IntervalDays < 0 || p.EaseFactor < 1 || p.ReviewCount < 0 || p.LapseCount < 0 || p.ConsecutiveRemembered < 0 {
			return notebookInvalid("invalid review plan")
		}
		plans[p.ID] = p.MistakeID
	}
	for _, l := range b.ReviewLogs {
		if err := check(l.ID, l.UserID); err != nil {
			return err
		}
		if err := unique("log", l.ID); err != nil {
			return err
		}
		if plans[l.PlanID] != l.MistakeID || !mistakes[l.MistakeID] || l.ReviewedAt.IsZero() || (l.DurationMs != nil && *l.DurationMs < 0) ||
			(l.Grade != "FORGOT" && l.Grade != "FUZZY" && l.Grade != "REMEMBERED") {
			return notebookInvalid("invalid review log/plan ownership")
		}
	}
	for _, n := range b.NotebookMistakes {
		if books[n.NotebookID] != "manual" || !mistakes[n.MistakeID] {
			return notebookInvalid("invalid notebook membership")
		}
	}
	for _, m := range b.Merges {
		if err := check(m.SourceID, m.UserID); err != nil {
			return err
		}
		if err := unique("merge", m.SourceID); err != nil {
			return err
		}
		if !mistakes[m.SourceID] || !mistakes[m.TargetID] || m.SourceID == m.TargetID {
			return notebookInvalid("invalid merge lineage")
		}
	}
	for _, m := range b.Merges {
		if seen["merge:"+m.TargetID] {
			return notebookInvalid("cyclic/nested merge lineage")
		}
	}
	for _, t := range b.Tags {
		if _, err := notebookUUID(t.ID); err != nil {
			return err
		}
		if err := unique("tag", t.ID); err != nil {
			return err
		}
		if t.UserID != nil && *t.UserID != uid.String() {
			return status.Error(codes.PermissionDenied, "foreign tag")
		}
		if utf8.RuneCountInString(t.Name) < 1 || utf8.RuneCountInString(t.Name) > 30 || utf8.RuneCountInString(t.Type) > 20 {
			return notebookInvalid("invalid backup tag")
		}
	}
	for _, r := range b.MistakeTags {
		if !mistakes[r.MistakeID] || !seen["tag:"+r.TagID] {
			return notebookInvalid("invalid tag relationship")
		}
	}
	for _, r := range b.MistakeKps {
		if !mistakes[r.MistakeID] {
			return notebookInvalid("invalid knowledge relationship")
		}
	}
	for _, p := range b.StudyPlans {
		if err := check(p.ID, p.UserID); err != nil {
			return err
		}
		if err := unique("study_plan", p.ID); err != nil {
			return err
		}
		if !notebookBackupObject(p.Payload) || p.CreatedAt.IsZero() {
			return notebookInvalid("invalid study plan")
		}
		var plan studyPlan
		if json.Unmarshal(p.Payload, &plan) != nil || plan.ID != p.ID {
			return notebookInvalid("invalid study plan payload")
		}
		if plan.Request.SubjectID < 0 || plan.Request.SubjectID > 32767 || len(plan.Request.KpIDs) > 100 || len(plan.Tasks) > 20000 || len(plan.Unscheduled) > 20000 {
			return notebookInvalid("invalid study scope")
		}
		if plan.TimeZone != "" {
			if _, err := time.LoadLocation(plan.TimeZone); err != nil || plan.TimeZone == "Local" {
				return notebookInvalid("invalid study time zone")
			}
		}
		if len(plan.CompletionHistory) > 10000 {
			return notebookInvalid("oversized study completion history")
		}
		for _, event := range plan.CompletionHistory {
			if !mistakes[event.MistakeID] || event.At.IsZero() {
				return notebookInvalid("invalid study completion history")
			}
		}
		if plan.Request.NotebookID != "" && books[plan.Request.NotebookID] == "" {
			return notebookInvalid("foreign study notebook")
		}
		for _, task := range plan.Tasks {
			if !mistakes[task.MistakeID] {
				return notebookInvalid("foreign study task")
			}
			if task.Date != "" {
				if _, err := time.Parse("2006-01-02", task.Date); err != nil {
					return notebookInvalid("invalid study task date")
				}
			}
			if task.EstimatedMinutes < 0 || task.EstimatedMinutes > 60 {
				return notebookInvalid("invalid study task estimate")
			}
		}
		for _, id := range plan.Unscheduled {
			if !mistakes[id] {
				return notebookInvalid("foreign unscheduled study task")
			}
		}
	}
	if err := b.validatePriority(uid, mistakes); err != nil {
		return err
	}
	return validateCoordinationBackup(uid, b.CoordinationAudit)
}
