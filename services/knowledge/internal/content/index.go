package content

import (
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/phantommatthew/mathematics/pkg/education"
)

func (c *contentSession) refreshPublishedIndex(id string) error {
	var kind string
	var published *int
	err := c.tx.QueryRow(c.ctx, `SELECT kind, published_revision FROM knowledge_content_documents WHERE id=$1`, id).Scan(&kind, &published)
	if err != nil {
		return err
	}
	if err := c.deletePublishedIndex(id); err != nil {
		return ignoreMissingIndex(err)
	}
	if published == nil {
		if kind == "problem" {
			return c.withdrawReferencingPapers(id)
		}
		return nil
	}
	switch kind {
	case "lesson", "mnemonic":
		return ignoreMissingIndex(c.indexLesson(id, *published))
	case "problem":
		return ignoreMissingIndex(c.indexProblem(id, *published))
	case "paper":
		return ignoreMissingIndex(c.indexPaper(id, *published))
	default:
		return nil
	}
}

func ignoreMissingIndex(err error) error {
	var pgErr *pgconn.PgError
	if errors.As(err, &pgErr) && (pgErr.Code == "42P01" || pgErr.Code == "42703") {
		return nil
	}
	return err
}

func (c *contentSession) deletePublishedIndex(id string) error {
	for _, table := range []string{
		"knowledge_content_published_meta", "knowledge_content_published_kps",
		"knowledge_content_published_tags", "knowledge_content_published_images",
	} {
		if _, err := c.tx.Exec(c.ctx, `DELETE FROM `+table+` WHERE content_id=$1`, id); err != nil {
			return err
		}
	}
	return nil
}

func (c *contentSession) indexLesson(id string, revision int) error {
	var subject int16
	var track pgtype.Int2
	var title, kind string
	var lower, upper pgtype.Int4
	err := c.tx.QueryRow(c.ctx, `SELECT k.subject_id, k.track_id,
		CASE WHEN d.kind='mnemonic' THEN r.payload->'mnemonic'->>'title' ELSE r.payload->>'title' END,
		lower(k.grade_range), upper(k.grade_range)-1,d.kind
		FROM knowledge_content_documents d
		JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=$2
		JOIN knowledge_points k ON k.id=d.kp_id
		WHERE d.id=$1`, id, revision).Scan(&subject, &track, &title, &lower, &upper, &kind)
	if err != nil {
		return err
	}
	stages := stagesForGrades(lower, upper)
	if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_published_meta(content_id, kind, subject_id, track_id, stages, title)
		VALUES($1,$6,$2,$3,$4,$5)`, id, subject, track, stages, title, kind); err != nil {
		return err
	}
	_, err = c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_published_kps(content_id, kp_id)
		SELECT id, kp_id FROM knowledge_content_documents WHERE id=$1 AND kp_id IS NOT NULL`, id)
	return err
}

func stagesForGrades(lower, upper pgtype.Int4) []string {
	if !lower.Valid {
		return []string{}
	}
	hi := lower.Int32
	if upper.Valid {
		hi = upper.Int32
	}
	seen := map[string]bool{}
	out := []string{}
	for grade := lower.Int32; grade <= hi; grade++ {
		stage := education.StageForGrade(int(grade))
		if stage != "" && !seen[stage] {
			seen[stage] = true
			out = append(out, stage)
		}
	}
	return out
}

func (c *contentSession) indexProblem(id string, revision int) error {
	var subject int16
	var raw []byte
	if err := c.tx.QueryRow(c.ctx, `SELECT d.subject_id, r.payload FROM knowledge_content_documents d
		JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=$2 WHERE d.id=$1`, id, revision).
		Scan(&subject, &raw); err != nil {
		return err
	}
	var body ProblemBody
	if json.Unmarshal(raw, &body) != nil {
		return errors.New("invalid stored problem")
	}
	var track any
	if body.KpIDs != nil {
		var trackID pgtype.Int2
		_ = c.tx.QueryRow(c.ctx, `SELECT track_id FROM knowledge_points WHERE id=$1`, body.KpIDs[0]).Scan(&trackID)
		if trackID.Valid {
			track = trackID.Int16
		}
	}
	total := 0.0
	for _, part := range body.Parts {
		total += part.MaxScore
	}
	if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_published_meta(content_id, kind, subject_id, track_id, competition_level, year, stages, contest_tag_id, title, total_score)
		VALUES($1,'problem',$2,$3,$4,$5,$6,$7,$8,$9)`,
		id, subject, track, nullString(body.CompetitionLevel), body.Provenance.Year, body.Stages, body.Provenance.ContestTagID, body.Title, total); err != nil {
		return err
	}
	for _, kp := range body.KpIDs {
		if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_published_kps(content_id, kp_id) VALUES($1,$2)`, id, kp); err != nil {
			return err
		}
	}
	tags, err := c.acceptedTagIDs(id, revision, body.TagIDs)
	if err != nil {
		return err
	}
	for _, tag := range tags {
		if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_published_tags(content_id, tag_id) VALUES($1,$2) ON CONFLICT DO NOTHING`, id, tag); err != nil {
			return err
		}
	}
	for _, key := range body.Images {
		if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_published_images(content_id, object_key) VALUES($1,$2)`, id, key); err != nil {
			return err
		}
	}
	return nil
}

func (c *contentSession) indexPaper(id string, revision int) error {
	var subject int16
	var raw []byte
	if err := c.tx.QueryRow(c.ctx, `SELECT d.subject_id, r.payload FROM knowledge_content_documents d
		JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=$2 WHERE d.id=$1`, id, revision).
		Scan(&subject, &raw); err != nil {
		return err
	}
	var body PaperBody
	if json.Unmarshal(raw, &body) != nil {
		return errors.New("invalid stored paper")
	}
	total, err := paperScore(c.ctx, c.tx, body)
	if err != nil {
		return err
	}
	var track any
	if body.TrackID != 0 {
		track = body.TrackID
	}
	if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_published_meta(content_id, kind, subject_id, track_id, competition_level, year, stages, contest_tag_id, title, total_score)
		VALUES($1,'paper',$2,$3,$4,$5,$6,$7,$8,$9)`,
		id, subject, track, nullString(body.CompetitionLevel), body.Year, body.Stages, body.ContestTagID, body.Title, total); err != nil {
		return err
	}
	return nil
}

func nullString(v string) any {
	if v == "" {
		return nil
	}
	return v
}

func (c *contentSession) withdrawReferencingPapers(problemID string) error {
	rows, err := c.tx.Query(c.ctx, `SELECT d.id::text, d.current_revision, r.payload
		FROM knowledge_content_documents d
		JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=d.published_revision
		WHERE d.kind='paper' AND d.published_revision IS NOT NULL AND r.payload::text LIKE '%' || $1 || '%'`, problemID)
	if err != nil {
		return ignoreMissingIndex(err)
	}
	defer rows.Close()
	type hit struct {
		id      string
		rev     int
		payload []byte
	}
	var hits []hit
	for rows.Next() {
		var item hit
		if err := rows.Scan(&item.id, &item.rev, &item.payload); err != nil {
			return err
		}
		var paper PaperBody
		if json.Unmarshal(item.payload, &paper) != nil || !paperReferences(paper, problemID) {
			continue
		}
		hits = append(hits, item)
	}
	if err := rows.Err(); err != nil {
		return err
	}
	for _, item := range hits {
		next := item.rev + 1
		if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_revisions(content_id, revision, status, payload, review_note)
			VALUES($1,$2,'changes_requested',$3,'problem_withdrawn')`, item.id, next, item.payload); err != nil {
			return err
		}
		if _, err := c.tx.Exec(c.ctx, `UPDATE knowledge_content_documents SET current_revision=$2, published_revision=NULL, updated_at=clock_timestamp() WHERE id=$1`, item.id, next); err != nil {
			return err
		}
		if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_events(content_id, revision, actor_id, action, note) VALUES($1,$2,$3,'withdraw','problem_withdrawn')`,
			item.id, next, c.uid); err != nil {
			return err
		}
		if err := c.deletePublishedIndex(item.id); err != nil {
			return err
		}
	}
	return nil
}

func paperReferences(paper PaperBody, problemID string) bool {
	for _, section := range paper.Sections {
		for _, item := range section.Items {
			if item.ContentID == problemID {
				return true
			}
		}
	}
	return false
}
