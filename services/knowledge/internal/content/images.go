package content

import (
	"encoding/json"
	"strings"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func (c *contentSession) authorizeImage(raw []byte) (any, error) {
	var p contentRequest
	if err := contentDecode(raw, &p); err != nil {
		return nil, err
	}
	if p.Key == "" || strings.Contains(p.Key, "..") || len(p.Key) > 512 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_IMAGE_KEY_INVALID")
	}
	allowed, err := c.imageReadable(p.Key)
	if err != nil {
		return nil, err
	}
	return map[string]any{"key": p.Key, "allowed": allowed}, nil
}

func (c *contentSession) imageReadable(key string) (bool, error) {
	prefix := "content/" + c.uid.String() + "/"
	if strings.HasPrefix(key, prefix) {
		return true, nil
	}
	var published bool
	if err := c.tx.QueryRow(c.ctx, `SELECT EXISTS(SELECT 1 FROM knowledge_content_published_images WHERE object_key=$1)`, key).Scan(&published); err != nil {
		return false, ignoreMissingIndex(err)
	}
	if published {
		return true, nil
	}
	rows, err := c.tx.Query(c.ctx, `SELECT d.author_id::text, d.kind, d.subject_id, r.payload
		FROM knowledge_content_documents d
		JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=d.current_revision
		WHERE position($1 in r.payload::text) > 0`, key)
	if err != nil {
		return false, err
	}
	defer rows.Close()
	for rows.Next() {
		var author, kind string
		var subject int16
		var payload []byte
		if err := rows.Scan(&author, &kind, &subject, &payload); err != nil {
			return false, err
		}
		if !payloadReferencesKey(payload, key) {
			continue
		}
		if author == c.uid.String() {
			return true, nil
		}
		tracks, stages := scopeFromPayload(kind, payload)
		ok, err := c.covers(kind, subject, tracks, stages)
		if err != nil {
			return false, err
		}
		if ok {
			return true, nil
		}
	}
	return false, rows.Err()
}

func scopeFromPayload(kind string, payload []byte) ([]int16, []string) {
	if kind == "paper" {
		var body PaperBody
		if json.Unmarshal(payload, &body) != nil {
			return nil, nil
		}
		var tracks []int16
		if body.TrackID != 0 {
			tracks = []int16{int16(body.TrackID)}
		}
		return tracks, body.Stages
	}
	var body ProblemBody
	if json.Unmarshal(payload, &body) != nil {
		return nil, nil
	}
	return nil, body.Stages
}

func payloadReferencesKey(payload []byte, key string) bool {
	var body struct {
		Images []string `json:"images"`
	}
	if err := json.Unmarshal(payload, &body); err != nil {
		return false
	}
	for _, image := range body.Images {
		if image == key {
			return true
		}
	}
	return false
}
