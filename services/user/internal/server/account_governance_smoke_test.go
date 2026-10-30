package server_test

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/user/internal/server"
)

func TestSessionChecksDoNotQueueBehindAccountDeletionSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	owner, other := f.user(), f.user()
	ctx := context.Background()
	modelTx, err := f.pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer modelTx.Rollback(ctx)
	var modelPID int
	if err := modelTx.QueryRow(ctx, `SELECT pg_backend_pid() FROM users WHERE id=$1 FOR SHARE`, owner).Scan(&modelPID); err != nil {
		t.Fatal(err)
	}
	deleteCtx, cancel := context.WithTimeout(f.ctx(owner), 5*time.Second)
	defer cancel()
	deleted := make(chan error, 1)
	go func() {
		_, err := f.srv.DeleteAccount(deleteCtx, &userv1.DeleteAccountRequest{})
		deleted <- err
	}()
	defer func() {
		_ = modelTx.Rollback(ctx)
		if err := <-deleted; err != nil {
			t.Errorf("account deletion: %v", err)
		}
	}()

	waitCtx, stopWaiting := context.WithTimeout(ctx, 2*time.Second)
	defer stopWaiting()
	for {
		var blocked bool
		err := f.pool.QueryRow(waitCtx, `SELECT EXISTS(SELECT 1 FROM pg_locks
			WHERE locktype='advisory' AND objid=390039 AND granted
			AND $1=ANY(pg_blocking_pids(pid)))`, modelPID).Scan(&blocked)
		if err != nil {
			t.Fatal("deletion never reached the conflicting user lock", err)
		}
		if blocked {
			break
		}
		select {
		case <-waitCtx.Done():
			t.Fatal("deletion did not hold the family lock while waiting for the model")
		case <-time.After(10 * time.Millisecond):
		}
	}
	checkCtx, stopCheck := context.WithTimeout(f.ctx(other), time.Second)
	defer stopCheck()
	if _, err := f.srv.Family(checkCtx, &userv1.FamilyRequest{Operation: "session.check", Payload: []byte("{}")}); err != nil {
		t.Fatal("unrelated gateway session check blocked by deletion", err)
	}
	if _, err := f.srv.GetMe(checkCtx, &userv1.GetMeRequest{}); err != nil {
		t.Fatal("unrelated user service session check blocked by deletion", err)
	}
}

func tokenFamilyCall(f *familyFixture, login *userv1.LoginResponse, op string, payload any) (map[string]any, error) {
	claims, err := auth.NewManager("family-test", "family-test").ParseServer(login.AccessToken)
	if err != nil {
		return nil, err
	}
	ctx := auth.ContextWithClaims(context.Background(), claims)
	ctx = metadata.NewIncomingContext(ctx, metadata.Pairs("authorization", "Bearer "+login.AccessToken))
	raw, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	r, err := f.srv.Family(ctx, &userv1.FamilyRequest{Operation: op, Payload: raw})
	if err != nil {
		return nil, err
	}
	var result map[string]any
	err = json.Unmarshal(r.Payload, &result)
	return result, err
}

func recoveryLearner(t *testing.T, f *familyFixture) (string, map[string]any, *userv1.LoginResponse) {
	t.Helper()
	parent := f.user()
	f.enable(parent)
	child, _, handoff := f.managed(parent)
	p := learnerAcceptPayload(handoff)
	r, err := f.learner("handoff.accept", p)
	return child, p, learnerResponse(t, r, err)
}

func TestLearnerRecoveryRevokesOldAccessAndWholeBatchSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	child, original, oldLogin := recoveryLearner(t, f)
	generated, err := tokenFamilyCall(f, oldLogin, "recovery.generate", map[string]any{"current_password": original["password"]})
	if err != nil {
		t.Fatal(err)
	}
	secretCodes := generated["codes"].([]any)
	if len(secretCodes) != 8 {
		t.Fatal("batch not bounded")
	}
	for _, code := range secretCodes {
		var count int
		if err := f.pool.QueryRow(context.Background(), `SELECT count(*) FROM family_recovery_codes
			WHERE child_id=$1 AND encode(code_hash,'hex')=$2`, child, code).Scan(&count); err != nil || count != 0 {
			t.Fatal("plaintext code persisted", err)
		}
	}
	if _, err := tokenFamilyCall(f, oldLogin, "recovery.generate", map[string]any{"current_password": original["password"]}); status.Code(err) != codes.ResourceExhausted {
		t.Fatal("missing generation cooldown", err)
	}
	body := map[string]any{"username": strings.ToUpper(original["username"].(string)), "code": secretCodes[0],
		"new_password": "a replacement private password", "device_id": original["device_id"]}
	r, err := f.learner("recovery.recover", body)
	recovered := learnerResponse(t, r, err)
	if recovered.User.Id != child {
		t.Fatal("recovery moved learner identity")
	}
	if _, err := tokenFamilyCall(f, oldLogin, "session.check", map[string]any{}); status.Code(err) != codes.Unauthenticated {
		t.Fatal("old access JWT survived recovery", err)
	}
	oldClaims, err := auth.NewManager("family-test", "family-test").ParseServer(oldLogin.AccessToken)
	if err != nil {
		t.Fatal(err)
	}
	oldCtx := metadata.NewIncomingContext(auth.ContextWithClaims(context.Background(), oldClaims),
		metadata.Pairs("authorization", "Bearer "+oldLogin.AccessToken))
	if _, err := f.srv.GetMe(oldCtx, &userv1.GetMeRequest{}); status.Code(err) != codes.Unauthenticated {
		t.Fatal("direct user read bypassed recovery cutoff", err)
	}
	if _, err := tokenFamilyCall(f, recovered, "session.check", map[string]any{}); err != nil {
		t.Fatal("replacement session rejected", err)
	}
	if _, err := f.srv.RefreshToken(context.Background(), &userv1.RefreshTokenRequest{RefreshToken: oldLogin.RefreshToken}); status.Code(err) != codes.Unauthenticated {
		t.Fatal("old refresh survived", err)
	}
	f.learnerExpect("login", map[string]any{"username": original["username"], "password": original["password"], "device_id": original["device_id"]}, codes.Unauthenticated)
	newLogin := map[string]any{"username": original["username"], "password": body["new_password"], "device_id": original["device_id"]}
	r, err = f.learner("login", newLogin)
	latest := learnerResponse(t, r, err)
	if _, err := tokenFamilyCall(f, latest, "session.check", map[string]any{}); err != nil {
		t.Fatal("existing installation could not log in", err)
	}
	if _, err := tokenFamilyCall(f, oldLogin, "session.check", map[string]any{}); status.Code(err) != codes.Unauthenticated {
		t.Fatal("same-device login revived old access", err)
	}
	body["code"] = secretCodes[1]
	f.learnerExpect("recovery.recover", body, codes.Unauthenticated)
	remaining, err := tokenFamilyCall(f, latest, "recovery.status", map[string]any{})
	if err != nil || remaining["remaining"] != float64(0) || remaining["regenerate_required"] != true {
		t.Fatal("recovery did not invalidate whole batch", err)
	}
}

func TestLearnerRecoveryFailureCommitAndRevocationSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	child, original, login := recoveryLearner(t, f)
	for i := 0; i < 5; i++ {
		if _, err := tokenFamilyCall(f, login, "recovery.generate", map[string]any{"current_password": "wrong private password"}); status.Code(err) != codes.Unauthenticated {
			t.Fatal(err)
		}
	}
	var failures int
	var locked bool
	if err := f.pool.QueryRow(context.Background(), `SELECT recovery_failed_attempts,
		recovery_locked_until>clock_timestamp() FROM family_learner_credentials WHERE child_id=$1`, child).Scan(&failures, &locked); err != nil || failures != 5 || !locked {
		t.Fatal("failed owner proof rolled back counters", err)
	}
	if _, err := f.pool.Exec(context.Background(), `UPDATE family_learner_credentials SET recovery_locked_until=clock_timestamp()-interval '1 second' WHERE child_id=$1`, child); err != nil {
		t.Fatal(err)
	}
	generated, err := tokenFamilyCall(f, login, "recovery.generate", map[string]any{"current_password": original["password"]})
	if err != nil {
		t.Fatal(err)
	}
	oldCode := generated["codes"].([]any)[0]
	if _, err := tokenFamilyCall(f, login, "recovery.revoke", map[string]any{"current_password": original["password"]}); err != nil {
		t.Fatal(err)
	}
	body := map[string]any{"username": original["username"], "code": oldCode, "new_password": "new private password", "device_id": uuid.NewString()}
	f.learnerExpect("recovery.recover", body, codes.Unauthenticated)
	if err := f.pool.QueryRow(context.Background(), `SELECT recovery_failed_attempts FROM family_learner_credentials WHERE child_id=$1`, child).Scan(&failures); err != nil || failures != 1 {
		t.Fatal("public denial counter rolled back", err)
	}
	var previous any
	for i := 0; i < 2; i++ {
		if _, err := f.pool.Exec(context.Background(), `UPDATE family_learner_credentials
			SET recovery_generated_at=clock_timestamp()-interval '61 seconds' WHERE child_id=$1`, child); err != nil {
			t.Fatal(err)
		}
		batch, err := tokenFamilyCall(f, login, "recovery.generate", map[string]any{"current_password": original["password"]})
		if err != nil {
			t.Fatal(err)
		}
		if i == 0 {
			previous = batch["codes"].([]any)[0]
		}
	}
	body["code"] = previous
	f.learnerExpect("recovery.recover", body, codes.Unauthenticated)
	var count int
	if err := f.pool.QueryRow(context.Background(), `SELECT count(*) FROM family_recovery_codes WHERE child_id=$1`, child).Scan(&count); err != nil || count != 8 {
		t.Fatal("regeneration retained previous codes", err)
	}
	// Legacy phone/anonymous-device users are not subject to a global cutoff.
	other := f.user()
	f.call(other, "session.check", map[string]any{})
	f.expect(other, "recovery.generate", map[string]any{"current_password": original["password"]}, codes.Unauthenticated)
}

func TestLearnerRecoveryConcurrentConsumeSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	_, original, login := recoveryLearner(t, f)
	generated, err := tokenFamilyCall(f, login, "recovery.generate", map[string]any{"current_password": original["password"]})
	if err != nil {
		t.Fatal(err)
	}
	body := map[string]any{"username": original["username"], "code": generated["codes"].([]any)[0],
		"new_password": "another private password", "device_id": uuid.NewString()}
	results := make(chan error, 2)
	var wg sync.WaitGroup
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := f.learner("recovery.recover", body)
			results <- err
		}()
	}
	wg.Wait()
	close(results)
	success, denied := 0, 0
	for err := range results {
		if err == nil {
			success++
		} else if status.Code(err) == codes.Unauthenticated {
			denied++
		} else {
			t.Fatal(err)
		}
	}
	if success != 1 || denied != 1 {
		t.Fatal("recovery code consumed twice")
	}
}

func operatorCaseCall(f *familyFixture, operator, op string, payload any) (map[string]any, error) {
	ctx := auth.ContextWithClaims(context.Background(), &auth.Claims{
		UserID: uuid.MustParse(operator), DeviceID: uuid.New(), Type: auth.TokenAccess, TenantID: f.tenant,
	})
	raw, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	r, err := f.srv.Family(ctx, &userv1.FamilyRequest{Operation: op, Payload: raw})
	if err != nil {
		return nil, err
	}
	var result map[string]any
	err = json.Unmarshal(r.Payload, &result)
	return result, err
}

func TestFamilyAdjudicationAppealAndStableRequestsSmoke(t *testing.T) {
	t.Setenv("FAMILY_CASE_OPERATOR_IDS", "")
	f := newFamilyFixture(t)
	parent, child, operator, outsider := f.user(), f.user(), f.user(), f.user()
	f.enable(parent)
	relation := f.accept(child, f.invite(parent), "read_summary")
	dispute := f.call(child, "dispute.create", map[string]any{"id": uuid.NewString(), "relationship_id": relation["id"], "reason": "Sharing is disputed"})
	capabilities := f.call(child, "case.capabilities", map[string]any{})
	if capabilities["human_review_ready"] != false || capabilities["blocked_message"] == "" {
		t.Fatal("fabricated staff readiness")
	}
	create := map[string]any{"id": uuid.NewString(), "request_id": uuid.NewString(), "dispute_id": dispute["id"],
		"reason": "Please review the restriction", "external_reference": "helpdesk:123"}
	first := f.call(child, "case.create", create)
	id := first["id"]
	if _, err := operatorCaseCall(f, operator, "case.operator.accept", map[string]any{"id": id, "request_id": uuid.NewString(), "expected_revision": 1}); status.Code(err) != codes.FailedPrecondition {
		t.Fatal("unconfigured staff accepted case", err)
	}
	f.expect(outsider, "case.get", map[string]any{"id": id}, codes.PermissionDenied)
	f.expect(child, "case.submit_info", map[string]any{"id": id, "request_id": uuid.NewString(), "expected_revision": 1, "reason": "More context", "operator_id": operator}, codes.InvalidArgument)
	f.call(child, "case.submit_info", map[string]any{"id": id, "request_id": uuid.NewString(), "expected_revision": 1, "reason": "More context"})
	replay := f.call(child, "case.create", create)
	if replay["revision"] != first["revision"] {
		t.Fatal("retry changed original response")
	}
	t.Setenv("FAMILY_CASE_OPERATOR_IDS", operator+","+parent)
	f.srv = server.NewUserServer(f.pool, auth.NewManager("family-test", "family-test"), nil)
	if _, err := operatorCaseCall(f, parent, "case.operator.accept", map[string]any{"id": id, "request_id": uuid.NewString(), "expected_revision": 2}); status.Code(err) != codes.PermissionDenied {
		t.Fatal("participant adjudicated their own case", err)
	}
	listed, err := operatorCaseCall(f, operator, "case.operator.list", map[string]any{"limit": 1})
	if err != nil || len(familyItems(t, listed)) != 1 {
		t.Fatal("operator cannot list actionable cases", err)
	}
	accept := map[string]any{"id": id, "request_id": uuid.NewString(), "expected_revision": 2}
	accepted, err := operatorCaseCall(f, operator, "case.operator.accept", accept)
	if err != nil || accepted["revision"] != float64(3) {
		t.Fatal("accept", err)
	}
	if _, err := operatorCaseCall(f, operator, "case.operator.request_info", map[string]any{"id": id, "request_id": uuid.NewString(), "expected_revision": 2, "reason": "Need context"}); status.Code(err) != codes.Aborted {
		t.Fatal("stale revision accepted", err)
	}
	if _, err := operatorCaseCall(f, operator, "case.operator.request_info", map[string]any{"id": id, "request_id": uuid.NewString(), "expected_revision": 3, "reason": "Need context"}); err != nil {
		t.Fatal(err)
	}
	f.call(parent, "case.submit_info", map[string]any{"id": id, "request_id": uuid.NewString(), "expected_revision": 4, "reason": "A minimal response"})
	if _, err := operatorCaseCall(f, operator, "case.operator.decide", map[string]any{"id": id, "request_id": uuid.NewString(), "expected_revision": 5,
		"reason": "No finding; any new sharing requires fresh consent", "decision": "close_no_finding", "external_reference": "review:456"}); err != nil {
		t.Fatal(err)
	}
	var state string
	if err := f.pool.QueryRow(context.Background(), `SELECT status FROM family_relationships WHERE id=$1`, relation["id"]).Scan(&state); err != nil || state != "revoked" {
		t.Fatal("decision silently restored sharing", err)
	}
	// A new invitation needs the learner's explicit consent; a decision is not a grant.
	f.accept(child, f.invite(parent), "read_summary")
	f.call(child, "case.appeal", map[string]any{"id": id, "request_id": uuid.NewString(), "expected_revision": 6, "reason": "I appeal the finding"})
	if err := f.pool.QueryRow(context.Background(), `SELECT status FROM family_relationships WHERE id=$1`, relation["id"]).Scan(&state); err != nil || state != "revoked" {
		t.Fatal("appeal left sharing active", err)
	}
	detail := f.call(child, "case.get", map[string]any{"id": id})
	if detail["legal_identity_verified"] != false || detail["shared_access_restored"] != false || len(detail["audit"].([]any)) != 7 {
		t.Fatal("missing immutable/minimal audit or dishonest verification")
	}
	if _, err := operatorCaseCall(f, operator, "case.operator.accept", accept); err != nil {
		t.Fatal("original operator request not retryable", err)
	}
	for i := 0; i < 19; i++ {
		f.call(child, "case.submit_info", map[string]any{"id": id, "request_id": uuid.NewString(),
			"expected_revision": 7 + i, "reason": "Additional participant context"})
	}
	f.expect(child, "case.submit_info", map[string]any{"id": id, "request_id": uuid.NewString(),
		"expected_revision": 26, "reason": "Beyond the participant limit"}, codes.ResourceExhausted)
	if _, err := operatorCaseCall(f, operator, "case.operator.accept", map[string]any{"id": id,
		"request_id": uuid.NewString(), "expected_revision": 26}); err != nil {
		t.Fatal("participant information exhausted operator capacity", err)
	}
	if _, err := operatorCaseCall(f, operator, "case.operator.decide", map[string]any{"id": id,
		"request_id": uuid.NewString(), "expected_revision": 27, "reason": "Restriction retained on appeal",
		"decision": "uphold_restriction"}); err != nil {
		t.Fatal(err)
	}
	f.expect(child, "case.appeal", map[string]any{"id": id, "request_id": uuid.NewString(),
		"expected_revision": 28, "reason": "A second appeal by the same participant"}, codes.Aborted)
	if _, err := f.pool.Exec(context.Background(), `UPDATE family_adjudication_cases SET revision=100 WHERE id=$1`, id); err != nil {
		t.Fatal(err)
	}
	f.expect(child, "case.submit_info", map[string]any{"id": id, "request_id": uuid.NewString(),
		"expected_revision": 100, "reason": "At the audit limit"}, codes.ResourceExhausted)
	if _, err := f.pool.Exec(context.Background(), `UPDATE family_adjudication_cases SET expires_at=clock_timestamp()-interval '1 second' WHERE id=$1`, id); err != nil {
		t.Fatal(err)
	}
	f.expect(child, "case.get", map[string]any{"id": id}, codes.PermissionDenied)
	if _, err := f.pool.Exec(context.Background(), `UPDATE family_disputes SET created_at=clock_timestamp()-interval '366 days' WHERE id=$1`, dispute["id"]); err != nil {
		t.Fatal(err)
	}
	if err := f.srv.PruneAccountGovernance(context.Background()); err != nil {
		t.Fatal(err)
	}
	var events int
	var redacted, consentAllowed bool
	if err := f.pool.QueryRow(context.Background(), `SELECT
		(SELECT count(*) FROM family_case_events WHERE case_id=$1),
		details_removed_at IS NOT NULL,new_consent_allowed FROM family_disputes WHERE id=$2`,
		id, dispute["id"]).Scan(&events, &redacted, &consentAllowed); err != nil || events != 0 || !redacted || consentAllowed {
		t.Fatal("retention lost restriction tombstone or retained details", err)
	}
}
