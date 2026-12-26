package content

import (
	"encoding/json"
	"errors"
	"strings"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/phantommatthew/mathematics/pkg/education"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type reviewerGrant struct {
	Kind      *string
	SubjectID *int16
	TrackID   *int16
	Stage     *string
}

// ReviewerAuthority is an administrator (environment allow-list) or a set of grants.
// A grant matches only when every non-empty field matches the content.
type ReviewerAuthority struct {
	Admin  bool
	Grants []reviewerGrant
}

func (a ReviewerAuthority) Covers(kind string, subjectID int16, trackIDs []int16, stages []string) bool {
	if a.Admin {
		return true
	}
	for _, grant := range a.Grants {
		if grant.Kind != nil && *grant.Kind != kind {
			continue
		}
		if grant.SubjectID != nil && *grant.SubjectID != subjectID {
			continue
		}
		if grant.TrackID != nil && !containsInt16(trackIDs, *grant.TrackID) {
			continue
		}
		if grant.Stage != nil && !containsString(stages, *grant.Stage) {
			continue
		}
		return true
	}
	return false
}

func containsInt16(items []int16, want int16) bool {
	for _, item := range items {
		if item == want {
			return true
		}
	}
	return false
}

func (c *contentSession) loadGrants() error {
	if c.grantsLoaded {
		return nil
	}
	c.grantsLoaded = true
	c.authority.Admin = c.reviewer
	if c.reviewer {
		return nil
	}
	rows, err := c.tx.Query(c.ctx, `SELECT kind, subject_id, track_id, stage FROM content_reviewer_grants
		WHERE user_id=$1 AND revoked_at IS NULL`, c.uid)
	if err != nil {
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) && pgErr.Code == "42P01" {
			return nil
		}
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var grant reviewerGrant
		var kind, stage *string
		var subject, track *int16
		if err := rows.Scan(&kind, &subject, &track, &stage); err != nil {
			return err
		}
		grant.Kind, grant.SubjectID, grant.TrackID, grant.Stage = kind, subject, track, stage
		c.authority.Grants = append(c.authority.Grants, grant)
	}
	return rows.Err()
}

func (c *contentSession) covers(kind string, subjectID int16, tracks []int16, stages []string) (bool, error) {
	if err := c.loadGrants(); err != nil {
		return false, err
	}
	return c.authority.Covers(kind, subjectID, tracks, stages), nil
}

func (c *contentSession) reviewerOp(op string, raw []byte) (any, error) {
	if err := c.loadGrants(); err != nil {
		return nil, err
	}
	if !c.authority.Admin {
		return nil, status.Error(codes.PermissionDenied, "CONTENT_REVIEWER_ADMIN_REQUIRED")
	}
	var p contentRequest
	if op != "content.reviewer.list" {
		if err := contentDecode(raw, &p); err != nil {
			return nil, err
		}
	} else if len(raw) != 0 {
		if err := contentDecode(raw, &p); err != nil {
			return nil, err
		}
	}
	switch op {
	case "content.reviewer.list":
		return c.listGrants()
	case "content.reviewer.grant":
		return c.grantReviewer(p)
	case "content.reviewer.revoke":
		return c.revokeReviewer(p)
	default:
		return nil, status.Error(codes.InvalidArgument, "CONTENT_UNKNOWN_OPERATION")
	}
}

func (c *contentSession) grantReviewer(p contentRequest) (any, error) {
	if !contentUUID(p.ID) || !contentUUID(p.UserID) || strings.TrimSpace(p.EvidenceNote) == "" || utf8.RuneCountInString(p.EvidenceNote) > maxEvidence {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_REVIEWER_GRANT_INVALID")
	}
	if p.Kind != "" && p.Kind != "lesson" && p.Kind != "problem" && p.Kind != "paper" && p.Kind != "mnemonic" {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_REVIEWER_GRANT_INVALID")
	}
	if p.Stage != "" && !education.ValidStage(p.Stage) {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_REVIEWER_GRANT_INVALID")
	}
	if p.SubjectID < 0 || p.SubjectID > 32767 || p.TrackID < 0 || p.TrackID > 32767 {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_REVIEWER_GRANT_INVALID")
	}
	var existing []byte
	err := c.tx.QueryRow(c.ctx, `SELECT json_build_object('user_id', user_id::text, 'kind', kind, 'subject_id', subject_id,
		'track_id', track_id, 'stage', stage, 'evidence_note', evidence_note) FROM content_reviewer_grants WHERE id=$1`, p.ID).Scan(&existing)
	if err == nil {
		want, _ := json.Marshal(map[string]any{
			"user_id": p.UserID, "kind": nilIfEmpty(p.Kind), "subject_id": nilIfZero(p.SubjectID),
			"track_id": nilIfZero(p.TrackID), "stage": nilIfEmpty(p.Stage), "evidence_note": p.EvidenceNote,
		})
		var got, expected map[string]any
		_ = json.Unmarshal(existing, &got)
		_ = json.Unmarshal(want, &expected)
		if grantSame(got, expected) {
			return c.grantByID(p.ID)
		}
		return nil, status.Error(codes.AlreadyExists, "CONTENT_ID_CONFLICT")
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	_, err = c.tx.Exec(c.ctx, `INSERT INTO content_reviewer_grants(id, user_id, kind, subject_id, track_id, stage, evidence_note, granted_by)
		VALUES($1,$2,NULLIF($3,''),NULLIF($4,0),NULLIF($5,0),NULLIF($6,''),$7,$8)`,
		p.ID, p.UserID, p.Kind, p.SubjectID, p.TrackID, p.Stage, p.EvidenceNote, c.uid)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_REVIEWER_GRANT_INVALID")
	}
	return c.grantByID(p.ID)
}

func grantSame(got, want map[string]any) bool {
	for _, key := range []string{"user_id", "evidence_note"} {
		if got[key] != want[key] {
			return false
		}
	}
	for _, key := range []string{"kind", "stage", "subject_id", "track_id"} {
		if !jsonEqualish(got[key], want[key]) {
			return false
		}
	}
	return true
}

func jsonEqualish(a, b any) bool {
	if a == nil || a == "" {
		return b == nil || b == "" || b == float64(0)
	}
	if b == nil || b == "" {
		return a == nil || a == "" || a == float64(0)
	}
	ab, _ := json.Marshal(a)
	bb, _ := json.Marshal(b)
	return string(ab) == string(bb) || (isZeroNumber(a) && isZeroNumber(b))
}

func isZeroNumber(v any) bool {
	f, ok := v.(float64)
	return ok && f == 0
}

func nilIfEmpty(v string) any {
	if v == "" {
		return nil
	}
	return v
}

func nilIfZero(v int) any {
	if v == 0 {
		return nil
	}
	return v
}

func (c *contentSession) revokeReviewer(p contentRequest) (any, error) {
	if !contentUUID(p.ID) || strings.TrimSpace(p.Reason) == "" || utf8.RuneCountInString(p.Reason) > maxChangeNote {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_REVIEWER_GRANT_INVALID")
	}
	var revoked bool
	err := c.tx.QueryRow(c.ctx, `SELECT revoked_at IS NOT NULL FROM content_reviewer_grants WHERE id=$1 FOR UPDATE`, p.ID).Scan(&revoked)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "CONTENT_NOT_FOUND")
	}
	if err != nil {
		return nil, err
	}
	if !revoked {
		if _, err := c.tx.Exec(c.ctx, `UPDATE content_reviewer_grants SET revoked_at=clock_timestamp(), revoked_by=$2, revoke_reason=$3 WHERE id=$1`,
			p.ID, c.uid, p.Reason); err != nil {
			return nil, err
		}
	}
	return c.grantByID(p.ID)
}

func (c *contentSession) listGrants() (any, error) {
	rows, err := c.tx.Query(c.ctx, `SELECT id::text, user_id::text, kind, subject_id, track_id, stage, evidence_note,
		granted_by::text, granted_at, revoked_at FROM content_reviewer_grants ORDER BY granted_at, id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []map[string]any{}
	for rows.Next() {
		var id, userID, grantedBy, evidence string
		var kind, stage *string
		var subject, track *int16
		var granted any
		var revoked any
		if err := rows.Scan(&id, &userID, &kind, &subject, &track, &stage, &evidence, &grantedBy, &granted, &revoked); err != nil {
			return nil, err
		}
		items = append(items, map[string]any{
			"id": id, "user_id": userID, "kind": kind, "subject_id": subject, "track_id": track, "stage": stage,
			"evidence_note": evidence, "granted_by": grantedBy, "granted_at": granted, "revoked_at": revoked,
		})
	}
	return map[string]any{"items": items, "can_manage_reviewers": true}, rows.Err()
}

func (c *contentSession) grantByID(id string) (any, error) {
	rows, err := c.listGrants()
	if err != nil {
		return nil, err
	}
	for _, item := range rows.(map[string]any)["items"].([]map[string]any) {
		if item["id"] == id {
			item["can_manage_reviewers"] = true
			return item, nil
		}
	}
	return nil, status.Error(codes.NotFound, "CONTENT_NOT_FOUND")
}
