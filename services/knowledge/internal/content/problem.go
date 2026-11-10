package content

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/url"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/phantommatthew/mathematics/pkg/competition"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type RichText struct {
	Text  string `json:"text"`
	Latex string `json:"latex"`
}

type CodeBlock struct {
	Language string `json:"language"`
	Source   string `json:"source"`
	Caption  string `json:"caption,omitempty"`
}

type RubricItem struct {
	Point string  `json:"point"`
	Score float64 `json:"score"`
}

type ProblemPart struct {
	Label      string       `json:"label"`
	Prompt     RichText     `json:"prompt"`
	AnswerType string       `json:"answer_type"`
	Options    []string     `json:"options,omitempty"`
	Answer     string       `json:"answer,omitempty"`
	Solution   string       `json:"solution"`
	MaxScore   float64      `json:"max_score"`
	Rubric     []RubricItem `json:"rubric,omitempty"`
}

type ProblemProvenance struct {
	ContestTagID  int32  `json:"contest_tag_id"`
	Year          int    `json:"year"`
	Round         string `json:"round"`
	ProblemNumber string `json:"problem_number"`
	SourceTitle   string `json:"source_title"`
	SourceURL     string `json:"source_url,omitempty"`
}

type Rights struct {
	License      string `json:"license"`
	RightsHolder string `json:"rights_holder,omitempty"`
	EvidenceNote string `json:"evidence_note,omitempty"`
}

type ProposedTag struct {
	Key   string `json:"key"`
	Facet string `json:"facet"`
	Name  string `json:"name"`
}

type ProblemBody struct {
	Title            string            `json:"title"`
	Stem             RichText          `json:"stem"`
	CodeBlocks       []CodeBlock       `json:"code_blocks,omitempty"`
	Images           []string          `json:"images,omitempty"`
	Parts            []ProblemPart     `json:"parts"`
	KpIDs            []int64           `json:"kp_ids"`
	CompetitionLevel string            `json:"competition_level,omitempty"`
	Stages           []string          `json:"stages"`
	Difficulty       int               `json:"difficulty"`
	TagIDs           []int32           `json:"tag_ids,omitempty"`
	ProposedTags     []ProposedTag     `json:"proposed_tags,omitempty"`
	Provenance       ProblemProvenance `json:"provenance"`
	Rights           Rights            `json:"rights"`
	ChangeNote       string            `json:"change_note,omitempty"`
}

type TagResolution struct {
	Key      string `json:"key"`
	Decision string `json:"decision"`
	TagID    int32  `json:"tag_id,omitempty"`
}

func ValidateProblem(ctx context.Context, tx pgx.Tx, uid uuid.UUID, b *ProblemBody) error {
	if err := CheckProblemShape(b); err != nil {
		return err
	}
	for _, key := range b.Images {
		if err := imageAllowed(ctx, tx, uid, key); err != nil {
			return err
		}
	}
	return validateProblemRefs(ctx, tx, b)
}

// CheckProblemShape checks fields that do not need the database. Image keys are checked separately.
func CheckProblemShape(b *ProblemBody) error {
	if b == nil {
		return status.Error(codes.InvalidArgument, "PROBLEM_PARTS_REQUIRED")
	}
	if strings.TrimSpace(b.Title) == "" || utf8.RuneCountInString(b.Title) > maxTitleRunes {
		return status.Error(codes.InvalidArgument, "CONTENT_TITLE_AND_SOURCE_REQUIRED")
	}
	if err := validateRich(b.Stem, maxStemRunes); err != nil {
		return err
	}
	if len(b.CodeBlocks) > 6 {
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	for _, block := range b.CodeBlocks {
		switch block.Language {
		case "cpp", "c", "python", "pascal", "text":
		default:
			return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
		}
		if !utf8.ValidString(block.Source) || utf8.RuneCountInString(block.Source) > maxStemRunes || utf8.RuneCountInString(block.Caption) > 200 {
			return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
		}
	}
	if len(b.Images) > 8 {
		return status.Error(codes.InvalidArgument, "CONTENT_IMAGE_KEY_INVALID")
	}
	if len(b.Parts) < 1 || len(b.Parts) > 12 {
		return status.Error(codes.InvalidArgument, "PROBLEM_PARTS_REQUIRED")
	}
	labels := map[string]bool{}
	for _, part := range b.Parts {
		if err := validatePart(part, labels); err != nil {
			return err
		}
	}
	if len(b.KpIDs) < 1 || len(b.KpIDs) > 10 {
		return status.Error(codes.InvalidArgument, "PROBLEM_KNOWLEDGE_POINT_INVALID")
	}
	if !competition.ValidStages(b.Stages) {
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	if b.Difficulty < 1 || b.Difficulty > 5 {
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	if len(b.TagIDs) > 10 || len(b.ProposedTags) > 3 {
		return status.Error(codes.InvalidArgument, "PROBLEM_TAG_INVALID")
	}
	if err := validateRights(b.Rights, false); err != nil {
		return err
	}
	if strings.TrimSpace(b.Provenance.SourceTitle) == "" || utf8.RuneCountInString(b.Provenance.SourceTitle) > maxSourceRunes ||
		utf8.RuneCountInString(b.Provenance.Round) > maxRoundRunes || utf8.RuneCountInString(b.Provenance.ProblemNumber) > maxNumberRunes ||
		b.Provenance.Year < 1900 || b.Provenance.Year > 2100 || b.Provenance.ContestTagID < 1 {
		return status.Error(codes.InvalidArgument, "PROBLEM_RIGHTS_REQUIRED")
	}
	if b.Provenance.SourceURL != "" && !validHTTPURL(b.Provenance.SourceURL) {
		return status.Error(codes.InvalidArgument, "CONTENT_INVALID_SOURCE_URL")
	}
	if utf8.RuneCountInString(b.ChangeNote) > maxChangeNote {
		return status.Error(codes.InvalidArgument, "CONTENT_NOTE_TOO_LONG")
	}
	raw, _ := json.Marshal(b)
	if len(raw) > maxProblemPayload {
		return status.Error(codes.InvalidArgument, "CONTENT_TEXT_TOO_LARGE")
	}
	return nil
}

func validatePart(part ProblemPart, labels map[string]bool) error {
	label := strings.TrimSpace(part.Label)
	if label == "" || utf8.RuneCountInString(part.Label) > maxPartLabel || labels[part.Label] {
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	labels[part.Label] = true
	if err := validateRich(part.Prompt, maxStemRunes); err != nil {
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	switch part.AnswerType {
	case "choice", "numeric", "expression", "short_text", "proof", "program_output":
	default:
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	if part.AnswerType == "choice" && (len(part.Options) < 2 || len(part.Options) > 10) {
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	if part.AnswerType != "choice" && len(part.Options) > 0 {
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	if part.AnswerType != "proof" && strings.TrimSpace(part.Answer) == "" {
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	if !utf8.ValidString(part.Answer) || utf8.RuneCountInString(part.Answer) > maxAnswerRunes || strings.TrimSpace(part.Solution) == "" || utf8.RuneCountInString(part.Solution) > maxStemRunes {
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	if part.MaxScore <= 0 || part.MaxScore > 100 {
		return status.Error(codes.InvalidArgument, "PROBLEM_PART_INVALID")
	}
	if len(part.Rubric) > 12 || (part.AnswerType == "proof" && len(part.Rubric) < 1) {
		return status.Error(codes.InvalidArgument, "PROBLEM_RUBRIC_MISMATCH")
	}
	sum := 0.0
	for _, item := range part.Rubric {
		if strings.TrimSpace(item.Point) == "" || utf8.RuneCountInString(item.Point) > maxRubricPoint || item.Score <= 0 {
			return status.Error(codes.InvalidArgument, "PROBLEM_RUBRIC_MISMATCH")
		}
		sum += item.Score
	}
	if len(part.Rubric) > 0 && sum != part.MaxScore {
		return status.Error(codes.InvalidArgument, "PROBLEM_RUBRIC_MISMATCH")
	}
	return nil
}

func validateRich(text RichText, max int) error {
	if !utf8.ValidString(text.Text) || !utf8.ValidString(text.Latex) || utf8.RuneCountInString(text.Text) > max || utf8.RuneCountInString(text.Latex) > max {
		return status.Error(codes.InvalidArgument, "CONTENT_TEXT_TOO_LARGE")
	}
	if strings.TrimSpace(text.Text) == "" && strings.TrimSpace(text.Latex) == "" {
		return status.Error(codes.InvalidArgument, "CONTENT_TEXT_TOO_LARGE")
	}
	return nil
}

func validateRights(r Rights, allowReference bool) error {
	switch r.License {
	case "original":
	case "cc_by", "cc_by_sa", "public_domain":
		if strings.TrimSpace(r.RightsHolder) == "" {
			return status.Error(codes.InvalidArgument, "PROBLEM_RIGHTS_REQUIRED")
		}
	case "permission", "official_authorized":
		if strings.TrimSpace(r.RightsHolder) == "" || strings.TrimSpace(r.EvidenceNote) == "" || utf8.RuneCountInString(r.EvidenceNote) > maxEvidence {
			return status.Error(codes.InvalidArgument, "PROBLEM_RIGHTS_REQUIRED")
		}
	case "reference_only":
		if !allowReference {
			return status.Error(codes.InvalidArgument, "PROBLEM_RIGHTS_REQUIRED")
		}
	default:
		return status.Error(codes.InvalidArgument, "PROBLEM_RIGHTS_REQUIRED")
	}
	return nil
}

func validHTTPURL(raw string) bool {
	u, err := url.Parse(raw)
	return err == nil && (u.Scheme == "https" || u.Scheme == "http") && u.Hostname() != "" && u.User == nil && len(raw) <= 2048
}

func imageAllowed(ctx context.Context, tx pgx.Tx, uid uuid.UUID, key string) error {
	prefix := "content/" + uid.String() + "/"
	if strings.HasPrefix(key, prefix) && !strings.Contains(key, "..") && len(key) <= 512 {
		return nil
	}
	var published bool
	err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM knowledge_content_published_images WHERE object_key=$1)`, key).Scan(&published)
	if err != nil || !published {
		return status.Error(codes.InvalidArgument, "CONTENT_IMAGE_KEY_INVALID")
	}
	return nil
}

func validateProblemRefs(ctx context.Context, tx pgx.Tx, b *ProblemBody) error {
	seen := map[int64]bool{}
	var subject int16
	var track int16
	var trackSet bool
	needsLevel := false
	for _, id := range b.KpIDs {
		if id < 1 || seen[id] {
			return status.Error(codes.InvalidArgument, "PROBLEM_KNOWLEDGE_POINT_INVALID")
		}
		seen[id] = true
		var kpSubject int16
		var level int16
		var deprecated bool
		var kpTrack pgtype.Int2
		var compLevel pgtype.Text
		err := tx.QueryRow(ctx, `SELECT subject_id, level, deprecated, track_id, competition_level FROM knowledge_points WHERE id=$1`, id).
			Scan(&kpSubject, &level, &deprecated, &kpTrack, &compLevel)
		if err != nil || deprecated || level != 3 {
			return status.Error(codes.InvalidArgument, "PROBLEM_KNOWLEDGE_POINT_INVALID")
		}
		if subject == 0 {
			subject = kpSubject
		} else if subject != kpSubject {
			return status.Error(codes.InvalidArgument, "PROBLEM_KNOWLEDGE_POINT_INVALID")
		}
		if kpTrack.Valid {
			needsLevel = true
			if trackSet && track != kpTrack.Int16 {
				return status.Error(codes.InvalidArgument, "PROBLEM_KNOWLEDGE_POINT_INVALID")
			}
			track, trackSet = kpTrack.Int16, true
		}
	}
	if needsLevel {
		if b.CompetitionLevel == "" {
			return status.Error(codes.InvalidArgument, "PROBLEM_KNOWLEDGE_POINT_INVALID")
		}
		var raw []byte
		if err := tx.QueryRow(ctx, `SELECT levels FROM competition_tracks WHERE id=$1`, track).Scan(&raw); err != nil {
			return status.Error(codes.InvalidArgument, "PROBLEM_KNOWLEDGE_POINT_INVALID")
		}
		var levels []competition.Level
		if json.Unmarshal(raw, &levels) != nil {
			return status.Error(codes.InvalidArgument, "PROBLEM_KNOWLEDGE_POINT_INVALID")
		}
		level, ok := competition.FindLevel(levels, b.CompetitionLevel)
		if !ok {
			return status.Error(codes.InvalidArgument, "PROBLEM_KNOWLEDGE_POINT_INVALID")
		}
		for _, stage := range b.Stages {
			if !containsString(level.Stages, stage) {
				return status.Error(codes.InvalidArgument, "PROBLEM_KNOWLEDGE_POINT_INVALID")
			}
		}
	}
	if err := tx.QueryRow(ctx, `SELECT true FROM competition_tags WHERE id=$1 AND facet='contest' AND subject_id=$2 AND NOT deprecated`, b.Provenance.ContestTagID, subject).Scan(new(bool)); err != nil {
		return status.Error(codes.InvalidArgument, "PROBLEM_TAG_INVALID")
	}
	for _, id := range b.TagIDs {
		if err := tx.QueryRow(ctx, `SELECT true FROM competition_tags WHERE id=$1 AND subject_id=$2 AND NOT deprecated AND visibility <> 'disabled'`, id, subject).Scan(new(bool)); err != nil {
			return status.Error(codes.InvalidArgument, "PROBLEM_TAG_INVALID")
		}
	}
	proposed := map[string]bool{}
	for _, tag := range b.ProposedTags {
		name := strings.TrimSpace(tag.Name)
		if tag.Key == "" || len(tag.Key) > 40 || proposed[tag.Key] || !competition.ValidFacet(tag.Facet) || name == "" || utf8.RuneCountInString(tag.Name) > 20 {
			return status.Error(codes.InvalidArgument, "PROBLEM_TAG_INVALID")
		}
		proposed[tag.Key] = true
	}
	return nil
}

func containsString(items []string, want string) bool {
	for _, item := range items {
		if item == want {
			return true
		}
	}
	return false
}

type bankDocument struct {
	ID                string       `json:"id"`
	Kind              string       `json:"kind"`
	SubjectID         int16        `json:"subject_id"`
	AuthorID          *string      `json:"author_id,omitempty"`
	Revision          int          `json:"revision"`
	PublishedRevision *int         `json:"published_revision,omitempty"`
	Status            string       `json:"status"`
	ReviewerID        *string      `json:"reviewer_id,omitempty"`
	ReviewedAt        *time.Time   `json:"reviewed_at,omitempty"`
	ReviewNote        string       `json:"review_note,omitempty"`
	CreatedAt         time.Time    `json:"created_at"`
	UpdatedAt         time.Time    `json:"updated_at"`
	Origin            string       `json:"origin"`
	Problem           *ProblemBody `json:"problem,omitempty"`
	Paper             *PaperBody   `json:"paper,omitempty"`
}

func (c *contentSession) documentBank(op string, p contentRequest, kind string) (any, error) {
	switch op {
	case "content.get", "content.create", "content.update", "content.submit", "content.review", "content.publish", "content.rollback", "content.withdraw", "content.history":
	default:
		return nil, status.Error(codes.InvalidArgument, "CONTENT_UNKNOWN_OPERATION")
	}
	if !contentUUID(p.ID) {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_UUID_REQUIRED")
	}
	if op == "content.create" {
		if p.SubjectID < 1 || p.SubjectID > 32767 {
			return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_REFERENCE")
		}
		if err := c.validateBankBody(kind, int16(p.SubjectID), p); err != nil {
			return nil, err
		}
		return c.createBank(p, kind)
	}
	var author *string
	var revision int
	var subject int16
	var storedKind string
	err := c.tx.QueryRow(c.ctx, `SELECT author_id::text, current_revision, subject_id, kind FROM knowledge_content_documents WHERE id=$1 FOR UPDATE`, p.ID).
		Scan(&author, &revision, &subject, &storedKind)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "CONTENT_NOT_FOUND")
	}
	if err != nil {
		return nil, err
	}
	if storedKind != kind {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_KIND_INVALID")
	}
	if op == "content.update" {
		if p.SubjectID != 0 && int16(p.SubjectID) != subject {
			return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_REFERENCE")
		}
		if err := c.validateBankBody(kind, subject, p); err != nil {
			return nil, err
		}
	}
	own := author != nil && *author == c.uid.String()
	doc, err := c.loadBank(p.ID, false, true)
	if err != nil {
		return nil, err
	}
	if op == "content.get" {
		return c.visibleBank(doc, own, p.Reveal)
	}
	if op == "content.history" {
		private := own
		if !private {
			ok, err := c.coversBank(doc)
			if err != nil {
				return nil, err
			}
			private = ok
		}
		return c.history(p.ID, private, p.BeforeRevision, p.Limit)
	}
	if op == "content.update" || op == "content.submit" {
		if !own {
			return nil, status.Error(codes.PermissionDenied, "CONTENT_AUTHOR_REQUIRED")
		}
	} else if op == "content.withdraw" {
		ok, err := c.coversBank(doc)
		if err != nil {
			return nil, err
		}
		if !own && !ok {
			return nil, status.Error(codes.PermissionDenied, "CONTENT_AUTHOR_OR_REVIEWER_REQUIRED")
		}
	} else if own {
		return nil, status.Error(codes.PermissionDenied, "INDEPENDENT_CONTENT_REVIEWER_REQUIRED")
	} else if ok, err := c.coversBank(doc); err != nil {
		return nil, err
	} else if !ok {
		return nil, status.Error(codes.PermissionDenied, "CONTENT_REVIEW_SCOPE_REQUIRED")
	}
	body := bankPayload(kind, p)
	current := bankStored(doc)
	if op == "content.update" && p.BaseRevision == revision-1 && bytes.Equal(body, current) {
		return doc, nil
	}
	if p.BaseRevision != revision || revision < 1 {
		return nil, status.Error(codes.Aborted, "CONTENT_REVISION_CONFLICT")
	}
	if utf8.RuneCountInString(p.Comment) > 2000 || utf8.RuneCountInString(p.Reason) > 2000 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_NOTE_TOO_LONG")
	}
	switch op {
	case "content.update":
		if revision >= 100 {
			return nil, status.Error(codes.ResourceExhausted, "CONTENT_REVISION_LIMIT")
		}
		if doc.Status == "in_review" {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_REVIEW_PENDING")
		}
		revision++
		_, err = c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_revisions(content_id,revision,status,payload) VALUES($1,$2,'draft',$3)`, p.ID, revision, body)
	case "content.submit":
		if doc.Status == "in_review" {
			return doc, nil
		}
		if doc.Status != "draft" && doc.Status != "changes_requested" {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_DRAFT_REQUIRED")
		}
		if kind == "paper" {
			if err := ValidatePaper(c.ctx, c.tx, subject, doc.Paper, true); err != nil {
				return nil, err
			}
		}
		_, err = c.tx.Exec(c.ctx, `UPDATE knowledge_content_revisions SET status='in_review' WHERE content_id=$1 AND revision=$2`, p.ID, revision)
	case "content.review":
		state := ""
		if p.Decision == "approve" {
			state = "approved"
		} else if p.Decision == "request_changes" {
			state = "changes_requested"
		} else {
			return nil, status.Error(codes.InvalidArgument, "CONTENT_REVIEW_DECISION_REQUIRED")
		}
		if doc.Status != "in_review" || strings.TrimSpace(p.Comment) == "" {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_PENDING_REVIEW_AND_COMMENT_REQUIRED")
		}
		if state == "approved" && doc.Problem != nil {
			if err := c.resolveProposedTags(p.ID, revision, subject, doc.Problem.ProposedTags, p.TagResolutions); err != nil {
				return nil, err
			}
		}
		_, err = c.tx.Exec(c.ctx, `UPDATE knowledge_content_revisions SET status=$3,reviewer_id=$4,reviewed_at=clock_timestamp(),review_note=$5
			WHERE content_id=$1 AND revision=$2`, p.ID, revision, state, c.uid, p.Comment)
	case "content.publish":
		if doc.Status == "published" && doc.PublishedRevision != nil && *doc.PublishedRevision == revision {
			if err := c.refreshPublishedIndex(p.ID); err != nil {
				return nil, err
			}
			return doc, nil
		}
		if doc.Status != "approved" || doc.ReviewedAt == nil {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_APPROVAL_REQUIRED")
		}
		if kind == "paper" {
			if err := ValidatePaper(c.ctx, c.tx, subject, doc.Paper, true); err != nil {
				return nil, err
			}
		}
		_, err = c.tx.Exec(c.ctx, `UPDATE knowledge_content_revisions SET status='published' WHERE content_id=$1 AND revision=$2`, p.ID, revision)
	case "content.withdraw":
		if strings.TrimSpace(p.Reason) == "" || doc.PublishedRevision == nil {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_PUBLISHED_VERSION_AND_REASON_REQUIRED")
		}
		revision++
		_, err = c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_revisions(content_id,revision,status,payload,review_note)
			VALUES($1,$2,'changes_requested',$3,$4)`, p.ID, revision, current, p.Reason)
	default:
		return nil, status.Error(codes.InvalidArgument, "CONTENT_UNKNOWN_OPERATION")
	}
	if err != nil {
		return nil, err
	}
	published := op == "content.publish"
	if _, err := c.tx.Exec(c.ctx, `UPDATE knowledge_content_documents SET current_revision=$2,
		published_revision=CASE WHEN $4 THEN NULL WHEN $3 THEN $2 ELSE published_revision END, updated_at=clock_timestamp() WHERE id=$1`,
		p.ID, revision, published, op == "content.withdraw"); err != nil {
		return nil, err
	}
	action, note := strings.TrimPrefix(op, "content."), p.Comment
	if op == "content.update" {
		action, note = "edit", p.ChangeNote
	} else if op == "content.review" {
		action = p.Decision
	} else if op == "content.withdraw" {
		note = p.Reason
	}
	if err := c.event(p.ID, revision, action, note); err != nil {
		return nil, err
	}
	if op == "content.publish" || op == "content.withdraw" {
		if err := c.refreshPublishedIndex(p.ID); err != nil {
			return nil, err
		}
	}
	return c.loadBank(p.ID, false, true)
}

func (c *contentSession) validateBankBody(kind string, subject int16, p contentRequest) error {
	switch kind {
	case "problem":
		if p.Problem == nil {
			return status.Error(codes.InvalidArgument, "CONTENT_BODY_KIND_MISMATCH")
		}
		return ValidateProblem(c.ctx, c.tx, c.uid, p.Problem)
	case "paper":
		if p.Paper == nil {
			return status.Error(codes.InvalidArgument, "CONTENT_BODY_KIND_MISMATCH")
		}
		return ValidatePaper(c.ctx, c.tx, subject, p.Paper, false)
	default:
		return status.Error(codes.InvalidArgument, "CONTENT_KIND_INVALID")
	}
}

func bankPayload(kind string, p contentRequest) []byte {
	if kind == "paper" {
		raw, _ := json.Marshal(p.Paper)
		return raw
	}
	raw, _ := json.Marshal(p.Problem)
	return raw
}

func canonicalBank(kind string, raw []byte) []byte {
	if kind == "paper" {
		var body PaperBody
		if json.Unmarshal(raw, &body) != nil {
			return raw
		}
		out, err := json.Marshal(body)
		if err != nil {
			return raw
		}
		return out
	}
	var body ProblemBody
	if json.Unmarshal(raw, &body) != nil {
		return raw
	}
	out, err := json.Marshal(body)
	if err != nil {
		return raw
	}
	return out
}

func bankStored(doc *bankDocument) []byte {
	if doc.Kind == "paper" {
		raw, _ := json.Marshal(doc.Paper)
		return raw
	}
	raw, _ := json.Marshal(doc.Problem)
	return raw
}

func (c *contentSession) createBank(p contentRequest, kind string) (any, error) {
	if p.BaseRevision != 0 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_REFERENCE")
	}
	if _, err := c.tx.Exec(c.ctx, "SELECT pg_advisory_xact_lock(hashtextextended($1, 742))", c.uid.String()); err != nil {
		return nil, err
	}
	if _, err := c.tx.Exec(c.ctx, "SELECT pg_advisory_xact_lock(hashtextextended($1, 744))", p.ID); err != nil {
		return nil, err
	}
	body := bankPayload(kind, p)
	var author *string
	var storedKind string
	var subject int16
	var original []byte
	err := c.tx.QueryRow(c.ctx, `SELECT d.author_id::text, d.kind, d.subject_id, r.payload
		FROM knowledge_content_documents d
		JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=1
		WHERE d.id=$1`, p.ID).Scan(&author, &storedKind, &subject, &original)
	if err == nil {
		canonical := canonicalBank(storedKind, original)
		if author == nil || *author != c.uid.String() || storedKind != kind || subject != int16(p.SubjectID) || !bytes.Equal(canonical, body) {
			return nil, status.Error(codes.AlreadyExists, "CONTENT_ID_CONFLICT")
		}
		return c.loadBank(p.ID, false, true)
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	limit := problemAuthorLimit
	if kind == "paper" {
		limit = paperAuthorLimit
	}
	var count int
	if err := c.tx.QueryRow(c.ctx, `SELECT count(*) FROM knowledge_content_documents WHERE author_id=$1 AND kind=$2 AND origin <> 'operator_import'`, c.uid, kind).Scan(&count); err != nil {
		return nil, err
	}
	if count >= limit {
		return nil, status.Error(codes.ResourceExhausted, "CONTENT_CONTRIBUTION_LIMIT")
	}
	if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_documents(id, author_id, current_revision, kind, subject_id, origin)
		VALUES($1,$2,1,$3,$4,'user_contribution')`, p.ID, c.uid, kind, p.SubjectID); err != nil {
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) && pgErr.Code == "23505" {
			return nil, status.Error(codes.AlreadyExists, "CONTENT_ID_CONFLICT")
		}
		return nil, err
	}
	if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_revisions(content_id,revision,status,payload) VALUES($1,1,'draft',$2)`, p.ID, body); err != nil {
		return nil, err
	}
	if err := c.event(p.ID, 1, "create", ""); err != nil {
		return nil, err
	}
	return c.loadBank(p.ID, false, true)
}

func (c *contentSession) loadBank(id string, published, reveal bool) (*bankDocument, error) {
	var doc bankDocument
	var raw []byte
	err := c.tx.QueryRow(c.ctx, `SELECT d.id::text, d.kind, d.subject_id, d.author_id::text, d.origin, r.revision, r.status, r.payload,
		r.reviewer_id::text, r.reviewed_at, r.review_note, d.created_at, d.updated_at, d.published_revision
		FROM knowledge_content_documents d JOIN knowledge_content_revisions r ON r.content_id=d.id
		AND r.revision=CASE WHEN $2 THEN d.published_revision ELSE d.current_revision END
		WHERE d.id=$1 AND (NOT $2 OR EXISTS(SELECT 1 FROM users a WHERE a.id=d.author_id AND a.deleted_at IS NULL))`, id, published).
		Scan(&doc.ID, &doc.Kind, &doc.SubjectID, &doc.AuthorID, &doc.Origin, &doc.Revision, &doc.Status, &raw,
			&doc.ReviewerID, &doc.ReviewedAt, &doc.ReviewNote, &doc.CreatedAt, &doc.UpdatedAt, &doc.PublishedRevision)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "CONTENT_NOT_FOUND")
	}
	if err != nil {
		return nil, err
	}
	if doc.Kind == "paper" {
		doc.Paper = &PaperBody{}
		if json.Unmarshal(raw, doc.Paper) != nil {
			return nil, status.Error(codes.Internal, "invalid stored content")
		}
	} else {
		doc.Problem = &ProblemBody{}
		if json.Unmarshal(raw, doc.Problem) != nil {
			return nil, status.Error(codes.Internal, "invalid stored content")
		}
		if !reveal {
			redacted := redactProblem(*doc.Problem)
			doc.Problem = &redacted
		}
	}
	return &doc, nil
}

func (c *contentSession) visibleBank(doc *bankDocument, own, reveal bool) (any, error) {
	ok, err := c.coversBank(doc)
	if err != nil {
		return nil, err
	}
	if own || ok {
		full, err := c.loadBank(doc.ID, false, true)
		return full, err
	}
	if err := requireLearnerAccess(c.ctx, c.tx, c.uid); err != nil {
		return nil, err
	}
	return c.loadBank(doc.ID, true, reveal)
}

func (c *contentSession) coversBank(doc *bankDocument) (bool, error) {
	var tracks []int16
	var stages []string
	if doc.Problem != nil {
		stages = doc.Problem.Stages
		for _, kp := range doc.Problem.KpIDs {
			var track pgtype.Int2
			if err := c.tx.QueryRow(c.ctx, `SELECT track_id FROM knowledge_points WHERE id=$1`, kp).Scan(&track); err == nil && track.Valid {
				tracks = append(tracks, track.Int16)
			}
		}
	}
	if doc.Paper != nil {
		stages = doc.Paper.Stages
		if doc.Paper.TrackID != 0 {
			tracks = append(tracks, int16(doc.Paper.TrackID))
		}
	}
	return c.covers(doc.Kind, doc.SubjectID, tracks, stages)
}

func (c *contentSession) listBank(p contentRequest, kind string) (any, error) {
	if p.Scope == "" {
		p.Scope = "published"
	}
	if p.Scope != "published" && p.Scope != "mine" && p.Scope != "review" {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_SCOPE")
	}
	if p.Scope == "published" {
		if err := requireLearnerAccess(c.ctx, c.tx, c.uid); err != nil {
			return nil, err
		}
	}
	if err := c.loadGrants(); err != nil {
		return nil, err
	}
	if p.Scope == "review" && !c.authority.Admin && len(c.authority.Grants) == 0 {
		return nil, status.Error(codes.PermissionDenied, "CONTENT_REVIEWER_REQUIRED")
	}
	if p.Limit == 0 {
		p.Limit = 50
	}
	if p.Cursor != "" && !contentUUID(p.Cursor) || p.Limit < 1 || p.Limit > 50 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_PAGE")
	}
	var cursorTime *time.Time
	cursorID := uuid.Nil.String()
	if p.Cursor != "" {
		var updated time.Time
		err := c.tx.QueryRow(c.ctx, `SELECT updated_at FROM knowledge_content_documents WHERE id=$1`, p.Cursor).Scan(&updated)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_PAGE")
		}
		if err != nil {
			return nil, err
		}
		cursorTime = &updated
		cursorID = p.Cursor
	}
	items := []any{}
	hasMore := false
	for len(items) <= p.Limit {
		rows, err := c.tx.Query(c.ctx, `SELECT d.id::text, d.updated_at FROM knowledge_content_documents d
			LEFT JOIN knowledge_content_published_meta m ON m.content_id=d.id
			WHERE d.kind=$1 AND ($2::int=0 OR d.subject_id=$2)
			AND (($3='published' AND d.published_revision IS NOT NULL)
				OR ($3='mine' AND d.author_id=$4)
				OR ($3='review'))
			AND ($5::int=0 OR m.track_id=$5) AND ($6::int=0 OR m.year=$6) AND ($7='' OR m.competition_level=$7)
			AND ($8='' OR $8 = ANY(m.stages))
			AND ($9::int=0 OR EXISTS(SELECT 1 FROM knowledge_content_published_tags t WHERE t.content_id=d.id AND t.tag_id=$9))
			AND ($10::timestamptz IS NULL OR (d.updated_at, d.id) > ($10, $11::uuid))
			AND ($13::bigint=0 OR EXISTS(SELECT 1 FROM knowledge_content_published_kps k WHERE k.content_id=d.id AND k.kp_id=$13))
			ORDER BY d.updated_at, d.id LIMIT $12`,
			kind, p.SubjectID, p.Scope, c.uid, p.TrackID, p.Year, p.Level, p.Stage, p.TagID, cursorTime, cursorID, p.Limit+1, p.KpID)
		if err != nil {
			return nil, err
		}
		type row struct {
			id      string
			updated time.Time
		}
		var batch []row
		for rows.Next() {
			var item row
			if err := rows.Scan(&item.id, &item.updated); err != nil {
				rows.Close()
				return nil, err
			}
			batch = append(batch, item)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return nil, err
		}
		if len(batch) == 0 {
			break
		}
		for _, item := range batch {
			cursorTime = &item.updated
			cursorID = item.id
			doc, err := c.loadBank(item.id, p.Scope == "published", false)
			if err != nil {
				return nil, err
			}
			if p.Scope == "review" && !c.authority.Admin {
				ok, err := c.coversBank(doc)
				if err != nil {
					return nil, err
				}
				if !ok {
					continue
				}
			}
			items = append(items, doc)
			if len(items) > p.Limit {
				break
			}
		}
		if len(items) > p.Limit || len(batch) <= p.Limit {
			hasMore = len(items) > p.Limit
			break
		}
	}
	if hasMore {
		items = items[:p.Limit]
	}
	next := ""
	if hasMore && len(items) > 0 {
		if doc, ok := items[len(items)-1].(*bankDocument); ok {
			next = doc.ID
		}
	}
	canReview := c.authority.Admin || len(c.authority.Grants) > 0
	return map[string]any{"items": items, "can_review": canReview, "can_manage_reviewers": c.authority.Admin, "has_more": hasMore, "next_cursor": next}, nil
}

func redactProblem(b ProblemBody) ProblemBody {
	parts := make([]ProblemPart, len(b.Parts))
	copy(parts, b.Parts)
	for i := range parts {
		parts[i].Answer = ""
		parts[i].Solution = ""
		parts[i].Rubric = nil
	}
	b.Parts = parts
	return b
}
