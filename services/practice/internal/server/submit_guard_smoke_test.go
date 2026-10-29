package server_test

// 冒烟测试：SubmitAnswers 状态守卫（SMOKE_DATABASE_URL 启用，默认跳过）。
// FINISHED/GENERATING 套卷交卷必须 FailedPrecondition（防重试/并发重复累加作答），
// READY 套卷正常受理。

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

func TestSubmitAnswersStatusGuardSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	itemID, _ := setupPracticeGraph(t, ctx, pool, uid)
	var setID uuid.UUID
	if err := pool.QueryRow(ctx,
		`SELECT set_id FROM practice_items WHERE id = $1`, itemID).Scan(&setID); err != nil {
		t.Fatalf("resolve set: %v", err)
	}

	srv := server.NewPracticeServer(pool, nil, server.WithSubjectProvider(smokeSubjectProfiles{}))
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	submit := func() error {
		_, err := srv.SubmitAnswers(sctx, &practicev1.SubmitAnswersRequest{
			SetId: setID.String(),
			Answers: []*practicev1.Answer{
				{ItemId: itemID.String(), UserAnswer: "42", AttemptId: uuid.New().String()},
			},
		})
		return err
	}

	// GENERATING（setupPracticeGraph 默认值）：不可交卷
	if err := submit(); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("GENERATING 套卷交卷应 FailedPrecondition, got %v", err)
	}

	// READY：正常受理
	if _, err := pool.Exec(ctx, `UPDATE practice_sets SET status = 'READY' WHERE id = $1`, setID); err != nil {
		t.Fatalf("set ready: %v", err)
	}
	if err := submit(); err != nil {
		t.Fatalf("READY 套卷交卷应成功: %v", err)
	}

	// FINISHED（全客观题即时判分后已完结；显式置位兜底）：不得再交卷
	if _, err := pool.Exec(ctx, `UPDATE practice_sets SET status = 'FINISHED' WHERE id = $1`, setID); err != nil {
		t.Fatalf("set finished: %v", err)
	}
	if err := submit(); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("FINISHED 套卷交卷应 FailedPrecondition, got %v", err)
	}
}
