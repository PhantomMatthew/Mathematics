package server

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"os"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/phantommatthew/mathematics/pkg/auth"
)

var familyReferenceRE = regexp.MustCompile(`^[A-Za-z0-9._:-]{0,200}$`)

func configuredCaseOperators() map[uuid.UUID]bool {
	result := map[uuid.UUID]bool{}
	raw := strings.TrimSpace(os.Getenv("FAMILY_CASE_OPERATOR_IDS"))
	if raw == "" {
		return result
	}
	parts := strings.Split(raw, ",")
	if len(parts) > 100 {
		return result
	}
	for _, part := range parts {
		id := strings.TrimSpace(part)
		if !familyID(id) {
			// A malformed allowlist disables the entire operator surface.
			return map[uuid.UUID]bool{}
		}
		result[uuid.MustParse(id)] = true
	}
	return result
}

func familyCaseReason(reason string) bool {
	if !utf8.ValidString(reason) || strings.TrimSpace(reason) == "" || utf8.RuneCountInString(reason) > 2000 {
		return false
	}
	for _, r := range reason {
		if unicode.IsControl(r) && r != '\n' && r != '\t' {
			return false
		}
	}
	return true
}

type adjudicationCase struct {
	ID                 string    `json:"id"`
	DisputeID          string    `json:"dispute_id"`
	RelationshipID     string    `json:"relationship_id"`
	ReporterID         string    `json:"reporter_id"`
	ParentID           string    `json:"parent_id"`
	ChildID            string    `json:"child_id"`
	Status             string    `json:"status"`
	Revision           int       `json:"revision"`
	Reason             string    `json:"reason"`
	ExternalReference  string    `json:"external_reference"`
	Decision           string    `json:"decision"`
	AppealCount        int       `json:"appeal_count"`
	CreatedAt          time.Time `json:"created_at"`
	UpdatedAt          time.Time `json:"updated_at"`
	ExpiresAt          time.Time `json:"expires_at"`
	LegalVerified      bool      `json:"legal_identity_verified"`
	SharedAccess       bool      `json:"shared_access_restored"`
	assignedOperatorID string
}

const adjudicationSelect = `SELECT id::text,dispute_id::text,relationship_id::text,reporter_id::text,
	parent_id::text,child_id::text,status,revision,reason,external_reference,decision,appeal_count,
	created_at,updated_at,expires_at,COALESCE(assigned_operator::text,'') FROM family_adjudication_cases `

func scanAdjudication(row pgx.Row) (adjudicationCase, error) {
	var c adjudicationCase
	err := row.Scan(&c.ID, &c.DisputeID, &c.RelationshipID, &c.ReporterID, &c.ParentID, &c.ChildID,
		&c.Status, &c.Revision, &c.Reason, &c.ExternalReference, &c.Decision, &c.AppealCount,
		&c.CreatedAt, &c.UpdatedAt, &c.ExpiresAt, &c.assignedOperatorID)
	return c, err
}

type caseAuditEntry struct {
	Revision          int       `json:"revision"`
	ActorID           string    `json:"actor_id"`
	Action            string    `json:"action"`
	Reason            string    `json:"reason"`
	ExternalReference string    `json:"external_reference"`
	Decision          string    `json:"decision"`
	CreatedAt         time.Time `json:"created_at"`
}

type caseMutation struct {
	ID                string `json:"id"`
	RequestID         string `json:"request_id"`
	ExpectedRevision  int    `json:"expected_revision"`
	DisputeID         string `json:"dispute_id"`
	Reason            string `json:"reason"`
	ExternalReference string `json:"external_reference"`
	Decision          string `json:"decision"`
}

type caseMutationBase struct {
	ID               string `json:"id"`
	RequestID        string `json:"request_id"`
	ExpectedRevision int    `json:"expected_revision"`
}

// Each operation has its own decoder; an otherwise valid field on another
// operation must not be silently accepted here.
func decodeCaseMutation(op string, raw []byte) (caseMutation, error) {
	var p caseMutation
	switch op {
	case "case.create":
		var body struct {
			ID                string `json:"id"`
			RequestID         string `json:"request_id"`
			DisputeID         string `json:"dispute_id"`
			Reason            string `json:"reason"`
			ExternalReference string `json:"external_reference"`
		}
		if err := familyDecode(raw, &body); err != nil {
			return p, err
		}
		p.ID, p.RequestID, p.DisputeID, p.Reason, p.ExternalReference = body.ID, body.RequestID, body.DisputeID, body.Reason, body.ExternalReference
	case "case.operator.accept":
		var body caseMutationBase
		if err := familyDecode(raw, &body); err != nil {
			return p, err
		}
		p.ID, p.RequestID, p.ExpectedRevision = body.ID, body.RequestID, body.ExpectedRevision
	case "case.operator.request_info":
		var body struct {
			caseMutationBase
			Reason string `json:"reason"`
		}
		if err := familyDecode(raw, &body); err != nil {
			return p, err
		}
		p.ID, p.RequestID, p.ExpectedRevision, p.Reason = body.ID, body.RequestID, body.ExpectedRevision, body.Reason
	case "case.operator.decide":
		var body struct {
			caseMutationBase
			Reason            string `json:"reason"`
			ExternalReference string `json:"external_reference"`
			Decision          string `json:"decision"`
		}
		if err := familyDecode(raw, &body); err != nil {
			return p, err
		}
		p.ID, p.RequestID, p.ExpectedRevision = body.ID, body.RequestID, body.ExpectedRevision
		p.Reason, p.ExternalReference, p.Decision = body.Reason, body.ExternalReference, body.Decision
	case "case.submit_info", "case.appeal":
		var body struct {
			caseMutationBase
			Reason            string `json:"reason"`
			ExternalReference string `json:"external_reference"`
		}
		if err := familyDecode(raw, &body); err != nil {
			return p, err
		}
		p.ID, p.RequestID, p.ExpectedRevision = body.ID, body.RequestID, body.ExpectedRevision
		p.Reason, p.ExternalReference = body.Reason, body.ExternalReference
	default:
		return p, familyInvalid("FAMILY_UNKNOWN_OPERATION")
	}
	if !familyID(p.ID) || !familyID(p.RequestID) || !familyReferenceRE.MatchString(p.ExternalReference) {
		return p, familyInvalid("FAMILY_INVALID_CASE")
	}
	if op == "case.create" {
		if !familyID(p.DisputeID) {
			return p, familyInvalid("FAMILY_INVALID_CASE")
		}
	} else if p.ExpectedRevision < 1 || p.ExpectedRevision > 100 {
		return p, familyInvalid("FAMILY_CASE_REVISION_REQUIRED")
	}
	if op != "case.operator.accept" && !familyCaseReason(p.Reason) {
		return p, familyInvalid("FAMILY_CASE_REASON_REQUIRED")
	}
	if op == "case.operator.decide" && p.Decision != "uphold_restriction" && p.Decision != "close_no_finding" {
		return p, familyInvalid("FAMILY_INVALID_CASE_DECISION")
	}
	return p, nil
}

func (s *UserServer) familyCase(f *familySession, claims *auth.Claims, op string, raw []byte) (any, error) {
	operator := s.caseOperators[f.actor] && claims.Type == auth.TokenAccess && claims.DeviceID != uuid.Nil
	ready := len(s.caseOperators) != 0
	if op == "case.capabilities" {
		if err := familyDecode(raw, &struct{}{}); err != nil {
			return nil, err
		}
		message := ""
		if !ready {
			message = "Human review is not configured. Reports remain blocked; contact the service operator to configure FAMILY_CASE_OPERATOR_IDS. No legal identity verification or automatic restoration is available."
		}
		return map[string]any{"human_review_ready": ready, "is_operator": operator, "blocked_message": message,
			"legal_identity_verified": false, "shared_access_restored": false, "retention_days": 365}, nil
	}
	operatorAction := strings.HasPrefix(op, "case.operator.")
	if operatorAction {
		if !ready {
			return nil, status.Error(codes.FailedPrecondition, "FAMILY_HUMAN_REVIEW_UNAVAILABLE: configure FAMILY_CASE_OPERATOR_IDS; reports remain blocked")
		}
		if !operator {
			return nil, familyDenied()
		}
	}
	// Bounded opportunistic retention: no new scheduler/identity-document store.
	if _, err := f.tx.Exec(f.ctx, `DELETE FROM family_adjudication_cases WHERE id IN
		(SELECT id FROM family_adjudication_cases WHERE tenant_id=$1 AND expires_at<=clock_timestamp()
		ORDER BY expires_at LIMIT 100)`, f.tenant); err != nil {
		return nil, err
	}
	if op == "case.list" || op == "case.operator.list" {
		return f.listCases(raw, operatorAction)
	}
	if op == "case.get" {
		var p struct {
			ID string `json:"id"`
		}
		if err := familyDecode(raw, &p); err != nil {
			return nil, err
		}
		if !familyID(p.ID) {
			return nil, familyInvalid("FAMILY_INVALID_ID")
		}
		c, err := f.caseByID(p.ID)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, familyDenied()
		}
		if err != nil {
			return nil, err
		}
		if !caseParticipant(c, f.actor) && !operator {
			return nil, familyDenied()
		}
		return f.caseDetail(c)
	}
	p, err := decodeCaseMutation(op, raw)
	if err != nil {
		return nil, err
	}
	action := strings.TrimPrefix(strings.TrimPrefix(op, "case."), "operator.")
	canonical, err := json.Marshal(struct {
		Action  string       `json:"action"`
		Payload caseMutation `json:"payload"`
	}{action, p})
	if err != nil {
		return nil, err
	}
	digest := sha256.Sum256(canonical)
	c, err := f.caseByID(p.ID)
	if err == nil {
		if operatorAction {
			// Staff cannot adjudicate their own report or relationship.
			if caseParticipant(c, f.actor) {
				return nil, familyDenied()
			}
		} else if !caseParticipant(c, f.actor) {
			return nil, familyDenied()
		}
		replayed, found, err := f.replayCase(p, digest[:])
		if err != nil || found {
			return replayed, err
		}
		if op == "case.create" {
			return nil, familyConflict()
		}
		return f.mutateCase(c, p, action, digest[:])
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	if op != "case.create" {
		return nil, familyDenied()
	}
	return f.createCase(p, digest[:])
}

func caseParticipant(c adjudicationCase, actor uuid.UUID) bool {
	return c.ParentID == actor.String() || c.ChildID == actor.String()
}

func (f *familySession) caseByID(id string) (adjudicationCase, error) {
	return scanAdjudication(f.tx.QueryRow(f.ctx, adjudicationSelect+
		`WHERE id=$1 AND tenant_id=$2 AND expires_at>clock_timestamp()`, id, f.tenant))
}

func (f *familySession) listCases(raw []byte, operator bool) (any, error) {
	var p familyPage
	if err := familyDecode(raw, &p); err != nil {
		return nil, err
	}
	if err := p.validate(); err != nil {
		return nil, err
	}
	filter := ` AND (parent_id=$2 OR child_id=$2)`
	if operator {
		filter = ` AND parent_id<>$2 AND child_id<>$2 AND reporter_id<>$2`
	}
	rows, err := f.tx.Query(f.ctx, adjudicationSelect+`WHERE tenant_id=$1 AND expires_at>clock_timestamp()`+
		filter+` AND id>$3 ORDER BY id LIMIT $4`, f.tenant, f.actor, p.Cursor, p.Limit+1)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []adjudicationCase{}
	for rows.Next() {
		c, err := scanAdjudication(rows)
		if err != nil {
			return nil, err
		}
		items = append(items, c)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	next := ""
	if len(items) > p.Limit {
		items = items[:p.Limit]
		next = items[len(items)-1].ID
	}
	return familyList{Items: items, NextCursor: next}, nil
}

func (f *familySession) caseDetail(c adjudicationCase) (any, error) {
	rows, err := f.tx.Query(f.ctx, `SELECT revision,actor_id::text,action,reason,external_reference,decision,created_at
		FROM family_case_events WHERE case_id=$1 ORDER BY revision LIMIT 100`, c.ID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	entries := []caseAuditEntry{}
	for rows.Next() {
		var e caseAuditEntry
		if err := rows.Scan(&e.Revision, &e.ActorID, &e.Action, &e.Reason, &e.ExternalReference, &e.Decision, &e.CreatedAt); err != nil {
			return nil, err
		}
		entries = append(entries, e)
	}
	return struct {
		adjudicationCase
		Audit []caseAuditEntry `json:"audit"`
	}{c, entries}, rows.Err()
}

func (f *familySession) replayCase(p caseMutation, hash []byte) (any, bool, error) {
	var storedHash, response []byte
	var actor string
	err := f.tx.QueryRow(f.ctx, `SELECT actor_id::text,request_hash,response FROM family_case_events
		WHERE case_id=$1 AND request_id=$2`, p.ID, p.RequestID).Scan(&actor, &storedHash, &response)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	if actor != f.actor.String() || string(storedHash) != string(hash) {
		return nil, true, familyConflict()
	}
	return json.RawMessage(response), true, nil
}

func (f *familySession) createCase(p caseMutation, hash []byte) (any, error) {
	var d familyDispute
	d, err := scanFamilyDispute(f.tx.QueryRow(f.ctx, familyDisputeSelect+
		`WHERE id=$1 AND tenant_id=$2 AND (parent_id=$3 OR child_id=$3)`, p.DisputeID, f.tenant, f.actor))
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, familyDenied()
	}
	if err != nil {
		return nil, err
	}
	var count int
	var exists bool
	if err := f.tx.QueryRow(f.ctx, `SELECT
		GREATEST(
			(SELECT count(*) FROM family_adjudication_cases WHERE tenant_id=$1
				AND (parent_id=$2 OR child_id=$2) AND expires_at>clock_timestamp()),
			(SELECT count(*) FROM family_adjudication_cases WHERE tenant_id=$1
				AND (parent_id=$3 OR child_id=$3) AND expires_at>clock_timestamp())),
		EXISTS(SELECT 1 FROM family_adjudication_cases WHERE dispute_id=$4)`,
		f.tenant, d.ParentID, d.ChildID, p.DisputeID).Scan(&count, &exists); err != nil {
		return nil, err
	}
	if exists {
		return nil, familyConflict()
	}
	if count >= 20 {
		return nil, status.Error(codes.ResourceExhausted, "FAMILY_CASE_LIMIT")
	}
	tag, err := f.tx.Exec(f.ctx, `INSERT INTO family_adjudication_cases
		(id,tenant_id,dispute_id,relationship_id,reporter_id,parent_id,child_id,status,reason,external_reference)
		VALUES($1,$2,$3,$4,$5,$6,$7,'submitted',$8,$9) ON CONFLICT DO NOTHING`,
		p.ID, f.tenant, p.DisputeID, d.RelationshipID, f.actor, d.ParentID, d.ChildID, p.Reason, p.ExternalReference)
	if err != nil {
		return nil, err
	}
	if tag.RowsAffected() != 1 {
		return nil, familyConflict()
	}
	c, err := f.caseByID(p.ID)
	if err != nil {
		return nil, err
	}
	if err := f.blockCaseSharing(c); err != nil {
		return nil, err
	}
	return f.appendCaseEvent(c, p, "create", hash)
}

func (f *familySession) mutateCase(c adjudicationCase, p caseMutation, action string, hash []byte) (any, error) {
	if c.Revision != p.ExpectedRevision {
		return nil, familyConflict()
	}
	if c.Revision >= 100 {
		return nil, status.Error(codes.ResourceExhausted, "FAMILY_CASE_AUDIT_LIMIT")
	}
	state := c.Status
	decision := c.Decision
	assigned := c.assignedOperatorID
	appeals := c.AppealCount
	switch action {
	case "submit_info":
		if state != "submitted" && state != "accepted" && state != "information_requested" && state != "appealed" {
			return nil, familyConflict()
		}
		var submitted int
		if err := f.tx.QueryRow(f.ctx, `SELECT count(*) FROM family_case_events
			WHERE case_id=$1 AND actor_id=$2 AND action='submit_info'`, c.ID, f.actor).Scan(&submitted); err != nil {
			return nil, err
		}
		if submitted >= 20 {
			return nil, status.Error(codes.ResourceExhausted, "FAMILY_CASE_INFORMATION_LIMIT")
		}
		if state == "information_requested" {
			state = "accepted"
		}
	case "appeal":
		if state != "decided" || appeals >= 2 {
			return nil, familyConflict()
		}
		var prior bool
		if err := f.tx.QueryRow(f.ctx, `SELECT EXISTS(SELECT 1 FROM family_case_events
			WHERE case_id=$1 AND actor_id=$2 AND action='appeal')`, c.ID, f.actor).Scan(&prior); err != nil {
			return nil, err
		}
		if prior {
			return nil, familyConflict()
		}
		state, decision, assigned = "appealed", "", ""
		appeals++
	case "accept":
		if state != "submitted" && state != "appealed" {
			return nil, familyConflict()
		}
		state, assigned = "accepted", f.actor.String()
	case "request_info":
		if state != "accepted" || assigned != f.actor.String() {
			return nil, familyConflict()
		}
		state = "information_requested"
	case "decide":
		if state != "accepted" || assigned != f.actor.String() {
			return nil, familyConflict()
		}
		state, decision = "decided", p.Decision
	default:
		return nil, familyInvalid("FAMILY_UNKNOWN_OPERATION")
	}
	tag, err := f.tx.Exec(f.ctx, `UPDATE family_adjudication_cases SET
		status=$3,decision=$4,assigned_operator=NULLIF($5,'')::uuid,appeal_count=$6,
		revision=revision+1,updated_at=clock_timestamp()
		WHERE id=$1 AND tenant_id=$2 AND revision=$7`, c.ID, f.tenant, state, decision, assigned, appeals, p.ExpectedRevision)
	if err != nil {
		return nil, err
	}
	if tag.RowsAffected() != 1 {
		return nil, familyConflict()
	}
	c, err = f.caseByID(c.ID)
	if err != nil {
		return nil, err
	}
	if err := f.blockCaseSharing(c); err != nil {
		return nil, err
	}
	return f.appendCaseEvent(c, p, action, hash)
}

func (f *familySession) appendCaseEvent(c adjudicationCase, p caseMutation, action string, hash []byte) (any, error) {
	response, err := json.Marshal(c)
	if err != nil {
		return nil, err
	}
	_, err = f.tx.Exec(f.ctx, `INSERT INTO family_case_events
		(case_id,revision,request_id,actor_id,action,request_hash,reason,external_reference,decision,response)
		VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10::jsonb)`, c.ID, c.Revision, p.RequestID, f.actor,
		action, hash, p.Reason, p.ExternalReference, p.Decision, string(response))
	return c, err
}

func (f *familySession) blockCaseSharing(c adjudicationCase) error {
	if _, err := f.tx.Exec(f.ctx, `UPDATE family_disputes SET new_consent_allowed=$2 WHERE id=$1`,
		c.DisputeID, c.Status == "decided" && c.Decision == "close_no_finding"); err != nil {
		return err
	}
	if _, err := f.tx.Exec(f.ctx, `UPDATE family_relationships SET status='revoked',
		updated_at=CASE WHEN status='active' THEN clock_timestamp() ELSE updated_at END
		WHERE tenant_id=$1 AND parent_id=$2 AND child_id=$3`, f.tenant, c.ParentID, c.ChildID); err != nil {
		return err
	}
	if err := f.revokeHandoffs(c.ChildID); err != nil {
		return err
	}
	_, err := f.tx.Exec(f.ctx, `UPDATE family_invitations SET status='revoked'
		WHERE tenant_id=$1 AND parent_id=$2 AND status='pending'`, f.tenant, c.ParentID)
	return err
}
