package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/url"
	"os"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type contentBody struct {
	Title          string `json:"title"`
	Explanation    string `json:"explanation"`
	WorkedExample  string `json:"worked_example"`
	PracticePrompt string `json:"practice_prompt"`
	PracticeAnswer string `json:"practice_answer"`
	SourceTitle    string `json:"source_title"`
	SourceURL      string `json:"source_url,omitempty"`
	License        string `json:"license"`
	ChangeNote     string `json:"change_note,omitempty"`
}

type contentRequest struct {
	contentBody
	ID             string `json:"id,omitempty"`
	KpID           int64  `json:"kp_id,omitempty"`
	BaseRevision   int    `json:"base_revision,omitempty"`
	TargetRevision int    `json:"target_revision,omitempty"`
	Decision       string `json:"decision,omitempty"`
	Comment        string `json:"comment,omitempty"`
	Reason         string `json:"reason,omitempty"`
	Scope          string `json:"scope,omitempty"`
	Cursor         string `json:"cursor,omitempty"`
	Limit          int    `json:"limit,omitempty"`
	BeforeRevision int    `json:"before_revision,omitempty"`
}

type contentDocument struct {
	contentBody
	ID                string     `json:"id"`
	KpID              int64      `json:"kp_id"`
	AuthorID          *string    `json:"author_id,omitempty"`
	Revision          int        `json:"revision"`
	PublishedRevision *int       `json:"published_revision,omitempty"`
	Status            string     `json:"status"`
	ReviewerID        *string    `json:"reviewer_id,omitempty"`
	ReviewedAt        *time.Time `json:"reviewed_at,omitempty"`
	ReviewNote        string     `json:"review_note,omitempty"`
	CreatedAt         time.Time  `json:"created_at"`
	UpdatedAt         time.Time  `json:"updated_at"`
	Provenance        string     `json:"provenance"`
}

type contentSession struct {
	ctx      context.Context
	tx       pgx.Tx
	uid      uuid.UUID
	reviewer bool
}

func contentDecode(raw []byte, target any) error {
	if len(raw) == 0 || len(raw) > 65536 {
		return status.Error(codes.InvalidArgument, "CONTENT_INVALID_PAYLOAD")
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	first, err := d.Token()
	if err != nil || first != json.Delim('{') {
		return status.Error(codes.InvalidArgument, "CONTENT_OBJECT_REQUIRED")
	}
	seen := map[string]bool{}
	for d.More() {
		key, err := d.Token()
		if err != nil {
			return status.Error(codes.InvalidArgument, "CONTENT_INVALID_JSON")
		}
		name, ok := key.(string)
		if !ok || seen[name] {
			return status.Error(codes.InvalidArgument, "CONTENT_DUPLICATE_FIELD")
		}
		seen[name] = true
		var value json.RawMessage
		if d.Decode(&value) != nil || bytes.Equal(bytes.TrimSpace(value), []byte("null")) {
			return status.Error(codes.InvalidArgument, "CONTENT_INVALID_FIELD")
		}
	}
	if _, err := d.Token(); err != nil {
		return status.Error(codes.InvalidArgument, "CONTENT_INVALID_JSON")
	}
	d = json.NewDecoder(bytes.NewReader(raw))
	d.DisallowUnknownFields()
	if d.Decode(target) != nil || d.Decode(new(any)) != io.EOF {
		return status.Error(codes.InvalidArgument, "CONTENT_INVALID_FIELDS")
	}
	return nil
}

func contentUUID(text string) bool {
	id, err := uuid.Parse(text)
	return err == nil && id != uuid.Nil && text == id.String()
}

func (s *KnowledgeServer) Content(ctx context.Context, req *knowledgev1.ContentRequest) (*knowledgev1.ContentResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_REQUEST_REQUIRED")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Error(codes.Unavailable, "content storage unavailable")
	}
	defer tx.Rollback(ctx)
	var active bool
	if err := tx.QueryRow(ctx, "SELECT true FROM users WHERE id=$1 AND deleted_at IS NULL FOR SHARE", uid).Scan(&active); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Error(codes.PermissionDenied, "CONTENT_ACCOUNT_INACTIVE")
		}
		return nil, status.Error(codes.Internal, "read content account")
	}
	reviewer := false
	for _, id := range strings.Split(os.Getenv("KNOWLEDGE_CONTENT_REVIEWER_IDS"), ",") {
		if strings.TrimSpace(id) == uid.String() {
			reviewer = true
		}
	}
	c := &contentSession{ctx: ctx, tx: tx, uid: uid, reviewer: reviewer}
	var result any
	switch req.Operation {
	case "content.coverage":
		result, err = c.coverage(req.Payload)
	case "content.issue.create", "content.issue.list", "content.issue.update":
		result, err = c.issues(req.Operation, req.Payload)
	default:
		result, err = c.document(req.Operation, req.Payload)
	}
	if err != nil {
		if _, ok := status.FromError(err); ok {
			return nil, err
		}
		return nil, status.Error(codes.Internal, "content storage failure")
	}
	raw, err := json.Marshal(result)
	if err != nil {
		return nil, status.Error(codes.Internal, "encode content response")
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Error(codes.Unavailable, "content commit unconfirmed; retry the same request")
	}
	return &knowledgev1.ContentResponse{Payload: raw}, nil
}

func validateContentBody(b contentBody) error {
	if strings.TrimSpace(b.Title) == "" || utf8.RuneCountInString(b.Title) > 160 ||
		strings.TrimSpace(b.SourceTitle) == "" || utf8.RuneCountInString(b.SourceTitle) > 200 ||
		utf8.RuneCountInString(b.ChangeNote) > 2000 {
		return status.Error(codes.InvalidArgument, "CONTENT_TITLE_AND_SOURCE_REQUIRED")
	}
	for _, text := range []string{b.Explanation, b.WorkedExample, b.PracticePrompt, b.PracticeAnswer} {
		if !utf8.ValidString(text) || utf8.RuneCountInString(text) > 20000 {
			return status.Error(codes.InvalidArgument, "CONTENT_TEXT_TOO_LARGE")
		}
	}
	switch b.License {
	case "original", "cc_by", "cc_by_sa", "permission", "public_domain":
		if strings.TrimSpace(b.Explanation) == "" {
			return status.Error(codes.InvalidArgument, "CONTENT_EXPLANATION_REQUIRED")
		}
	case "reference_only":
		if b.SourceURL == "" || b.Explanation != "" || b.WorkedExample != "" || b.PracticePrompt != "" || b.PracticeAnswer != "" {
			return status.Error(codes.InvalidArgument, "REFERENCE_ONLY_REQUIRES_LINK_WITHOUT_COPIED_TEXT")
		}
	default:
		return status.Error(codes.InvalidArgument, "CONTENT_LICENSE_REQUIRED")
	}
	if b.SourceURL != "" {
		u, err := url.Parse(b.SourceURL)
		if err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Hostname() == "" || u.User != nil || len(b.SourceURL) > 2048 {
			return status.Error(codes.InvalidArgument, "CONTENT_INVALID_SOURCE_URL")
		}
	}
	raw, _ := json.Marshal(b)
	if len(raw) > 60000 {
		return status.Error(codes.InvalidArgument, "CONTENT_TEXT_TOO_LARGE")
	}
	return nil
}

func (c *contentSession) load(id string, published bool) (*contentDocument, error) {
	var doc contentDocument
	var raw []byte
	err := c.tx.QueryRow(c.ctx, `SELECT d.id::text,d.kp_id,d.author_id::text,r.revision,r.status,r.payload,
		r.reviewer_id::text,r.reviewed_at,r.review_note,d.created_at,d.updated_at,d.published_revision
		FROM knowledge_content_documents d JOIN knowledge_content_revisions r ON r.content_id=d.id
		AND r.revision=CASE WHEN $2 THEN d.published_revision ELSE d.current_revision END WHERE d.id=$1
		AND (NOT $2 OR EXISTS(SELECT 1 FROM users a WHERE a.id=d.author_id AND a.deleted_at IS NULL))`, id, published).
		Scan(&doc.ID, &doc.KpID, &doc.AuthorID, &doc.Revision, &doc.Status, &raw,
			&doc.ReviewerID, &doc.ReviewedAt, &doc.ReviewNote, &doc.CreatedAt, &doc.UpdatedAt, &doc.PublishedRevision)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "CONTENT_NOT_FOUND")
	}
	if err != nil {
		return nil, err
	}
	if json.Unmarshal(raw, &doc.contentBody) != nil {
		return nil, status.Error(codes.Internal, "invalid stored content")
	}
	doc.Provenance = "user_contribution"
	return &doc, nil
}

func (c *contentSession) event(id string, revision int, action, note string) error {
	_, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_events(content_id,revision,actor_id,action,note) VALUES($1,$2,$3,$4,$5)`,
		id, revision, c.uid, action, note)
	return err
}

func (c *contentSession) document(op string, raw []byte) (any, error) {
	var p contentRequest
	if err := contentDecode(raw, &p); err != nil {
		return nil, err
	}
	if p.KpID < 0 || p.BaseRevision < 0 || p.TargetRevision < 0 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_REFERENCE")
	}
	if op == "content.list" {
		return c.list(p)
	}
	switch op {
	case "content.get", "content.create", "content.update", "content.submit", "content.review", "content.publish", "content.rollback", "content.withdraw", "content.history":
	default:
		return nil, status.Error(codes.InvalidArgument, "CONTENT_UNKNOWN_OPERATION")
	}
	if !contentUUID(p.ID) {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_UUID_REQUIRED")
	}
	if op == "content.create" || op == "content.update" {
		if err := validateContentBody(p.contentBody); err != nil {
			return nil, err
		}
	}
	if op == "content.create" {
		return c.create(p)
	}
	var author *string
	var revision int
	err := c.tx.QueryRow(c.ctx, `SELECT author_id::text,current_revision FROM knowledge_content_documents WHERE id=$1 FOR UPDATE`, p.ID).
		Scan(&author, &revision)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "CONTENT_NOT_FOUND")
	}
	if err != nil {
		return nil, err
	}
	own := author != nil && *author == c.uid.String()
	if op == "content.get" || op == "content.history" {
		if op == "content.get" {
			return c.load(p.ID, !own && !c.reviewer)
		}
		return c.history(p.ID, own || c.reviewer, p.BeforeRevision, p.Limit)
	}
	doc, err := c.load(p.ID, false)
	if err != nil {
		return nil, err
	}
	if op == "content.update" || op == "content.submit" {
		if !own {
			return nil, status.Error(codes.PermissionDenied, "CONTENT_AUTHOR_REQUIRED")
		}
	} else if op == "content.withdraw" {
		if !own && !c.reviewer {
			return nil, status.Error(codes.PermissionDenied, "CONTENT_AUTHOR_OR_REVIEWER_REQUIRED")
		}
	} else if !c.reviewer || own {
		return nil, status.Error(codes.PermissionDenied, "INDEPENDENT_CONTENT_REVIEWER_REQUIRED")
	}
	body, _ := json.Marshal(p.contentBody)
	currentBody, _ := json.Marshal(doc.contentBody)
	if op == "content.update" && p.BaseRevision == revision-1 && bytes.Equal(body, currentBody) {
		return doc, nil
	}
	if op == "content.withdraw" && p.BaseRevision == revision-1 && doc.PublishedRevision == nil &&
		doc.Status == "changes_requested" && doc.ReviewedAt == nil && doc.ReviewNote == p.Reason {
		return doc, nil
	}
	if p.BaseRevision != revision || revision < 1 {
		return nil, status.Error(codes.Aborted, "CONTENT_REVISION_CONFLICT")
	}
	if utf8.RuneCountInString(p.Comment) > 2000 || utf8.RuneCountInString(p.Reason) > 2000 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_NOTE_TOO_LONG")
	}
	if op == "content.publish" || op == "content.rollback" {
		var active bool
		if err := c.tx.QueryRow(c.ctx, `SELECT EXISTS(SELECT 1 FROM users WHERE id=$1 AND deleted_at IS NULL)`, author).Scan(&active); err != nil {
			return nil, err
		}
		if !active {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_AUTHOR_INACTIVE")
		}
	}
	switch op {
	case "content.update":
		if revision >= 100 {
			return nil, status.Error(codes.ResourceExhausted, "CONTENT_REVISION_LIMIT")
		}
		if doc.Status == "in_review" {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_REVIEW_PENDING")
		}
		if p.KpID != 0 && p.KpID != doc.KpID {
			return nil, status.Error(codes.InvalidArgument, "CONTENT_KNOWLEDGE_POINT_IMMUTABLE")
		}
		revision++
		_, err = c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_revisions(content_id,revision,status,payload) VALUES($1,$2,'draft',$3)`, p.ID, revision, body)
	case "content.submit":
		if revision > 100 {
			return nil, status.Error(codes.ResourceExhausted, "CONTENT_REVISION_LIMIT")
		}
		if doc.Status == "in_review" {
			return doc, nil
		}
		if doc.Status != "draft" && doc.Status != "changes_requested" {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_DRAFT_REQUIRED")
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
		if (doc.Status == state || (state == "approved" && doc.Status == "published")) && doc.ReviewerID != nil &&
			*doc.ReviewerID == c.uid.String() && doc.ReviewNote == p.Comment {
			return doc, nil
		}
		if doc.Status != "in_review" || strings.TrimSpace(p.Comment) == "" {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_PENDING_REVIEW_AND_COMMENT_REQUIRED")
		}
		_, err = c.tx.Exec(c.ctx, `UPDATE knowledge_content_revisions SET status=$3,reviewer_id=$4,reviewed_at=clock_timestamp(),review_note=$5
			WHERE content_id=$1 AND revision=$2`, p.ID, revision, state, c.uid, p.Comment)
	case "content.publish":
		if doc.Status == "published" && doc.PublishedRevision != nil && *doc.PublishedRevision == revision {
			return doc, nil
		}
		if doc.Status != "approved" || doc.ReviewedAt == nil {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_APPROVAL_REQUIRED")
		}
		_, err = c.tx.Exec(c.ctx, `UPDATE knowledge_content_revisions SET status='published' WHERE content_id=$1 AND revision=$2`, p.ID, revision)
	case "content.rollback":
		if revision >= 100 {
			return nil, status.Error(codes.ResourceExhausted, "CONTENT_REVISION_LIMIT")
		}
		if p.TargetRevision < 1 || p.TargetRevision >= revision || strings.TrimSpace(p.Reason) == "" {
			return nil, status.Error(codes.InvalidArgument, "CONTENT_PRIOR_PUBLISHED_REVISION_AND_REASON_REQUIRED")
		}
		var target []byte
		err = c.tx.QueryRow(c.ctx, `SELECT payload FROM knowledge_content_revisions WHERE content_id=$1 AND revision=$2
			AND status='published' AND reviewed_at IS NOT NULL`, p.ID, p.TargetRevision).Scan(&target)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_ROLLBACK_TARGET_NOT_PUBLISHED")
		}
		if err == nil {
			revision++
			_, err = c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_revisions(content_id,revision,status,payload,reviewer_id,reviewed_at,review_note)
				VALUES($1,$2,'published',$3,$4,clock_timestamp(),$5)`, p.ID, revision, target, c.uid, p.Reason)
		}
	case "content.withdraw":
		if strings.TrimSpace(p.Reason) == "" || doc.PublishedRevision == nil {
			return nil, status.Error(codes.FailedPrecondition, "CONTENT_PUBLISHED_VERSION_AND_REASON_REQUIRED")
		}
		revision++
		_, err = c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_revisions(content_id,revision,status,payload,review_note)
			VALUES($1,$2,'changes_requested',$3,$4)`, p.ID, revision, currentBody, p.Reason)
	}
	if err != nil {
		return nil, err
	}
	published := op == "content.publish" || op == "content.rollback"
	if _, err := c.tx.Exec(c.ctx, `UPDATE knowledge_content_documents SET current_revision=$2,
		published_revision=CASE WHEN $4 THEN NULL WHEN $3 THEN $2 ELSE published_revision END,updated_at=clock_timestamp() WHERE id=$1`,
		p.ID, revision, published, op == "content.withdraw"); err != nil {
		return nil, err
	}
	action := strings.TrimPrefix(op, "content.")
	note := p.Comment
	if op == "content.update" {
		action, note = "edit", p.ChangeNote
	} else if op == "content.review" {
		action = p.Decision
	} else if op == "content.rollback" || op == "content.withdraw" {
		note = p.Reason
	}
	if err := c.event(p.ID, revision, action, note); err != nil {
		return nil, err
	}
	return c.load(p.ID, false)
}

func (c *contentSession) create(p contentRequest) (any, error) {
	if p.KpID < 1 || p.BaseRevision != 0 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_KNOWLEDGE_POINT_REQUIRED")
	}
	if _, err := c.tx.Exec(c.ctx, "SELECT pg_advisory_xact_lock(hashtextextended($1, 742))", c.uid.String()); err != nil {
		return nil, err
	}
	if _, err := c.tx.Exec(c.ctx, "SELECT pg_advisory_xact_lock(hashtextextended($1, 744))", p.ID); err != nil {
		return nil, err
	}
	var author *string
	var kp int64
	var original []byte
	body, _ := json.Marshal(p.contentBody)
	err := c.tx.QueryRow(c.ctx, `SELECT d.author_id::text,d.kp_id,r.payload FROM knowledge_content_documents d
		JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=1 WHERE d.id=$1`, p.ID).Scan(&author, &kp, &original)
	if err == nil {
		var old contentBody
		if json.Unmarshal(original, &old) != nil {
			return nil, status.Error(codes.Internal, "invalid original content")
		}
		canonical, _ := json.Marshal(old)
		if author == nil || *author != c.uid.String() || kp != p.KpID || !bytes.Equal(canonical, body) {
			return nil, status.Error(codes.AlreadyExists, "CONTENT_ID_CONFLICT")
		}
		return c.load(p.ID, false)
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	var count int
	if err := c.tx.QueryRow(c.ctx, `SELECT count(*) FROM knowledge_content_documents WHERE author_id=$1`, c.uid).Scan(&count); err != nil {
		return nil, err
	}
	if count >= 200 {
		return nil, status.Error(codes.ResourceExhausted, "CONTENT_CONTRIBUTION_LIMIT")
	}
	var exists bool
	if err := c.tx.QueryRow(c.ctx, `SELECT EXISTS(SELECT 1 FROM knowledge_points WHERE id=$1 AND level=3 AND NOT deprecated)`, p.KpID).Scan(&exists); err != nil {
		return nil, err
	}
	if !exists {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_ACTIVE_LEAF_REQUIRED")
	}
	if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_documents(id,kp_id,author_id,current_revision) VALUES($1,$2,$3,1)`, p.ID, p.KpID, c.uid); err != nil {
		return nil, err
	}
	if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_revisions(content_id,revision,status,payload) VALUES($1,1,'draft',$2)`, p.ID, body); err != nil {
		return nil, err
	}
	if err := c.event(p.ID, 1, "create", p.ChangeNote); err != nil {
		return nil, err
	}
	return c.load(p.ID, false)
}

func (c *contentSession) list(p contentRequest) (any, error) {
	if p.Scope == "" {
		p.Scope = "published"
	}
	if p.Scope != "published" && p.Scope != "mine" && p.Scope != "review" {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_SCOPE")
	}
	if p.Scope == "review" && !c.reviewer {
		return nil, status.Error(codes.PermissionDenied, "CONTENT_REVIEWER_REQUIRED")
	}
	if p.Limit == 0 {
		p.Limit = 50
	}
	if p.Cursor != "" && !contentUUID(p.Cursor) || p.Limit < 1 || p.Limit > 50 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_PAGE")
	}
	if p.Cursor == "" {
		p.Cursor = uuid.Nil.String()
	}
	rows, err := c.tx.Query(c.ctx, `SELECT id::text FROM knowledge_content_documents
		WHERE id>$1 AND ($2::bigint=0 OR kp_id=$2) AND
		(($3='published' AND published_revision IS NOT NULL AND EXISTS(SELECT 1 FROM users a WHERE a.id=author_id AND a.deleted_at IS NULL))
		OR ($3='mine' AND author_id=$4) OR $3='review')
		ORDER BY id LIMIT $5`, p.Cursor, p.KpID, p.Scope, c.uid, p.Limit+1)
	if err != nil {
		return nil, err
	}
	var ids []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return nil, err
		}
		ids = append(ids, id)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	more := len(ids) > p.Limit
	if more {
		ids = ids[:p.Limit]
	}
	items := make([]*contentDocument, 0, len(ids))
	for _, id := range ids {
		doc, err := c.load(id, p.Scope == "published")
		if err != nil {
			return nil, err
		}
		items = append(items, doc)
	}
	cursor := ""
	if more {
		cursor = ids[len(ids)-1]
	}
	return map[string]any{"items": items, "can_review": c.reviewer, "has_more": more, "next_cursor": cursor,
		"review_authority": "deployment_authorized_not_legal_teacher_certification"}, nil
}

func (c *contentSession) history(id string, private bool, before, limit int) (any, error) {
	if limit == 0 {
		limit = 40
	}
	if before < 0 || limit < 1 || limit > 40 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_HISTORY_PAGE")
	}
	if !private {
		if _, err := c.load(id, true); err != nil {
			return nil, err
		}
	}
	rows, err := c.tx.Query(c.ctx, `SELECT revision,status,payload,reviewer_id::text,reviewed_at,review_note,created_at
		FROM knowledge_content_revisions WHERE content_id=$1 AND ($2 OR status='published')
		AND ($3::integer=0 OR revision<$3) ORDER BY revision DESC LIMIT $4`, id, private, before, limit+1)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []map[string]any{}
	for rows.Next() {
		var revision int
		var state, note string
		var body []byte
		var reviewer *string
		var reviewed *time.Time
		var created time.Time
		if err := rows.Scan(&revision, &state, &body, &reviewer, &reviewed, &note, &created); err != nil {
			return nil, err
		}
		items = append(items, map[string]any{"revision": revision, "status": state, "content": json.RawMessage(body),
			"reviewer_id": reviewer, "reviewed_at": reviewed, "review_note": note, "created_at": created})
	}
	more := len(items) > limit
	if more {
		items = items[:limit]
	}
	next := 0
	if more {
		next = items[len(items)-1]["revision"].(int)
	}
	return map[string]any{"items": items, "limit": limit, "has_more": more, "next_before_revision": next}, rows.Err()
}
