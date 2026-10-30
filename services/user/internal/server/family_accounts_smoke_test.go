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
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/encoding/protojson"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
)

func (f *familyFixture) learner(op string, payload any) (*userv1.FamilyResponse, error) {
	data, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	return f.srv.LearnerAuth(context.Background(), &userv1.FamilyRequest{Operation: op, Payload: data})
}

func (f *familyFixture) learnerExpect(op string, payload any, code codes.Code) {
	f.t.Helper()
	if _, err := f.learner(op, payload); status.Code(err) != code {
		f.t.Fatalf("LearnerAuth %s want %s: %v", op, code, err)
	}
}

func (f *familyFixture) managed(parent string) (string, map[string]any, map[string]any) {
	f.t.Helper()
	child := uuid.NewString()
	f.users = append(f.users, child)
	r := f.call(parent, "child.create", map[string]any{"id": child, "nickname": "Phone-free learner", "grade": 6, "guardian_declaration": true})
	h := f.call(parent, "handoff.create", map[string]any{"child_id": child, "confirmed": true})
	return child, r, h
}

func learnerAcceptPayload(h map[string]any) map[string]any {
	return map[string]any{"code": h["code"], "username": "student_" + strings.ReplaceAll(uuid.NewString(), "-", ""),
		"password": "a private password", "device_id": uuid.NewString(),
		"granted_scopes": []string{"read_progress", "read_feedback"}, "confirmed": true}
}

func learnerResponse(t *testing.T, r *userv1.FamilyResponse, err error) *userv1.LoginResponse {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
	var result userv1.LoginResponse
	if err := protojson.Unmarshal(r.Payload, &result); err != nil {
		t.Fatalf("not standard LoginResponse JSON: %s: %v", r.Payload, err)
	}
	if result.AccessToken == "" || result.RefreshToken == "" || result.User == nil {
		t.Fatal("incomplete login")
	}
	return &result
}

func TestLearnerHandoffClaimLoginSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent := f.user()
	f.enable(parent)
	child, relation, handoff := f.managed(parent)
	notebook := uuid.NewString()
	if _, err := f.pool.Exec(context.Background(), `INSERT INTO notebooks(id,user_id,name,kind) VALUES($1,$2,'Unmoved learning data','manual')`, notebook, child); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := f.pool.Exec(context.Background(), `DELETE FROM notebooks WHERE id=$1`, notebook); err != nil {
			t.Error(err)
		}
	})
	preview, err := f.learner("handoff.preview", map[string]any{"code": handoff["code"]})
	if err != nil || !strings.Contains(string(preview.Payload), child) || strings.Contains(string(preview.Payload), handoff["code"].(string)) {
		t.Fatal("preview", preview, err)
	}
	var storedCode string
	if err := f.pool.QueryRow(context.Background(), `SELECT code_hash FROM family_handoffs WHERE id=$1`, handoff["id"]).Scan(&storedCode); err != nil || storedCode == handoff["code"] || len(storedCode) != 64 {
		t.Fatal("plaintext code stored", err)
	}
	payload := learnerAcceptPayload(handoff)
	type result struct {
		r   *userv1.FamilyResponse
		err error
	}
	results := make(chan result, 2)
	var wg sync.WaitGroup
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			r, e := f.learner("handoff.accept", payload)
			results <- result{r, e}
		}()
	}
	wg.Wait()
	close(results)
	var login *userv1.LoginResponse
	rejected := 0
	for result := range results {
		if result.err == nil {
			if login != nil {
				t.Fatal("handoff accepted twice")
			}
			login = learnerResponse(t, result.r, nil)
		} else if status.Code(result.err) == codes.Unauthenticated {
			rejected++
		} else {
			t.Fatal(result.err)
		}
	}
	if login == nil || rejected != 1 || login.User.Id != child || login.User.Nickname != "Phone-free learner" || login.User.Grade != 6 || login.User.Phone != "" {
		t.Fatal("claim changed identity", login, rejected)
	}
	var owner, creator, tenant string
	var claimed, hasPhone bool
	if err := f.pool.QueryRow(context.Background(), `SELECT n.user_id::text,m.creator_id::text,m.tenant_id,m.claimed_at IS NOT NULL,u.phone IS NOT NULL
		FROM notebooks n JOIN family_managed_children m ON m.child_id=n.user_id JOIN users u ON u.id=m.child_id WHERE n.id=$1`, notebook).
		Scan(&owner, &creator, &tenant, &claimed, &hasPhone); err != nil || owner != child || creator != parent || tenant != f.tenant || !claimed || hasPhone {
		t.Fatal("identity, tenant, creator or learning data changed", err)
	}
	r := f.call(child, "relationship.list", map[string]any{})
	item := familyItems(t, r)[0].(map[string]any)
	if item["managed_child"] != false || item["verification"] != "mutual_confirmation" || len(item["granted_scopes"].([]any)) != 2 {
		t.Fatal(item)
	}
	f.learnerExpect("handoff.accept", payload, codes.Unauthenticated)
	payload["username"] = "changed_username"
	f.learnerExpect("handoff.accept", payload, codes.Unauthenticated)
	f.learnerExpect("handoff.preview", map[string]any{"code": handoff["code"]}, codes.Unauthenticated)
	f.expect(parent, "handoff.create", map[string]any{"child_id": child, "confirmed": true}, codes.PermissionDenied)
	f.expect(parent, "handoff.revoke", map[string]any{"id": handoff["id"]}, codes.Aborted)
	f.expect(parent, "child.create", map[string]any{"id": child, "nickname": "Phone-free learner", "grade": 6, "guardian_declaration": true}, codes.Aborted)
	f.expect(parent, "relationship.update", map[string]any{"id": relation["id"], "granted_scopes": []string{"manage_plans"}, "base_updated_at": item["updated_at"]}, codes.PermissionDenied)
	f.expect(parent, "credential.change", map[string]any{"current_password": "a private password", "new_password": "parent takeover"}, codes.Unauthenticated)
	f.expect(child, "credential.recover", map[string]any{}, codes.Unimplemented)

	if _, exists := item["username"]; exists {
		t.Fatal("username leaked")
	}
	var normalized string
	if err := f.pool.QueryRow(context.Background(), `SELECT username FROM family_learner_credentials WHERE child_id=$1`, child).Scan(&normalized); err != nil {
		t.Fatal(err)
	}
	loginPayload := map[string]any{"username": strings.ToUpper(normalized), "password": "a private password", "device_id": uuid.NewString()}
	resp, err := f.learner("login", loginPayload)
	loggedIn := learnerResponse(t, resp, err)
	if loggedIn.User.Id != child {
		t.Fatal(loggedIn)
	}
	rotated, err := f.srv.RefreshToken(context.Background(), &userv1.RefreshTokenRequest{RefreshToken: loggedIn.RefreshToken})
	if err != nil || rotated.User.Id != child {
		t.Fatal("refresh failed", err)
	}
	// Real issued claims have no tenant; Family resolves the immutable tenant.
	claims, err := auth.NewManager("family-test", "family-test").Parse(loggedIn.AccessToken, auth.TokenAccess)
	if err != nil {
		t.Fatal(err)
	}
	actorCtx := auth.ContextWithClaims(context.Background(), claims)
	change, _ := json.Marshal(map[string]any{"current_password": "a private password", "new_password": "a changed private password"})
	if _, err := f.srv.Family(actorCtx, &userv1.FamilyRequest{Operation: "credential.change", Payload: change}); err != nil {
		t.Fatal("password change through actual claims", err)
	}
	if _, err := f.srv.RefreshToken(context.Background(), &userv1.RefreshTokenRequest{RefreshToken: rotated.RefreshToken}); status.Code(err) != codes.Unauthenticated {
		t.Fatal("password change did not revoke sessions", err)
	}
	f.learnerExpect("login", loginPayload, codes.Unauthenticated)
	loginPayload["password"] = "a changed private password"
	resp, err = f.learner("login", loginPayload)
	learnerResponse(t, resp, err)
	f.call(child, "relationship.revoke", map[string]any{"id": relation["id"]})
	if _, err := f.pool.Exec(context.Background(), `DELETE FROM refresh_tokens WHERE user_id=$1`, child); err != nil {
		t.Fatal(err)
	}
	f.expect(parent, "child.create", map[string]any{"id": child, "nickname": "Phone-free learner", "grade": 6, "guardian_declaration": true}, codes.Aborted)
}

func TestLearnerFailedLoginCooldownSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent := f.user()
	f.enable(parent)
	child, _, h := f.managed(parent)
	p := learnerAcceptPayload(h)
	response, err := f.learner("handoff.accept", p)
	learnerResponse(t, response, err)
	login := map[string]any{"username": p["username"], "password": "wrong private password", "device_id": uuid.NewString()}
	for i := 0; i < 5; i++ {
		f.learnerExpect("login", login, codes.Unauthenticated)
	}
	login["password"] = p["password"]
	f.learnerExpect("login", login, codes.Unauthenticated)
	var failures int
	var locked bool
	if err := f.pool.QueryRow(context.Background(), `SELECT failed_attempts,locked_until>clock_timestamp() FROM family_learner_credentials WHERE child_id=$1`, child).Scan(&failures, &locked); err != nil || failures != 5 || !locked {
		t.Fatal("failed attempts did not persist", failures, locked, err)
	}
	if _, err := f.pool.Exec(context.Background(), `UPDATE family_learner_credentials SET locked_until=clock_timestamp()-interval '1 second' WHERE child_id=$1`, child); err != nil {
		t.Fatal(err)
	}
	response, err = f.learner("login", login)
	learnerResponse(t, response, err)
	login["device_id"] = ""
	f.learnerExpect("login", login, codes.InvalidArgument)
	f.learnerExpect("login", map[string]any{"username": "nonexistent_user", "password": p["password"], "device_id": uuid.NewString()}, codes.Unauthenticated)
}

func TestLearnerHandoffDenialsSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent, other := f.user(), f.user()
	f.enable(parent)
	f.enable(other)
	child, r, h := f.managed(parent)
	f.expect(other, "handoff.create", map[string]any{"child_id": child, "confirmed": true}, codes.PermissionDenied)
	f.expect(other, "handoff.revoke", map[string]any{"id": h["id"]}, codes.PermissionDenied)
	ctx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uuid.MustParse(parent), Type: auth.TokenAccess, TenantID: "different"})
	payload, _ := json.Marshal(map[string]any{"child_id": child, "confirmed": true})
	if _, err := f.srv.Family(ctx, &userv1.FamilyRequest{Operation: "handoff.create", Payload: payload}); status.Code(err) != codes.PermissionDenied {
		t.Fatal("cross tenant handoff", err)
	}
	f.call(parent, "handoff.revoke", map[string]any{"id": h["id"]})
	f.call(parent, "handoff.revoke", map[string]any{"id": h["id"]})
	f.learnerExpect("handoff.accept", learnerAcceptPayload(h), codes.Unauthenticated)
	h = f.call(parent, "handoff.create", map[string]any{"child_id": child, "confirmed": true})
	if _, err := f.pool.Exec(context.Background(), `UPDATE family_handoffs SET expires_at=$2 WHERE id=$1`, h["id"], time.Now().Add(-time.Minute)); err != nil {
		t.Fatal(err)
	}
	f.learnerExpect("handoff.preview", map[string]any{"code": h["code"]}, codes.Unauthenticated)
	h = f.call(parent, "handoff.create", map[string]any{"child_id": child, "confirmed": true})
	// A code cannot grant more than the current managed relationship allows.
	reduced := f.call(parent, "relationship.update", map[string]any{"id": r["id"], "granted_scopes": []string{"read_summary"}, "base_updated_at": r["updated_at"]})
	f.learnerExpect("handoff.accept", learnerAcceptPayload(h), codes.Unauthenticated)
	f.call(parent, "relationship.update", map[string]any{"id": r["id"],
		"granted_scopes": []string{"read_summary", "read_progress", "read_feedback"}, "base_updated_at": reduced["updated_at"]})
	bad := learnerAcceptPayload(h)
	bad["granted_scopes"] = []string{"not_a_scope"}
	f.learnerExpect("handoff.accept", bad, codes.InvalidArgument)
	f.call(parent, "relationship.revoke", map[string]any{"id": r["id"]})
	f.learnerExpect("handoff.accept", learnerAcceptPayload(h), codes.Unauthenticated)
	// Re-creation is permitted only while unclaimed and without a dispute.
	f.call(parent, "child.create", map[string]any{"id": child, "nickname": "Phone-free learner", "grade": 6, "guardian_declaration": true})
	h = f.call(parent, "handoff.create", map[string]any{"child_id": child, "confirmed": true})
	if _, err := f.srv.DeleteAccount(f.ctx(parent), &userv1.DeleteAccountRequest{}); err != nil {
		t.Fatal(err)
	}
	f.learnerExpect("handoff.accept", learnerAcceptPayload(h), codes.Unauthenticated)
	var state string
	if err := f.pool.QueryRow(context.Background(), `SELECT status FROM family_handoffs WHERE id=$1`, h["id"]).Scan(&state); err != nil || state != "revoked" {
		t.Fatal(state, err)
	}
}

func TestLearnerUsernameCollisionDeletedAndCycleSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent := f.user()
	f.enable(parent)
	child, _, h := f.managed(parent)
	p := learnerAcceptPayload(h)
	res, err := f.learner("handoff.accept", p)
	learnerResponse(t, res, err)
	second, _, h2 := f.managed(parent)
	p2 := learnerAcceptPayload(h2)
	p2["username"] = strings.ToUpper(p["username"].(string))
	f.learnerExpect("handoff.accept", p2, codes.Aborted)
	// A username collision must leave the handoff claimable with another name.
	p2["username"] = "another_" + strings.ReplaceAll(uuid.NewString(), "-", "")
	res, err = f.learner("handoff.accept", p2)
	if got := learnerResponse(t, res, err); got.User.Id != second {
		t.Fatal(got)
	}
	if _, err := f.srv.DeleteAccount(f.ctx(child), &userv1.DeleteAccountRequest{}); err != nil {
		t.Fatal(err)
	}
	f.learnerExpect("login", map[string]any{"username": p["username"], "password": p["password"], "device_id": uuid.NewString()}, codes.Unauthenticated)
	third, _, h3 := f.managed(parent)
	if _, err := f.pool.Exec(context.Background(), `UPDATE users SET deleted_at=clock_timestamp() WHERE id=$1`, third); err != nil {
		t.Fatal(err)
	}
	f.learnerExpect("handoff.accept", learnerAcceptPayload(h3), codes.Unauthenticated)
	cyclic, _, h4 := f.managed(parent)
	f.enable(cyclic)
	if _, err := f.pool.Exec(context.Background(), `INSERT INTO family_relationships(tenant_id,parent_id,child_id,relationship,managed_child,verification,granted_scopes)
		VALUES($1,$2,$3,'parent',false,'mutual_confirmation','{}')`, f.tenant, cyclic, parent); err != nil {
		t.Fatal(err)
	}
	f.learnerExpect("handoff.accept", learnerAcceptPayload(h4), codes.Unauthenticated)
}

func TestIndependentLearnerDisputeAndParentPurgeSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent := f.user()
	f.enable(parent)
	child, relation, h := f.managed(parent)
	payload := learnerAcceptPayload(h)
	response, err := f.learner("handoff.accept", payload)
	login := learnerResponse(t, response, err)
	claims, err := auth.NewManager("family-test", "family-test").Parse(login.AccessToken, auth.TokenAccess)
	if err != nil {
		t.Fatal(err)
	}
	claims.TenantID = "cross-tenant"
	ctx := auth.ContextWithClaims(context.Background(), claims)
	if _, err := f.srv.Family(ctx, &userv1.FamilyRequest{Operation: "profile.enable", Payload: []byte(`{"display_name":"wrong tenant","guardian_declaration":true}`)}); status.Code(err) != codes.PermissionDenied {
		t.Fatal("independent learner activated in another tenant", err)
	}
	claims.TenantID = ""
	ctx = auth.ContextWithClaims(context.Background(), claims)
	d, _ := json.Marshal(map[string]any{"id": uuid.NewString(), "relationship_id": relation["id"], "reason": "Learner withdraws consent"})
	if _, err := f.srv.Family(ctx, &userv1.FamilyRequest{Operation: "dispute.create", Payload: d}); err != nil {
		t.Fatal(err)
	}
	f.expect(parent, "relationship.update", map[string]any{"id": relation["id"], "granted_scopes": []string{"manage_plans"}, "base_updated_at": relation["updated_at"]}, codes.PermissionDenied)
	nextInvite := f.invite(parent)
	f.expect(child, "invitation.accept", map[string]any{"code": nextInvite["code"], "granted_scopes": []string{"read_summary"}, "confirmed": true}, codes.PermissionDenied)
	if _, err := f.pool.Exec(context.Background(), `DELETE FROM users WHERE id=$1`, parent); err != nil {
		t.Fatal("parent purge blocked by learner credentials", err)
	}
	if got := familyItems(t, f.call(child, "dispute.list", map[string]any{})); len(got) != 1 {
		t.Fatal("parent purge erased the learner's dispute audit", got)
	}
	// Purging the former parent must not delete an independent learner's login.
	loginPayload := map[string]any{"username": payload["username"], "password": payload["password"], "device_id": uuid.NewString()}
	response, err = f.learner("login", loginPayload)
	if got := learnerResponse(t, response, err); got.User.Id != child {
		t.Fatal(got)
	}
	if _, err := f.pool.Exec(context.Background(), `DELETE FROM refresh_tokens WHERE user_id=$1`, child); err != nil {
		t.Fatal(err)
	}
	if _, err := f.pool.Exec(context.Background(), `DELETE FROM users WHERE id=$1`, child); err != nil {
		t.Fatal("learner purge blocked by account tables", err)
	}
	var remaining int
	if err := f.pool.QueryRow(context.Background(), `SELECT (SELECT count(*) FROM family_learner_credentials WHERE child_id=$1)
		+(SELECT count(*) FROM family_handoffs WHERE child_id=$1)+(SELECT count(*) FROM family_disputes WHERE child_id=$1)`, child).Scan(&remaining); err != nil || remaining != 0 {
		t.Fatal("purged account retained authentication data", remaining, err)
	}
}

func TestFamilyDisputeSuspendsAndAuditsSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent, outsider := f.user(), f.user()
	f.enable(parent)
	child, r, h := f.managed(parent)
	i := f.invite(parent)
	dispute := map[string]any{"id": uuid.NewString(), "relationship_id": r["id"], "reason": "I do not consent to this relationship"}
	f.expect(parent, "dispute.create", map[string]any{"id": uuid.NewString(), "relationship_id": r["id"], "reason": strings.Repeat("x", 2001)}, codes.InvalidArgument)
	f.expect(outsider, "dispute.create", dispute, codes.PermissionDenied)
	f.call(parent, "dispute.create", dispute)
	f.call(parent, "dispute.create", dispute)
	dispute["reason"] = "changed retry"
	f.expect(parent, "dispute.create", dispute, codes.Aborted)
	f.learnerExpect("handoff.accept", learnerAcceptPayload(h), codes.Unauthenticated)
	f.expect(parent, "invitation.preview", map[string]any{"code": i["code"]}, codes.PermissionDenied)
	f.expect(parent, "child.create", map[string]any{"id": child, "nickname": "Phone-free learner", "grade": 6, "guardian_declaration": true}, codes.PermissionDenied)
	f.expect(parent, "handoff.create", map[string]any{"child_id": child, "confirmed": true}, codes.PermissionDenied)
	f.expect(parent, "action.begin", map[string]any{"id": uuid.NewString(), "child_id": child, "action": "read_summary", "payload_hash": strings.Repeat("a", 64)}, codes.PermissionDenied)
	for _, party := range []string{parent, child} {
		if got := familyItems(t, f.call(party, "dispute.list", map[string]any{})); len(got) != 1 {
			t.Fatal(got)
		}
	}
	if got := familyItems(t, f.call(outsider, "dispute.list", map[string]any{})); len(got) != 0 {
		t.Fatal("dispute leaked", got)
	}
	// Re-enabling a profile never restores the disputed relationship.
	f.enable(parent)
	f.expect(parent, "handoff.create", map[string]any{"child_id": child, "confirmed": true}, codes.PermissionDenied)
}
