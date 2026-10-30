package server

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestContentRejectsForgedReviewFieldsAndUnsafeSourceDeclarations(t *testing.T) {
	for _, raw := range []string{
		`{"id":"a","reviewer_id":"forged"}`, `{"id":"a","id":"b"}`, `null`, `{"title":null}`, `{} {}`,
	} {
		if err := contentDecode([]byte(raw), &contentRequest{}); status.Code(err) != codes.InvalidArgument {
			t.Fatalf("accepted forged/ambiguous payload %s: %v", raw, err)
		}
	}
	body := contentBody{Title: "Reference", SourceTitle: "Original source", SourceURL: "https://example.com/lesson",
		License: "reference_only"}
	if err := validateContentBody(body); err != nil {
		t.Fatal(err)
	}
	body.Explanation = "Copied material"
	if validateContentBody(body) == nil {
		t.Fatal("reference-only contribution accepted copied lesson text")
	}
	body.License, body.SourceURL = "original", "https://user:password@example.com"
	if validateContentBody(body) == nil {
		t.Fatal("source URL accepted embedded credentials")
	}
}

func TestContentReviewPublicationRollbackAndIssueSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	author, reviewer, reader := uuid.New(), uuid.New(), uuid.New()
	t.Setenv("KNOWLEDGE_CONTENT_REVIEWER_IDS", author.String()+","+reviewer.String())
	for _, id := range []uuid.UUID{author, reviewer, reader} {
		if _, err := pool.Exec(ctx, "INSERT INTO users(id,nickname,grade) VALUES($1,'content fixture',5)", id); err != nil {
			t.Fatal(err)
		}
	}
	tag, err := pool.Exec(ctx, "INSERT INTO subjects(id,name) VALUES(29042,'content fixture') ON CONFLICT DO NOTHING")
	if err != nil {
		t.Fatal(err)
	}
	var curriculum int
	err = pool.QueryRow(ctx, `INSERT INTO curricula(subject_id,code,name,publisher,stage)
		VALUES(29042,$1,'Content test','Test','primary') RETURNING id`, "ct-"+uuid.NewString()[:16]).Scan(&curriculum)
	if err != nil {
		t.Fatal(err)
	}
	var kp, gap int64
	for _, out := range []*int64{&kp, &gap} {
		if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points(subject_id,curriculum_id,name,level,grade_range) VALUES(29042,$1,'Concept',3,'[5,6)') RETURNING id`,
			curriculum).Scan(out); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() {
		_, _ = pool.Exec(ctx, "DELETE FROM knowledge_content_documents WHERE kp_id IN ($1,$2)", kp, gap)
		_, _ = pool.Exec(ctx, "DELETE FROM knowledge_content_issues WHERE kp_id IN ($1,$2)", kp, gap)
		_, _ = pool.Exec(ctx, "DELETE FROM knowledge_points WHERE id IN ($1,$2)", kp, gap)
		_, _ = pool.Exec(ctx, "DELETE FROM curricula WHERE id=$1", curriculum)
		if tag.RowsAffected() == 1 {
			_, _ = pool.Exec(ctx, "DELETE FROM subjects WHERE id=29042")
		}
		_, _ = pool.Exec(ctx, "DELETE FROM users WHERE id=ANY($1::uuid[])", []uuid.UUID{author, reviewer, reader})
	})
	server := NewKnowledgeServer(pool, nil)
	call := func(actor uuid.UUID, op string, body any, want codes.Code) map[string]any {
		t.Helper()
		raw, _ := json.Marshal(body)
		response, err := server.Content(auth.ContextWithClaims(ctx, &auth.Claims{UserID: actor, Type: auth.TokenAccess}),
			&knowledgev1.ContentRequest{Operation: op, Payload: raw})
		if status.Code(err) != want {
			t.Fatalf("%s expected %v, got %v", op, want, err)
		}
		var result map[string]any
		if err == nil && json.Unmarshal(response.Payload, &result) != nil {
			t.Fatalf("%s invalid JSON response", op)
		}
		return result
	}
	id := uuid.NewString()
	draft := map[string]any{"id": id, "kp_id": kp, "title": "Original explanation", "explanation": "An original lesson",
		"worked_example": "A worked example", "practice_prompt": "Try a new example", "practice_answer": "Compare the conditions",
		"source_title": "My teaching notes", "license": "original"}
	call(author, "content.create", draft, codes.OK)
	call(author, "content.create", draft, codes.OK)
	call(reader, "content.get", map[string]any{"id": id}, codes.NotFound)
	call(reader, "content.list", map[string]any{"scope": "review"}, codes.PermissionDenied)
	call(reviewer, "content.publish", map[string]any{"id": id, "base_revision": 1}, codes.FailedPrecondition)
	call(author, "content.submit", map[string]any{"id": id, "base_revision": 1}, codes.OK)
	call(author, "content.review", map[string]any{"id": id, "base_revision": 1, "decision": "approve", "comment": "Self approval"}, codes.PermissionDenied)
	call(reviewer, "content.review", map[string]any{"id": id, "base_revision": 1, "decision": "approve", "comment": "Checked explanation and source"}, codes.OK)
	call(reviewer, "content.publish", map[string]any{"id": id, "base_revision": 1}, codes.OK)
	edit := map[string]any{}
	for k, v := range draft {
		edit[k] = v
	}
	edit["base_revision"], edit["title"] = 1, "Private revised draft"
	call(author, "content.update", edit, codes.OK)
	call(author, "content.update", edit, codes.OK)
	public := call(reader, "content.get", map[string]any{"id": id}, codes.OK)
	if public["revision"] != float64(1) || public["title"] != draft["title"] {
		t.Fatalf("unreviewed revision leaked: %v", public)
	}
	retry := call(author, "content.create", draft, codes.OK)
	if retry["revision"] != float64(2) {
		t.Fatal("lost create acknowledgment overwrote the edited draft")
	}
	call(reader, "content.create", draft, codes.AlreadyExists)
	call(author, "content.submit", map[string]any{"id": id, "base_revision": 2}, codes.OK)
	call(reviewer, "content.review", map[string]any{"id": id, "base_revision": 2, "decision": "approve", "comment": "Checked revised lesson"}, codes.OK)
	call(reviewer, "content.publish", map[string]any{"id": id, "base_revision": 2}, codes.OK)
	rolled := call(reviewer, "content.rollback", map[string]any{"id": id, "base_revision": 2, "target_revision": 1, "reason": "Restore the prior reviewed explanation"}, codes.OK)
	if rolled["revision"] != float64(3) || rolled["title"] != draft["title"] {
		t.Fatal("rollback did not restore reviewed content as a new revision")
	}
	call(author, "content.update", edit, codes.Aborted)
	coverage := call(reader, "content.coverage", map[string]any{"curriculum_id": curriculum}, codes.OK)
	items := coverage["items"].([]any)
	row := items[0].(map[string]any)
	if row["leaf_concepts"] != float64(2) || row["published_concepts"] != float64(1) || row["missing_reviewed_lessons"] != float64(1) {
		t.Fatalf("coverage counted drafts or duplicate versions: %v", coverage)
	}
	gradeRows := row["grades"].([]any)
	gradeFive := gradeRows[4].(map[string]any)
	if gradeFive["grade"] != float64(5) || gradeFive["published_concepts"] != float64(1) || gradeFive["missing_reviewed_lessons"] != float64(1) {
		t.Fatal("grade-level coverage did not preserve the content gap")
	}
	issueID := uuid.NewString()
	report := map[string]any{"id": issueID, "content_id": id, "reason": "Please clarify the example"}
	issue := call(reader, "content.issue.create", report, codes.OK)
	call(reader, "content.issue.create", report, codes.OK)
	resolution := map[string]any{"id": issueID, "base_updated_at": issue["updated_at"], "status": "resolved", "response": "A revised example is planned"}
	call(reader, "content.issue.update", resolution, codes.PermissionDenied)
	call(reviewer, "content.issue.update", resolution, codes.OK)
	call(reviewer, "content.issue.update", resolution, codes.OK)
	resolution["response"] = "A stale conflicting resolution"
	call(reviewer, "content.issue.update", resolution, codes.Aborted)
	history := call(reader, "content.history", map[string]any{"id": id}, codes.OK)
	encoded, _ := json.Marshal(history)
	if !strings.Contains(string(encoded), `"revision":1`) || !strings.Contains(string(encoded), `"revision":3`) {
		t.Fatal("published revision history missing")
	}
	firstPage := call(reader, "content.history", map[string]any{"id": id, "limit": 1}, codes.OK)
	secondPage := call(reader, "content.history", map[string]any{"id": id, "limit": 1, "before_revision": firstPage["next_before_revision"]}, codes.OK)
	if firstPage["has_more"] != true || len(secondPage["items"].([]any)) != 1 {
		t.Fatal("revision history cannot be paged")
	}
	withdraw := map[string]any{"id": id, "base_revision": 3, "reason": "Recheck the source permission"}
	call(reader, "content.withdraw", withdraw, codes.PermissionDenied)
	call(author, "content.withdraw", withdraw, codes.OK)
	call(author, "content.withdraw", withdraw, codes.OK)
	call(reader, "content.get", map[string]any{"id": id}, codes.NotFound)
	call(reviewer, "content.publish", map[string]any{"id": id, "base_revision": 4}, codes.FailedPrecondition)
	call(author, "content.submit", map[string]any{"id": id, "base_revision": 4}, codes.OK)
	call(reviewer, "content.review", map[string]any{"id": id, "base_revision": 4, "decision": "approve", "comment": "Permission checked again"}, codes.OK)
	call(reviewer, "content.publish", map[string]any{"id": id, "base_revision": 4}, codes.OK)
	if _, err := pool.Exec(ctx, "UPDATE users SET deleted_at=clock_timestamp() WHERE id=$1", author); err != nil {
		t.Fatal(err)
	}
	call(reader, "content.get", map[string]any{"id": id}, codes.NotFound)
	call(reviewer, "content.publish", map[string]any{"id": id, "base_revision": 4}, codes.FailedPrecondition)
	if _, err := pool.Exec(ctx, "UPDATE users SET deleted_at=NULL WHERE id=$1", author); err != nil {
		t.Fatal(err)
	}
	call(reader, "content.get", map[string]any{"id": id}, codes.NotFound)
	call(reviewer, "content.publish", map[string]any{"id": id, "base_revision": 4}, codes.FailedPrecondition)
	if _, err := pool.Exec(ctx, "UPDATE users SET deleted_at=clock_timestamp() WHERE id=$1", reviewer); err != nil {
		t.Fatal(err)
	}
	call(reviewer, "content.list", map[string]any{"scope": "review"}, codes.PermissionDenied)
}
