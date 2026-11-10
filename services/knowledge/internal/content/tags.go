package content

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func (c *contentSession) resolveProposedTags(contentID string, revision int, subjectID int16, proposed []ProposedTag, resolutions []TagResolution) error {
	if len(proposed) == 0 {
		return nil
	}
	byKey := map[string]TagResolution{}
	for _, resolution := range resolutions {
		if _, dup := byKey[resolution.Key]; dup {
			return status.Error(codes.InvalidArgument, "CONTENT_TAG_RESOLUTION_REQUIRED")
		}
		byKey[resolution.Key] = resolution
	}
	for _, tag := range proposed {
		resolution, ok := byKey[tag.Key]
		if !ok || (resolution.Decision != "accept" && resolution.Decision != "merge" && resolution.Decision != "reject") {
			return status.Error(codes.FailedPrecondition, "CONTENT_TAG_RESOLUTION_REQUIRED")
		}
		var existing int32
		err := c.tx.QueryRow(c.ctx, `SELECT tag_id FROM knowledge_content_tag_resolutions
			WHERE content_id=$1 AND revision=$2 AND proposal_key=$3`, contentID, revision, tag.Key).Scan(&existing)
		if err == nil {
			continue
		}
		if !errors.Is(err, pgx.ErrNoRows) {
			return err
		}
		var tagID *int32
		switch resolution.Decision {
		case "reject":
		case "merge":
			if resolution.TagID < 1 {
				return status.Error(codes.InvalidArgument, "PROBLEM_TAG_INVALID")
			}
			var facet string
			var tagSubject int16
			if err := c.tx.QueryRow(c.ctx, `SELECT facet, subject_id FROM competition_tags WHERE id=$1 AND NOT deprecated`, resolution.TagID).
				Scan(&facet, &tagSubject); err != nil || facet != tag.Facet || tagSubject != subjectID {
				return status.Error(codes.InvalidArgument, "PROBLEM_TAG_INVALID")
			}
			tagID = &resolution.TagID
		case "accept":
			var same int32
			err = c.tx.QueryRow(c.ctx, `SELECT id FROM competition_tags WHERE facet=$1 AND subject_id=$2 AND name=$3`, tag.Facet, subjectID, tag.Name).Scan(&same)
			if err == nil {
				return status.Error(codes.AlreadyExists, "CONTENT_TAG_PROPOSAL_CONFLICT")
			}
			if !errors.Is(err, pgx.ErrNoRows) {
				return err
			}
			code, err := proposalCode(tag.Facet, subjectID)
			if err != nil {
				return err
			}
			var id int32
			if err := c.tx.QueryRow(c.ctx, `INSERT INTO competition_tags(code, facet, subject_id, name, stages, visibility, origin, proposed_by, approved_by, source_content_id)
				VALUES($1,$2,$3,$4,$5,'visible','proposal',$6,$7,$8) RETURNING id`,
				code, tag.Facet, subjectID, tag.Name, []string{"primary", "junior", "senior"}, c.uid, c.uid, contentID).Scan(&id); err != nil {
				return err
			}
			tagID = &id
		}
		if _, err := c.tx.Exec(c.ctx, `INSERT INTO knowledge_content_tag_resolutions(content_id, revision, proposal_key, decision, tag_id, resolver_id)
			VALUES($1,$2,$3,$4,$5,$6)`, contentID, revision, tag.Key, resolution.Decision, tagID, c.uid); err != nil {
			return err
		}
	}
	return nil
}

func proposalCode(facet string, subjectID int16) (string, error) {
	var buf [4]byte
	if _, err := rand.Read(buf[:]); err != nil {
		return "", err
	}
	return fmt.Sprintf("%s.s%d.p%s", facet, subjectID, hex.EncodeToString(buf[:])), nil
}

func (c *contentSession) acceptedTagIDs(contentID string, revision int, explicit []int32) ([]int32, error) {
	rows, err := c.tx.Query(c.ctx, `SELECT tag_id FROM knowledge_content_tag_resolutions
		WHERE content_id=$1 AND revision=$2 AND decision <> 'reject' AND tag_id IS NOT NULL`, contentID, revision)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := append([]int32{}, explicit...)
	seen := map[int32]bool{}
	for _, id := range out {
		seen[id] = true
	}
	for rows.Next() {
		var id int32
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		if !seen[id] {
			out = append(out, id)
			seen[id] = true
		}
	}
	return out, rows.Err()
}
