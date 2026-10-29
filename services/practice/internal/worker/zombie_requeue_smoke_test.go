package worker

// 冒烟测试：生成任务僵尸回收 + 判分失败覆写守卫（SMOKE_DATABASE_URL 启用，默认跳过）。
// 僵尸回收：GENERATING 超时（claimed_at 过老）的任务回队 PENDING 供重认领；
// 覆写守卫：已判分作答的 MarkAttemptGradeFailed 不得覆写判分结果（ErrNoRows 跳过）。

import (
	"context"
	"errors"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

func TestRequeueStaleGenerationTasksSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "6"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"原题"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}
	// 僵尸任务：GENERATING 且认领于 11 分钟前（超 zombieTaskTimeoutMin）
	var staleID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO generation_tasks (user_id, mistake_id, gen_type, count, status, claimed_at)
		 VALUES ($1, $2, 'VARIANT', 1, 'GENERATING', now() - interval '11 minutes') RETURNING id`,
		uid, mistakeID).Scan(&staleID); err != nil {
		t.Fatalf("insert stale task: %v", err)
	}
	// 对照任务：刚认领的 GENERATING 不应被回收
	var freshID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO generation_tasks (user_id, mistake_id, gen_type, count, status, claimed_at)
		 VALUES ($1, $2, 'VARIANT', 1, 'GENERATING', now()) RETURNING id`,
		uid, mistakeID).Scan(&freshID); err != nil {
		t.Fatalf("insert fresh task: %v", err)
	}

	n, err := sqlcdb.New(pool).RequeueStaleGenerationTasks(ctx, zombieTaskTimeoutMin)
	if err != nil {
		t.Fatalf("requeue: %v", err)
	}
	if n < 1 {
		t.Fatalf("应至少回收 1 个僵尸任务, got %d", n)
	}

	var status string
	var claimedAt pgtype.Timestamptz
	if err := pool.QueryRow(ctx,
		`SELECT status::text, claimed_at FROM generation_tasks WHERE id = $1`, staleID).Scan(&status, &claimedAt); err != nil {
		t.Fatalf("read stale task: %v", err)
	}
	if status != "PENDING" || claimedAt.Valid {
		t.Fatalf("僵尸任务应回队 PENDING 且清 claimed_at, got status=%s claimed_at.valid=%v", status, claimedAt.Valid)
	}
	if err := pool.QueryRow(ctx,
		`SELECT status::text FROM generation_tasks WHERE id = $1`, freshID).Scan(&status); err != nil {
		t.Fatalf("read fresh task: %v", err)
	}
	if status != "GENERATING" {
		t.Fatalf("未超时任务不应被回收, got %s", status)
	}
}

func TestMarkAttemptGradeFailedGuardSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	attemptID, _, _, _ := insertPendingAttempt(t, ctx, pool)
	q := sqlcdb.New(pool)

	// 已被判分（模拟并发下另一实例先判成功）
	if _, err := pool.Exec(ctx,
		`UPDATE practice_attempts SET is_correct = true, graded_by = 'LLM' WHERE id = $1`, attemptID); err != nil {
		t.Fatalf("grade attempt: %v", err)
	}

	// 失败计数不得覆写已判结果：0 行 → ErrNoRows，grader.markFailed 按此跳过
	_, err = q.MarkAttemptGradeFailed(ctx, sqlcdb.MarkAttemptGradeFailedParams{
		ID:              attemptID,
		GradeLastError:  pgtype.Text{String: "boom", Valid: true},
		GradeRetryCount: maxGradeRetries,
	})
	if !errors.Is(err, pgx.ErrNoRows) {
		t.Fatalf("已判分作答的 MarkAttemptGradeFailed 应 ErrNoRows, got %v", err)
	}

	var gradedBy string
	var retryCount int16
	if err := pool.QueryRow(ctx,
		`SELECT graded_by, grade_retry_count FROM practice_attempts WHERE id = $1`, attemptID).
		Scan(&gradedBy, &retryCount); err != nil {
		t.Fatalf("read attempt: %v", err)
	}
	if gradedBy != "LLM" || retryCount != 0 {
		t.Fatalf("已判结果被覆写: graded_by=%s retry=%d", gradedBy, retryCount)
	}

	// 未判分作答仍可正常计数（守卫不误伤正常失败路径）
	attemptID2, _, _, _ := insertPendingAttempt(t, ctx, pool)
	res, err := q.MarkAttemptGradeFailed(ctx, sqlcdb.MarkAttemptGradeFailedParams{
		ID:              attemptID2,
		GradeLastError:  pgtype.Text{String: "boom", Valid: true},
		GradeRetryCount: maxGradeRetries,
	})
	if err != nil {
		t.Fatalf("未判分作答记失败应成功: %v", err)
	}
	if res.GradeRetryCount != 1 {
		t.Fatalf("retry_count 应为 1, got %d", res.GradeRetryCount)
	}
}
