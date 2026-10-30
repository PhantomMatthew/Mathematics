package server

import (
	"encoding/json"
	"errors"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/phantommatthew/mathematics/pkg/education"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func (c *contentSession) coverage(raw []byte) (any, error) {
	var p struct {
		CurriculumID int    `json:"curriculum_id"`
		Stage        string `json:"stage"`
	}
	if err := contentDecode(raw, &p); err != nil {
		return nil, err
	}
	if p.CurriculumID < 0 || p.CurriculumID > 32767 || p.Stage != "" && !education.ValidStage(p.Stage) {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_CURRICULUM")
	}
	rows, err := c.tx.Query(c.ctx, `SELECT c.id,c.subject_id,c.code,c.name,c.stage,c.metadata,
		count(DISTINCT k.id),count(DISTINCT k.id) FILTER(WHERE d.published_revision IS NOT NULL),
		count(DISTINCT d.id) FILTER(WHERE d.author_id=$3 OR $4),
		count(DISTINCT d.id) FILTER(WHERE r.status='in_review' AND (d.author_id=$3 OR $4)),
		count(DISTINCT k.id) FILTER(WHERE k.grade_range IS NULL OR isempty(k.grade_range))
		FROM curricula c LEFT JOIN knowledge_points k ON k.curriculum_id=c.id AND k.level=3 AND NOT k.deprecated
		LEFT JOIN knowledge_content_documents d ON d.kp_id=k.id
		LEFT JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=d.current_revision
		WHERE NOT c.deprecated AND ($1::integer=0 OR c.id=$1) AND ($2='' OR c.stage=$2)
		GROUP BY c.id ORDER BY c.subject_id,c.stage,c.id`, p.CurriculumID, p.Stage, c.uid, c.reviewer)
	if err != nil {
		return nil, err
	}
	items := []map[string]any{}
	byCurriculum := map[int]map[string]any{}
	for rows.Next() {
		var id, subject, leaves, published, contributions, pending, unknownGrade int
		var code, name, stage string
		var metadata []byte
		if err := rows.Scan(&id, &subject, &code, &name, &stage, &metadata, &leaves, &published, &contributions, &pending, &unknownGrade); err != nil {
			rows.Close()
			return nil, err
		}
		item := map[string]any{"curriculum_id": id, "subject_id": subject, "code": code, "name": name, "stage": stage,
			"metadata": json.RawMessage(metadata), "leaf_concepts": leaves, "published_concepts": published,
			"missing_reviewed_lessons": leaves - published, "visible_contributions": contributions, "visible_pending_reviews": pending,
			"unassigned_grade_concepts": unknownGrade, "grades": []map[string]any{}}
		items = append(items, item)
		byCurriculum[id] = item
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	grades, err := c.tx.Query(c.ctx, `SELECT c.id,g.grade,count(DISTINCT k.id),
		count(DISTINCT k.id) FILTER(WHERE d.published_revision IS NOT NULL)
		FROM curricula c CROSS JOIN generate_series(1,12) AS g(grade)
		LEFT JOIN knowledge_points k ON k.curriculum_id=c.id AND k.level=3 AND NOT k.deprecated AND k.grade_range @> g.grade
		LEFT JOIN knowledge_content_documents d ON d.kp_id=k.id
		WHERE NOT c.deprecated AND ($1::integer=0 OR c.id=$1) AND ($2='' OR c.stage=$2)
		AND ((c.stage='primary' AND g.grade<=6) OR (c.stage='junior' AND g.grade BETWEEN 7 AND 9)
			OR (c.stage='senior' AND g.grade>=10))
		GROUP BY c.id,g.grade ORDER BY c.id,g.grade`, p.CurriculumID, p.Stage)
	if err != nil {
		return nil, err
	}
	defer grades.Close()
	for grades.Next() {
		var id, grade, total, published int
		if err := grades.Scan(&id, &grade, &total, &published); err != nil {
			return nil, err
		}
		item := byCurriculum[id]
		if item != nil {
			item["grades"] = append(item["grades"].([]map[string]any), map[string]any{"grade": grade,
				"leaf_concepts": total, "published_concepts": published, "missing_reviewed_lessons": total - published})
		}
	}
	return map[string]any{"items": items, "can_review": c.reviewer, "coverage_basis": "active_leaf_concepts_with_published_lessons",
		"limitations": []string{"Published lessons do not certify a complete textbook, exercise set, or practical-skill assessment.",
			"Reviewer authorization is deployment-controlled, not legal teaching-qualification verification."}}, grades.Err()
}

type contentIssue struct {
	ID            string    `json:"id"`
	KpID          *int64    `json:"kp_id,omitempty"`
	ContentID     *string   `json:"content_id,omitempty"`
	Reason        string    `json:"reason"`
	Status        string    `json:"status"`
	Response      string    `json:"response"`
	CreatedAt     time.Time `json:"created_at"`
	UpdatedAt     time.Time `json:"updated_at"`
	BaseUpdatedAt string    `json:"base_updated_at,omitempty"`
	Cursor        string    `json:"cursor,omitempty"`
	Limit         int       `json:"limit,omitempty"`
}

func (c *contentSession) issues(op string, raw []byte) (any, error) {
	var p contentIssue
	if err := contentDecode(raw, &p); err != nil {
		return nil, err
	}
	if op == "content.issue.list" {
		if p.Limit == 0 {
			p.Limit = 50
		}
		if p.Limit < 1 || p.Limit > 100 || p.Cursor != "" && !contentUUID(p.Cursor) {
			return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_PAGE")
		}
		if p.Cursor == "" {
			p.Cursor = "00000000-0000-0000-0000-000000000000"
		}
		rows, err := c.tx.Query(c.ctx, `SELECT id::text,kp_id,content_id::text,reason,status,response,created_at,updated_at
			FROM knowledge_content_issues WHERE (author_id=$1 OR $2) AND id>$3 ORDER BY id LIMIT $4`, c.uid, c.reviewer, p.Cursor, p.Limit+1)
		if err != nil {
			return nil, err
		}
		defer rows.Close()
		items := []contentIssue{}
		for rows.Next() {
			var item contentIssue
			if err := rows.Scan(&item.ID, &item.KpID, &item.ContentID, &item.Reason, &item.Status, &item.Response, &item.CreatedAt, &item.UpdatedAt); err != nil {
				return nil, err
			}
			items = append(items, item)
		}
		more := len(items) > p.Limit
		if more {
			items = items[:p.Limit]
		}
		cursor := ""
		if more {
			cursor = items[len(items)-1].ID
		}
		return map[string]any{"items": items, "can_review": c.reviewer, "has_more": more, "next_cursor": cursor}, rows.Err()
	}
	if !contentUUID(p.ID) || utf8.RuneCountInString(p.Reason) > 2000 || utf8.RuneCountInString(p.Response) > 2000 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_ISSUE")
	}
	if op == "content.issue.create" {
		if strings.TrimSpace(p.Reason) == "" || p.KpID == nil && p.ContentID == nil || p.BaseUpdatedAt != "" ||
			p.Status != "" || p.Response != "" || p.ContentID != nil && !contentUUID(*p.ContentID) || p.KpID != nil && *p.KpID < 1 {
			return nil, status.Error(codes.InvalidArgument, "CONTENT_ISSUE_REFERENCE_AND_REASON_REQUIRED")
		}
		if _, err := c.tx.Exec(c.ctx, "SELECT pg_advisory_xact_lock(hashtextextended($1, 743))", c.uid.String()); err != nil {
			return nil, err
		}
		var owner *string
		var saved contentIssue
		err := c.tx.QueryRow(c.ctx, `SELECT author_id::text,kp_id,content_id::text,reason FROM knowledge_content_issues WHERE id=$1`, p.ID).
			Scan(&owner, &saved.KpID, &saved.ContentID, &saved.Reason)
		if err == nil {
			if p.KpID == nil && p.ContentID != nil {
				p.KpID = saved.KpID
			}
			a, _ := json.Marshal([]any{saved.KpID, saved.ContentID, saved.Reason})
			b, _ := json.Marshal([]any{p.KpID, p.ContentID, p.Reason})
			if owner == nil || *owner != c.uid.String() || string(a) != string(b) {
				return nil, status.Error(codes.AlreadyExists, "CONTENT_ISSUE_ID_CONFLICT")
			}
		} else if !errors.Is(err, pgx.ErrNoRows) {
			return nil, err
		} else {
			if p.ContentID != nil {
				doc, err := c.load(*p.ContentID, false)
				if err != nil {
					return nil, err
				}
				if !c.reviewer && (doc.AuthorID == nil || *doc.AuthorID != c.uid.String()) {
					if _, err := c.load(*p.ContentID, true); err != nil {
						return nil, err
					}
				}
				if p.KpID != nil && *p.KpID != doc.KpID {
					return nil, status.Error(codes.InvalidArgument, "CONTENT_ISSUE_KNOWLEDGE_POINT_MISMATCH")
				}
				p.KpID = &doc.KpID
			}
			var count int
			if err := c.tx.QueryRow(c.ctx, `SELECT count(*) FROM knowledge_content_issues WHERE author_id=$1`, c.uid).Scan(&count); err != nil {
				return nil, err
			}
			if count >= 100 {
				return nil, status.Error(codes.ResourceExhausted, "CONTENT_ISSUE_LIMIT")
			}
			var exists bool
			if err := c.tx.QueryRow(c.ctx, `SELECT EXISTS(SELECT 1 FROM knowledge_points WHERE id=$1 AND NOT deprecated)`, p.KpID).Scan(&exists); err != nil {
				return nil, err
			}
			if !exists {
				return nil, status.Error(codes.InvalidArgument, "CONTENT_KNOWLEDGE_POINT_NOT_FOUND")
			}
			if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_issues(id,author_id,kp_id,content_id,reason) VALUES($1,$2,$3,$4,$5)`,
				p.ID, c.uid, p.KpID, p.ContentID, p.Reason); err != nil {
				return nil, err
			}
		}
	} else {
		if !c.reviewer {
			return nil, status.Error(codes.PermissionDenied, "CONTENT_REVIEWER_REQUIRED")
		}
		if (p.Status != "open" && p.Status != "resolved" && p.Status != "dismissed") || strings.TrimSpace(p.Response) == "" {
			return nil, status.Error(codes.InvalidArgument, "CONTENT_ISSUE_DECISION_AND_RESPONSE_REQUIRED")
		}
		var saved contentIssue
		err := c.tx.QueryRow(c.ctx, `SELECT status,response,updated_at FROM knowledge_content_issues WHERE id=$1 FOR UPDATE`, p.ID).
			Scan(&saved.Status, &saved.Response, &saved.UpdatedAt)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Error(codes.NotFound, "CONTENT_ISSUE_NOT_FOUND")
		}
		if err != nil {
			return nil, err
		}
		base, err := time.Parse(time.RFC3339Nano, p.BaseUpdatedAt)
		if err != nil {
			return nil, status.Error(codes.InvalidArgument, "CONTENT_ISSUE_BASE_REQUIRED")
		}
		if saved.Status != p.Status || saved.Response != p.Response {
			if !base.Equal(saved.UpdatedAt) {
				return nil, status.Error(codes.Aborted, "CONTENT_ISSUE_VERSION_CONFLICT")
			}
			if _, err := c.tx.Exec(c.ctx, `UPDATE knowledge_content_issues SET status=$2,response=$3,resolver_id=$4,
				updated_at=clock_timestamp() WHERE id=$1`, p.ID, p.Status, p.Response, c.uid); err != nil {
				return nil, err
			}
		}
	}
	var result contentIssue
	err := c.tx.QueryRow(c.ctx, `SELECT id::text,kp_id,content_id::text,reason,status,response,created_at,updated_at
		FROM knowledge_content_issues WHERE id=$1`, p.ID).
		Scan(&result.ID, &result.KpID, &result.ContentID, &result.Reason, &result.Status, &result.Response, &result.CreatedAt, &result.UpdatedAt)
	return result, err
}
