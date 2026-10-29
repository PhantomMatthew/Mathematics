package server_test

import (
	"context"
	"errors"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/server"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

func TestSubjectProfileValidationAndAuthentication(t *testing.T) {
	srv := server.NewKnowledgeServer(nil, nil)
	if _, err := srv.GetSubjectProfile(context.Background(), &knowledgev1.GetSubjectProfileRequest{SubjectId: 1}); status.Code(err) != codes.Unauthenticated {
		t.Fatalf("unauthenticated call: %v", err)
	}
	ctx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uuid.New()})
	for _, id := range []int32{-1, 0, 32768, 65537} {
		if _, err := srv.GetSubjectProfile(ctx, &knowledgev1.GetSubjectProfileRequest{SubjectId: id}); status.Code(err) != codes.InvalidArgument {
			t.Errorf("invalid ID %d: %v", id, err)
		}
	}
	if _, err := srv.GetSubjectProfile(ctx, nil); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("nil request: %v", err)
	}

	manager := auth.NewManager("subject-profile-test-32-byte-secret", "mistake-app")
	info := &grpc.UnaryServerInfo{FullMethod: knowledgev1.KnowledgeService_GetSubjectProfile_FullMethodName}
	for _, target := range []string{"knowledge", "practice"} {
		out := manager.AppendInternalCall(context.Background(), "practice", target, uuid.Nil)
		md, _ := metadata.FromOutgoingContext(out)
		in := metadata.NewIncomingContext(context.Background(), md)
		_, err := auth.UnaryInterceptor(manager, false, "knowledge")(in, &knowledgev1.GetSubjectProfileRequest{}, info,
			func(ctx context.Context, req any) (any, error) {
				uid, err := auth.UserIDFromContext(ctx)
				if err != nil || uid != uuid.Nil {
					t.Fatalf("internal nil acting user lost: %v %v", uid, err)
				}
				return srv.GetSubjectProfile(ctx, req.(*knowledgev1.GetSubjectProfileRequest))
			})
		want := codes.InvalidArgument // Reaches handler, not rejected for nil acting user.
		if target != "knowledge" {
			want = codes.Unauthenticated
		}
		if status.Code(err) != want {
			t.Errorf("internal audience %q: %v; want %v", target, err, want)
		}
	}
}

func TestSubjectProfileSmoke(t *testing.T) {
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
	catalogLock(t, ctx, pool)
	srv := server.NewKnowledgeServer(pool, nil, server.WithSubjectProfiles(subjectprofile.Default()))
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{Type: auth.TokenInternal, UserID: uuid.Nil})
	for _, tt := range []struct{ name, code, comparison string }{
		{"高中英语", "english", subjectprofile.StrictComparison},
		{"高中数学", "math", subjectprofile.MathComparison},
		{"历史测试" + uuid.NewString()[:8], "generic", subjectprofile.StrictComparison},
	} {
		var id int16
		err := pool.QueryRow(ctx, `INSERT INTO subjects(id, name)
			SELECT candidate::smallint, $1 FROM generate_series(31000, 31999) candidate
			WHERE NOT EXISTS (SELECT 1 FROM subjects WHERE id = candidate)
			ORDER BY candidate LIMIT 1
			ON CONFLICT (name) DO NOTHING RETURNING id`, tt.name).Scan(&id)
		created := err == nil
		if errors.Is(err, pgx.ErrNoRows) {
			err = pool.QueryRow(ctx, `SELECT id FROM subjects WHERE name = $1`, tt.name).Scan(&id)
		}
		if err != nil {
			t.Fatal(err)
		}
		func() {
			defer func() {
				if created {
					if _, err := pool.Exec(ctx, `DELETE FROM subjects WHERE id = $1`, id); err != nil {
						t.Error(err)
					}
				}
			}()
			got, err := srv.GetSubjectProfile(sctx, &knowledgev1.GetSubjectProfileRequest{SubjectId: int32(id)})
			if err != nil {
				t.Fatal(err)
			}
			if got.SubjectId != int32(id) || got.Name != tt.name || got.Code != tt.code || got.Comparison != tt.comparison ||
				got.GenerationInstructions == "" || got.VerificationInstructions == "" || got.GradingInstructions == "" {
				t.Errorf("unexpected profile: %+v", got)
			}
		}()
		if created {
			if _, err := srv.GetSubjectProfile(sctx, &knowledgev1.GetSubjectProfileRequest{SubjectId: int32(id)}); status.Code(err) != codes.NotFound {
				t.Fatalf("missing subject must not fabricate a profile: %v", err)
			}
		}
	}
}
