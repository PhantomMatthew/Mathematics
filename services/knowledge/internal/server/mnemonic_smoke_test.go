package server

import (
	"context"
	"encoding/json"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestMnemonicContentGovernanceSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	author, reviewer, reader := uuid.New(), uuid.New(), uuid.New()
	t.Setenv("KNOWLEDGE_CONTENT_REVIEWER_IDS", reviewer.String())
	for _, id := range []uuid.UUID{author, reviewer, reader} {
		if _, err := pool.Exec(ctx, `INSERT INTO users(id,nickname) VALUES($1,'mnemonic fixture')`, id); err != nil {
			t.Fatal(err)
		}
	}
	var subject int16
	if err := pool.QueryRow(ctx, `INSERT INTO subjects(id,name) SELECT n::smallint,$1 FROM generate_series(31000,31999) n
		WHERE NOT EXISTS(SELECT 1 FROM subjects WHERE id=n) ORDER BY n LIMIT 1 RETURNING id`, "mnemonic-"+author.String()[:8]).Scan(&subject); err != nil {
		t.Fatal(err)
	}
	code := "mnemonic-" + uuid.NewString()
	var kp int64
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points(subject_id,name,level,code,summary,detail)
		VALUES($1,'平方差公式',3,$2,'两数平方的差',$3) RETURNING id`, subject, code,
		`{"formulas":["a^2-b^2=(a+b)(a-b)"],"examples":["计算 10^2-8^2"]}`).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_, _ = pool.Exec(ctx, `DELETE FROM knowledge_content_documents WHERE kp_id=$1`, kp)
		_, _ = pool.Exec(ctx, `DELETE FROM knowledge_points WHERE id=$1`, kp)
		_, _ = pool.Exec(ctx, `DELETE FROM subjects WHERE id=$1`, subject)
		_, _ = pool.Exec(ctx, `DELETE FROM users WHERE id=ANY($1::uuid[])`, []uuid.UUID{author, reviewer, reader})
	})
	srv := NewKnowledgeServer(pool, nil)
	contextResult, err := srv.GetMnemonicContext(auth.ContextWithClaims(ctx, &auth.Claims{Type: auth.TokenInternal, Service: mirrorCallerService}),
		&knowledgev1.GetMnemonicContextRequest{Id: kp})
	if err != nil || contextResult.Kp.Code != code || len(contextResult.Formulas) != 1 {
		t.Fatalf("mnemonic context: %+v, %v", contextResult, err)
	}
	call := func(actor uuid.UUID, op string, body any, want codes.Code) map[string]any {
		t.Helper()
		raw, _ := json.Marshal(body)
		response, err := srv.Content(auth.ContextWithClaims(ctx, &auth.Claims{UserID: actor, Type: auth.TokenAccess}),
			&knowledgev1.ContentRequest{Operation: op, Payload: raw})
		if status.Code(err) != want {
			t.Fatalf("%s expected %v, got %v", op, want, err)
		}
		var result map[string]any
		if err == nil && json.Unmarshal(response.Payload, &result) != nil {
			t.Fatalf("%s invalid response", op)
		}
		return result
	}
	id := uuid.NewString()
	draft := map[string]any{
		"id": id, "kp_id": kp, "kind": "mnemonic", "source_title": "原创整理", "license": "original",
		"mnemonic": map[string]any{
			"title": "平方差助记", "strategy": "rhyme",
			"lines":          []any{map[string]any{"text": "平方差，和乘差", "meaning": "两数平方的差等于和与差的乘积", "formula_anchors": []string{"a^2-b^2=(a+b)(a-b)"}}},
			"cautions":       []string{"注意两项的位置"},
			"recall_cards":   []any{map[string]any{"kind": "reconstruct", "cue": "写出平方差公式", "answer": "a^2-b^2=(a+b)(a-b)"}},
			"source_context": map[string]any{"catalog_version": 7, "kp_code": code, "formulas": []string{"a^2-b^2=(a+b)(a-b)"}},
		},
	}
	call(author, "content.create", draft, codes.OK)
	call(author, "content.create", draft, codes.OK)
	call(reader, "content.get", map[string]any{"id": id}, codes.NotFound)
	call(author, "content.review", map[string]any{"id": id, "base_revision": 1, "decision": "approve", "comment": "self"}, codes.PermissionDenied)
	call(author, "content.submit", map[string]any{"id": id, "base_revision": 1}, codes.OK)
	call(reviewer, "content.review", map[string]any{"id": id, "base_revision": 1, "decision": "approve", "comment": "checked"}, codes.OK)
	call(reviewer, "content.publish", map[string]any{"id": id, "base_revision": 1}, codes.OK)
	public := call(reader, "content.get", map[string]any{"id": id}, codes.OK)
	if public["kind"] != "mnemonic" || public["mnemonic"] == nil {
		t.Fatalf("published mnemonic missing: %+v", public)
	}
	page := call(reader, "content.list", map[string]any{"kind": "mnemonic", "kp_id": kp, "scope": "published"}, codes.OK)
	if len(page["items"].([]any)) != 1 {
		t.Fatalf("published mnemonic not indexed: %+v", page)
	}
	var kind string
	if err := pool.QueryRow(ctx, `SELECT kind FROM knowledge_content_published_meta WHERE content_id=$1`, id).Scan(&kind); err != nil || kind != "mnemonic" {
		t.Fatalf("published meta kind=%q: %v", kind, err)
	}
	call(author, "content.withdraw", map[string]any{"id": id, "base_revision": 1, "reason": "recheck"}, codes.OK)
	call(reader, "content.get", map[string]any{"id": id}, codes.NotFound)
}
