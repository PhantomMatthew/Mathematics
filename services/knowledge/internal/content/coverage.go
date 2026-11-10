package content

import (
	"encoding/json"

	"github.com/phantommatthew/mathematics/pkg/education"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func (c *contentSession) coverage(raw []byte) (any, error) {
	var p struct {
		CurriculumID int    `json:"curriculum_id"`
		Stage        string `json:"stage"`
		TrackID      int    `json:"track_id"`
	}
	if err := contentDecode(raw, &p); err != nil {
		return nil, err
	}
	if p.TrackID > 0 {
		return c.trackCoverage(p.TrackID)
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
	return map[string]any{"items": items, "can_review": c.reviewer, "can_manage_reviewers": c.reviewer, "coverage_basis": "active_leaf_concepts_with_published_lessons",
		"limitations": []string{"Published lessons do not certify a complete textbook, exercise set, or practical-skill assessment.",
			"Reviewer authorization is deployment-controlled, not legal teaching-qualification verification."}}, grades.Err()
}

func (c *contentSession) trackCoverage(trackID int) (any, error) {
	if trackID > 32767 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_INVALID_CURRICULUM")
	}
	rows, err := c.tx.Query(c.ctx, `SELECT k.competition_level, count(DISTINCT k.id),
		count(DISTINCT k.id) FILTER (WHERE EXISTS (
			SELECT 1 FROM knowledge_content_published_kps pk
			JOIN knowledge_content_published_meta m ON m.content_id = pk.content_id
			WHERE pk.kp_id = k.id AND m.kind = 'problem'))
		FROM knowledge_points k
		WHERE k.track_id = $1 AND k.level = 3 AND NOT k.deprecated
		GROUP BY k.competition_level ORDER BY k.competition_level`, trackID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []map[string]any{}
	for rows.Next() {
		var level string
		var nodes, published int
		if err := rows.Scan(&level, &nodes, &published); err != nil {
			return nil, err
		}
		items = append(items, map[string]any{"competition_level": level, "leaf_concepts": nodes, "published_concepts": published, "missing_reviewed_problems": nodes - published})
	}
	return map[string]any{"track_id": trackID, "items": items, "can_review": c.reviewer, "can_manage_reviewers": c.reviewer,
		"coverage_basis": "active_track_leaves_with_published_problems"}, rows.Err()
}
