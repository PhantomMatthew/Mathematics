package server_test

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/user/internal/server"
)

type familyFixture struct {
	t      *testing.T
	pool   *pgxpool.Pool
	srv    *server.UserServer
	tenant string
	users  []string
}

func newFamilyFixture(t *testing.T) *familyFixture {
	t.Helper()
	pool, err := pgxpool.New(context.Background(), smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	f := &familyFixture{t: t, pool: pool, tenant: "family-test-" + uuid.NewString()}
	f.srv = server.NewUserServer(pool, auth.NewManager("family-test", "family-test"), nil)
	t.Cleanup(func() {
		ctx := context.Background()
		for _, q := range []string{
			`DELETE FROM family_action_attempts WHERE action_id IN (SELECT id FROM family_actions WHERE tenant_id=$1)`,
			`DELETE FROM family_actions WHERE tenant_id=$1`,
			`DELETE FROM family_invitations WHERE tenant_id=$1`,
			`DELETE FROM family_relationships WHERE tenant_id=$1`,
			`DELETE FROM family_managed_children WHERE tenant_id=$1`,
			`DELETE FROM family_profiles WHERE tenant_id=$1`,
		} {
			if _, err := pool.Exec(ctx, q, f.tenant); err != nil {
				t.Errorf("cleanup: %v", err)
			}
		}
		for _, id := range f.users {
			// Only this fixture's lifecycle outbox events and users are removed.
			if _, err := pool.Exec(ctx, `DELETE FROM outbox_events WHERE payload->'payload'->>'user_id'=$1 OR payload->>'user_id'=$1`, id); err != nil {
				t.Error(err)
			}
			if _, err := pool.Exec(ctx, `DELETE FROM refresh_tokens WHERE user_id=$1`, id); err != nil {
				t.Error(err)
			}
			if _, err := pool.Exec(ctx, `DELETE FROM users WHERE id=$1`, id); err != nil {
				t.Error(err)
			}
		}
		pool.Close()
	})
	return f
}

func (f *familyFixture) user() string {
	f.t.Helper()
	id := uuid.NewString()
	phone := fmt.Sprintf("136%08d", uuid.New().ID()%100000000)
	if _, err := f.pool.Exec(context.Background(), `INSERT INTO users(id,phone,nickname,grade) VALUES($1,$2,'Learner',6)`, id, phone); err != nil {
		f.t.Fatal(err)
	}
	f.users = append(f.users, id)
	return id
}

func (f *familyFixture) ctx(id string) context.Context {
	return auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uuid.MustParse(id), Type: auth.TokenAccess, TenantID: f.tenant})
}

func (f *familyFixture) invoke(id, op string, payload any) (map[string]any, error) {
	raw, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	r, err := f.srv.Family(f.ctx(id), &userv1.FamilyRequest{Operation: op, Payload: raw})
	if err != nil {
		return nil, err
	}
	var out map[string]any
	err = json.Unmarshal(r.Payload, &out)
	return out, err
}

func (f *familyFixture) call(id, op string, payload any) map[string]any {
	f.t.Helper()
	result, err := f.invoke(id, op, payload)
	if err != nil {
		f.t.Fatalf("%s: %v", op, err)
	}
	return result
}

func (f *familyFixture) expect(id, op string, payload any, code codes.Code) {
	f.t.Helper()
	if _, err := f.invoke(id, op, payload); status.Code(err) != code {
		f.t.Fatalf("%s: want %s, got %v", op, code, err)
	}
}

func (f *familyFixture) enable(id string) {
	f.t.Helper()
	r := f.call(id, "profile.enable", map[string]any{"display_name": "Declared parent", "guardian_declaration": true})
	if r["enabled"] != true || r["verification"] != "self_declared" {
		f.t.Fatalf("dishonest profile: %v", r)
	}
}

func (f *familyFixture) invite(parent string) map[string]any {
	f.t.Helper()
	return f.call(parent, "invitation.create", map[string]any{"requested_scopes": []string{"read_summary", "assist_capture", "manage_plans"}, "relationship": "guardian"})
}

func (f *familyFixture) accept(child string, i map[string]any, scopes ...string) map[string]any {
	f.t.Helper()
	return f.call(child, "invitation.accept", map[string]any{"code": i["code"], "granted_scopes": scopes, "confirmed": true})
}

func familyItems(t *testing.T, result map[string]any) []any {
	t.Helper()
	items, ok := result["items"].([]any)
	if !ok {
		t.Fatalf("list shape: %v", result)
	}
	return items
}

func TestFamilyManagedProfilesSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent, other, existing := f.user(), f.user(), f.user()
	if r := f.call(parent, "profile.get", map[string]any{}); r["enabled"] != false || r["verification"] != "none" {
		t.Fatal(r)
	}
	f.expect(parent, "profile.enable", map[string]any{"display_name": "P", "guardian_declaration": false}, codes.InvalidArgument)
	f.enable(parent)
	f.enable(other)
	child := uuid.NewString()
	f.users = append(f.users, child)
	p := map[string]any{"id": child, "nickname": "Managed learner", "grade": 3, "guardian_declaration": true}
	r := f.call(parent, "child.create", p)
	if r["child_id"] != child || r["managed_child"] != true || r["verification"] != "self_declared" || r["parent_id"] != parent {
		t.Fatal(r)
	}
	if retry := f.call(parent, "child.create", p); retry["id"] != r["id"] {
		t.Fatal("retry changed relationship")
	}
	var phoneMissing bool
	if err := f.pool.QueryRow(context.Background(), `SELECT phone IS NULL FROM users WHERE id=$1`, child).Scan(&phoneMissing); err != nil || !phoneMissing {
		t.Fatalf("managed child phone: %v", err)
	}
	f.expect(other, "child.create", p, codes.Aborted)
	conflict := map[string]any{"id": existing, "nickname": "Adopt", "grade": 3, "guardian_declaration": true}
	f.expect(parent, "child.create", conflict, codes.Aborted)
	p["nickname"] = "Changed retry"
	f.expect(parent, "child.create", p, codes.Aborted)
	p["nickname"] = "Managed learner"
	if got := len(familyItems(t, f.call(other, "child.list", map[string]any{}))); got != 0 {
		t.Fatal("foreign child leaked")
	}
	f.call(parent, "relationship.revoke", map[string]any{"id": r["id"]})
	if got := len(familyItems(t, f.call(parent, "child.list", map[string]any{}))); got != 0 {
		t.Fatal("revoked child listed active")
	}
	if got := f.call(parent, "child.create", p); got["id"] != r["id"] || got["status"] != "active" {
		t.Fatalf("safe explicit reactivation: %v", got)
	}
	// Once independently claimed, the creator cannot reactivate or alter grants.
	f.call(parent, "relationship.revoke", map[string]any{"id": r["id"]})
	if _, err := f.pool.Exec(context.Background(), `UPDATE users SET phone='135'||substring(replace(id::text,'-',''),1,8) WHERE id=$1`, child); err != nil {
		t.Fatal(err)
	}
	f.expect(parent, "child.create", p, codes.Aborted)
}

func TestFamilyInvitationConsentSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent, child, foreign := f.user(), f.user(), f.user()
	f.enable(parent)
	f.enable(foreign)
	i := f.invite(parent)
	preview := f.call(child, "invitation.preview", map[string]any{"code": i["code"]})
	if preview["parent_name"] != "Declared parent" || preview["verification"] != "self_declared" || preview["phone"] != nil || preview["code"] != nil {
		t.Fatal(preview)
	}
	list := f.call(parent, "invitation.list", map[string]any{})
	if strings.Contains(fmt.Sprint(list), i["code"].(string)) {
		t.Fatal("plaintext invitation in list")
	}
	var hash string
	if err := f.pool.QueryRow(context.Background(), `SELECT code_hash FROM family_invitations WHERE id=$1`, i["id"]).Scan(&hash); err != nil || hash == i["code"] || len(hash) != 64 {
		t.Fatalf("code not hashed: %q %v", hash, err)
	}
	f.expect(foreign, "invitation.revoke", map[string]any{"id": i["id"]}, codes.PermissionDenied)
	f.expect(parent, "invitation.accept", map[string]any{"code": i["code"], "granted_scopes": []string{"read_summary"}, "confirmed": true}, codes.PermissionDenied)
	f.expect(child, "invitation.accept", map[string]any{"code": i["code"], "granted_scopes": []string{"read_summary"}, "confirmed": false}, codes.InvalidArgument)
	r := f.accept(child, i, "read_summary")
	if r["verification"] != "mutual_confirmation" || len(r["granted_scopes"].([]any)) != 1 || r["managed_child"] != false {
		t.Fatal(r)
	}
	f.expect(foreign, "invitation.accept", map[string]any{"code": i["code"], "granted_scopes": []string{"read_summary"}, "confirmed": true}, codes.PermissionDenied)
	f.expect(parent, "relationship.update", map[string]any{"id": r["id"], "granted_scopes": []string{"read_summary", "assist_capture"}, "base_updated_at": r["updated_at"]}, codes.PermissionDenied)
	r = f.call(child, "relationship.update", map[string]any{"id": r["id"], "granted_scopes": []string{"assist_capture"}, "base_updated_at": r["updated_at"]})
	f.expect(child, "relationship.update", map[string]any{"id": r["id"], "granted_scopes": []string{}, "base_updated_at": "2020-01-01T00:00:00Z"}, codes.Aborted)
	if got := len(familyItems(t, f.call(child, "relationship.list", map[string]any{}))); got != 1 {
		t.Fatal("child perspective missing")
	}
	f.expect(foreign, "relationship.revoke", map[string]any{"id": r["id"]}, codes.PermissionDenied)
	f.call(child, "relationship.revoke", map[string]any{"id": r["id"]})
	if got := len(familyItems(t, f.call(parent, "child.list", map[string]any{}))); got != 0 {
		t.Fatal("revoked child listed")
	}
	expired := f.invite(parent)
	if _, err := f.pool.Exec(context.Background(), `UPDATE family_invitations SET expires_at=now()-interval '1 second' WHERE id=$1`, expired["id"]); err != nil {
		t.Fatal(err)
	}
	f.expect(child, "invitation.preview", map[string]any{"code": expired["code"]}, codes.PermissionDenied)
	f.expect(child, "invitation.accept", map[string]any{"code": expired["code"], "granted_scopes": []string{}, "confirmed": true}, codes.PermissionDenied)
	revoked := f.invite(parent)
	f.call(parent, "invitation.revoke", map[string]any{"id": revoked["id"]})
	f.expect(child, "invitation.preview", map[string]any{"code": revoked["code"]}, codes.PermissionDenied)
}

func TestFamilyInvitationCycleAndConcurrencySmoke(t *testing.T) {
	f := newFamilyFixture(t)
	a, b, c, d := f.user(), f.user(), f.user(), f.user()
	f.enable(a)
	f.enable(b)
	f.enable(c)
	f.accept(b, f.invite(a), "read_summary")
	f.accept(c, f.invite(b), "read_summary")
	cycle := f.invite(c)
	f.expect(a, "invitation.accept", map[string]any{"code": cycle["code"], "granted_scopes": []string{"read_summary"}, "confirmed": true}, codes.PermissionDenied)
	i := f.invite(a)
	var wg sync.WaitGroup
	errs := make(chan error, 2)
	for _, id := range []string{c, d} {
		wg.Add(1)
		go func(id string) {
			defer wg.Done()
			_, err := f.invoke(id, "invitation.accept", map[string]any{"code": i["code"], "granted_scopes": []string{"read_summary"}, "confirmed": true})
			errs <- err
		}(id)
	}
	wg.Wait()
	close(errs)
	succeeded, denied := 0, 0
	for err := range errs {
		if err == nil {
			succeeded++
		} else if status.Code(err) == codes.PermissionDenied {
			denied++
		} else {
			t.Fatal(err)
		}
	}
	if succeeded != 1 || denied != 1 {
		t.Fatalf("one-use violated: %d success, %d denied", succeeded, denied)
	}
	// No consent can cross tenant boundaries, even for an authenticated recipient.
	otherCtx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uuid.MustParse(d), Type: auth.TokenAccess, TenantID: "other-" + f.tenant})
	raw, _ := json.Marshal(map[string]any{"code": f.invite(a)["code"]})
	if _, err := f.srv.Family(otherCtx, &userv1.FamilyRequest{Operation: "invitation.preview", Payload: raw}); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("tenant invitation leak: %v", err)
	}
}

func TestFamilyAssistanceAuditSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent, child, foreign := f.user(), f.user(), f.user()
	f.enable(parent)
	f.enable(foreign)
	r := f.accept(child, f.invite(parent), "assist_capture")
	begin := map[string]any{"id": uuid.NewString(), "child_id": child, "action": "assist_capture", "resource_id": uuid.NewString(), "payload_hash": strings.Repeat("a", 64)}
	a := f.call(parent, "action.begin", begin)
	if a["status"] != "pending" || a["actor_id"] != parent || a["attempt"] != float64(1) {
		t.Fatal(a)
	}
	if retry := f.call(parent, "action.begin", begin); retry["id"] != a["id"] || retry["attempt"] != float64(1) {
		t.Fatal(retry)
	}
	begin["payload_hash"] = strings.Repeat("b", 64)
	f.expect(parent, "action.begin", begin, codes.Aborted)
	begin["payload_hash"] = strings.Repeat("a", 64)
	f.expect(foreign, "action.finish", map[string]any{"id": a["id"], "status": "succeeded", "attempt": 1}, codes.PermissionDenied)
	f.expect(child, "action.begin", begin, codes.PermissionDenied)
	finish := map[string]any{"id": a["id"], "status": "failed", "attempt": 1}
	f.call(parent, "action.finish", finish)
	a = f.call(parent, "action.begin", begin)
	if a["attempt"] != float64(2) || a["status"] != "pending" {
		t.Fatalf("failed ticket unrecoverable: %v", a)
	}
	f.expect(parent, "action.finish", finish, codes.Aborted)
	// Revocation immediately denies even retries of previously authorized work.
	f.call(child, "relationship.revoke", map[string]any{"id": r["id"]})
	f.expect(parent, "action.begin", begin, codes.PermissionDenied)
	finish["attempt"] = 2
	finish["status"] = "succeeded"
	a = f.call(parent, "action.finish", finish)
	if a["status"] != "succeeded" {
		t.Fatal(a)
	}
	f.call(parent, "action.finish", finish)
	finish["status"] = "failed"
	f.expect(parent, "action.finish", finish, codes.Aborted)
	f.expect(parent, "action.begin", begin, codes.PermissionDenied)
	events := familyItems(t, f.call(child, "action.list", map[string]any{}))
	if len(events) != 1 || events[0].(map[string]any)["actor_id"] != parent {
		t.Fatal(events)
	}
	if strings.Contains(fmt.Sprint(events), strings.Repeat("a", 64)) {
		t.Fatal("payload hash leaked from audit")
	}
	if got := len(familyItems(t, f.call(foreign, "action.list", map[string]any{"child_id": child}))); got != 0 {
		t.Fatal("foreign audit leaked")
	}
	var attempts int
	if err := f.pool.QueryRow(context.Background(), `SELECT count(*) FROM family_action_attempts WHERE action_id=$1`, a["id"]).Scan(&attempts); err != nil || attempts != 2 {
		t.Fatalf("attempt history: %d %v", attempts, err)
	}
}

func TestFamilyBoundsAndScopedActorsSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent, other, child := f.user(), f.user(), f.user()
	f.enable(parent)
	f.enable(other)
	readOnly := f.call(parent, "invitation.create", map[string]any{
		"requested_scopes": []string{"read_summary"}, "relationship": "parent",
	})
	f.expect(child, "invitation.accept", map[string]any{
		"code": readOnly["code"], "granted_scopes": []string{"assist_capture"}, "confirmed": true,
	}, codes.PermissionDenied)
	r := f.accept(child, readOnly, "read_summary")
	f.accept(child, f.invite(other), "read_summary")
	begin := map[string]any{"id": uuid.NewString(), "child_id": child, "action": "assist_capture", "payload_hash": strings.Repeat("a", 64)}
	f.expect(parent, "action.begin", begin, codes.PermissionDenied)
	begin["action"] = "read_summary"
	f.call(parent, "action.begin", begin)
	f.expect(other, "action.begin", begin, codes.Aborted)
	f.expect(parent, "action.finish", map[string]any{"id": begin["id"], "status": "succeeded"}, codes.InvalidArgument)
	f.call(parent, "action.finish", map[string]any{"id": begin["id"], "status": "succeeded", "attempt": 1})
	f.call(parent, "action.begin", begin)
	f.call(child, "relationship.update", map[string]any{"id": r["id"], "granted_scopes": []string{}, "base_updated_at": r["updated_at"]})
	f.expect(parent, "action.begin", begin, codes.PermissionDenied)

	for n := 0; n < 10; n++ {
		f.invite(parent)
	}
	f.expect(parent, "invitation.create", map[string]any{
		"requested_scopes": []string{"read_summary"}, "relationship": "parent",
	}, codes.ResourceExhausted)
	first := f.call(parent, "invitation.list", map[string]any{"limit": 1})
	if len(familyItems(t, first)) != 1 || first["next_cursor"] == "" {
		t.Fatal("invitation pagination not bounded", first)
	}
	second := f.call(parent, "invitation.list", map[string]any{"limit": 100, "cursor": first["next_cursor"]})
	if len(familyItems(t, second)) != 10 {
		t.Fatal("invitation cursor skipped or duplicated records", second)
	}
}

func TestFamilyManagedCreationQuotasSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent, independent := f.user(), f.user()
	f.enable(parent)
	var first map[string]any
	for n := 0; n < 20; n++ {
		id := uuid.NewString()
		f.users = append(f.users, id)
		r := f.call(parent, "child.create", map[string]any{
			"id": id, "nickname": fmt.Sprintf("Learner %d", n), "grade": 1, "guardian_declaration": true,
		})
		if n == 0 {
			first = r
		}
	}
	newChild := map[string]any{"id": uuid.NewString(), "nickname": "Over quota", "grade": 1, "guardian_declaration": true}
	f.expect(parent, "child.create", newChild, codes.ResourceExhausted)
	i := f.invite(parent)
	f.expect(independent, "invitation.accept", map[string]any{
		"code": i["code"], "granted_scopes": []string{"read_summary"}, "confirmed": true,
	}, codes.ResourceExhausted)
	f.call(parent, "relationship.revoke", map[string]any{"id": first["id"]})
	f.expect(parent, "child.create", newChild, codes.ResourceExhausted)
	f.call(parent, "child.create", map[string]any{
		"id": first["child_id"], "nickname": "Learner 0", "grade": 1, "guardian_declaration": true,
	})
}

func TestFamilyLifecycleAndStrictValidationSmoke(t *testing.T) {
	f := newFamilyFixture(t)
	parent, child := f.user(), f.user()
	f.enable(parent)
	f.accept(child, f.invite(parent), "read_summary")
	begin := map[string]any{"id": uuid.NewString(), "child_id": child, "action": "read_summary", "payload_hash": strings.Repeat("c", 64)}
	f.call(parent, "action.begin", begin)
	i := f.invite(parent)
	for _, raw := range []string{`{"display_name":"P","guardian_declaration":true,"adult_verified":true}`, `{"display_name":"P","display_name":"Q","guardian_declaration":true}`, `null`, `{} {}`, `{"display_name":null,"guardian_declaration":true}`} {
		if _, err := f.srv.Family(f.ctx(parent), &userv1.FamilyRequest{Operation: "profile.enable", Payload: []byte(raw)}); status.Code(err) != codes.InvalidArgument {
			t.Fatalf("strict JSON %s: %v", raw, err)
		}
	}
	f.expect(parent, "child.list", map[string]any{"limit": 101}, codes.InvalidArgument)
	f.expect(parent, "child.list", map[string]any{"cursor": "NOT-A-UUID"}, codes.InvalidArgument)
	f.expect(parent, "family.impersonate", map[string]any{}, codes.InvalidArgument)
	if _, err := f.srv.Family(context.Background(), &userv1.FamilyRequest{Operation: "profile.get", Payload: []byte(`{}`)}); status.Code(err) != codes.Unauthenticated {
		t.Fatal(err)
	}
	// Deleting either side denies fresh operations; restore cannot resurrect consent.
	if _, err := f.srv.DeleteAccount(f.ctx(child), &userv1.DeleteAccountRequest{}); err != nil {
		t.Fatal(err)
	}
	f.expect(parent, "action.begin", begin, codes.PermissionDenied)
	if _, err := f.pool.Exec(context.Background(), `UPDATE users SET deleted_at=NULL WHERE id=$1`, child); err != nil {
		t.Fatal(err)
	}
	f.expect(parent, "action.begin", begin, codes.PermissionDenied)
	if _, err := f.srv.DeleteAccount(f.ctx(parent), &userv1.DeleteAccountRequest{}); err != nil {
		t.Fatal(err)
	}
	f.expect(parent, "profile.get", map[string]any{}, codes.PermissionDenied)
	f.expect(child, "invitation.preview", map[string]any{"code": i["code"]}, codes.PermissionDenied)
	if _, err := f.pool.Exec(context.Background(), `UPDATE users SET deleted_at=NULL WHERE id=$1`, parent); err != nil {
		t.Fatal(err)
	}
	if p := f.call(parent, "profile.get", map[string]any{}); p["enabled"] != false {
		t.Fatal("parent privileges restored implicitly")
	}
	// New family tables never block physical user purging.
	if _, err := f.pool.Exec(context.Background(), `DELETE FROM users WHERE id=$1`, parent); err != nil {
		t.Fatalf("hard purge blocked: %v", err)
	}
}
