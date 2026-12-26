package retention_test

// 冒烟测试：90 天同步历史清理（SMOKE_DATABASE_URL 启用，默认跳过）。
// 覆盖：幂等记录按期清理；边界仅取早于保留期的检查点；超期 tombstone 物理删除而
// 有复习计划引用的错题 / 未超期 tombstone / 活跃行保留；保留期内已拉取的客户端不会 410。

import (
	"context"
	"os"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/syncretention"
	"github.com/phantommatthew/mathematics/services/mistake/internal/retention"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func TestRetentionSmoke(t *testing.T) {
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
	exec := func(sql string, args ...any) {
		t.Helper()
		if _, err := pool.Exec(ctx, sql, args...); err != nil {
			t.Fatalf("%s: %v", sql, err)
		}
	}
	var oldFloor int64
	if err := pool.QueryRow(ctx, `SELECT min_cursor FROM sync_retention WHERE scope='user_data'`).Scan(&oldFloor); err != nil {
		t.Fatal(err)
	}
	type checkpoint struct {
		headSeq    int64
		recordedAt time.Time
	}
	var checkpoints []checkpoint
	rows, err := pool.Query(ctx, `SELECT head_seq,recorded_at FROM sync_retention_checkpoints WHERE scope='user_data'`)
	if err != nil {
		t.Fatal(err)
	}
	for rows.Next() {
		var cp checkpoint
		if err := rows.Scan(&cp.headSeq, &cp.recordedAt); err != nil {
			rows.Close()
			t.Fatal(err)
		}
		checkpoints = append(checkpoints, cp)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		t.Fatal(err)
	}
	rows.Close()
	t.Cleanup(func() {
		if _, err := pool.Exec(ctx, `DELETE FROM sync_retention_checkpoints WHERE scope='user_data'`); err != nil {
			t.Error(err)
		}
		for _, cp := range checkpoints {
			if _, err := pool.Exec(ctx, `INSERT INTO sync_retention_checkpoints(scope,head_seq,recorded_at)
				VALUES('user_data',$1,$2)`, cp.headSeq, cp.recordedAt); err != nil {
				t.Error(err)
			}
		}
		if _, err := pool.Exec(ctx, `UPDATE sync_retention SET min_cursor=$1 WHERE scope='user_data'`, oldFloor); err != nil {
			t.Error(err)
		}
	})
	exec(`DELETE FROM sync_retention_checkpoints WHERE scope='user_data'`)

	uid := uuid.New()
	exec(`INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "8"+uid.String()[:10])
	exec(`INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`)
	newMistake := func() uuid.UUID {
		id := uuid.New()
		exec(`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`, id, uid)
		return id
	}
	old := time.Now().AddDate(0, 0, -100)
	expired, withPlan, recent, live := newMistake(), newMistake(), newMistake(), newMistake()
	exec(`INSERT INTO review_plans (user_id, mistake_id, next_review_at) VALUES ($1, $2, now())`, uid, withPlan)
	exec(`UPDATE mistakes SET deleted_at=$2 WHERE id=$1`, expired, old)
	exec(`UPDATE mistakes SET deleted_at=$2 WHERE id=$1`, withPlan, old)
	exec(`UPDATE mistakes SET deleted_at=now() WHERE id=$1`, recent)
	var tombSeq int64
	if err := pool.QueryRow(ctx, `SELECT sync_seq FROM mistakes WHERE id=$1`, expired).Scan(&tombSeq); err != nil {
		t.Fatal(err)
	}

	oldMut, freshMut := uuid.New(), uuid.New()
	exec(`INSERT INTO processed_mutations (mutation_id, user_id, applied_at, result) VALUES ($1,$2,$3,'{}')`, oldMut, uid, old)
	exec(`INSERT INTO processed_mutations (mutation_id, user_id, result) VALUES ($1,$2,'{}')`, freshMut, uid)

	cfg := syncretention.Config{
		Scope: "user_data", Sequence: "mistake_sync_seq", Retention: 90 * 24 * time.Hour,
		Purge: retention.PurgeTombstones, LockKey: 7311999,
	}
	// 第一轮在「91 天前」记录检查点：此前没有检查点，边界不得前移、tombstone 不得删除
	res, err := syncretention.RunOnce(ctx, pool, cfg, time.Now().AddDate(0, 0, -91))
	if err != nil {
		t.Fatal(err)
	}
	if !res.CheckpointRecorded || res.Floor != oldFloor {
		t.Fatalf("first run: %+v oldFloor=%d", res, oldFloor)
	}
	var n int
	pool.QueryRow(ctx, `SELECT count(*) FROM mistakes WHERE id=$1`, expired).Scan(&n)
	if n != 1 {
		t.Fatal("tombstone purged before any checkpoint aged past retention")
	}

	// 空闲但已排空的客户端：cursor 被推进到 head，之后不会被边界误判过期。
	// 共享库可能已有超过一页的历史，必须拉到末页而不是假设第一页即排空。
	srv := server.NewMistakeServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	var drainedCursor int64
	for page := 0; ; page++ {
		if page >= 100 {
			t.Fatal("pull did not drain after 100 pages")
		}
		pull, err := srv.SyncPull(sctx, &mistakev1.SyncPullRequest{Cursor: drainedCursor, Limit: 500})
		if err != nil {
			t.Fatalf("pull page %d: %v", page, err)
		}
		drainedCursor = pull.NextCursor
		if !pull.HasMore {
			break
		}
	}
	if drainedCursor < tombSeq {
		t.Fatalf("drained pull cursor %d must reach head >= %d", drainedCursor, tombSeq)
	}

	res, err = syncretention.RunOnce(ctx, pool, cfg, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if res.MutationsDeleted < 1 || res.Floor < tombSeq {
		t.Fatalf("second run: %+v tombSeq=%d", res, tombSeq)
	}
	count := func(table string, id uuid.UUID) int {
		var c int
		pool.QueryRow(ctx, `SELECT count(*) FROM `+table+` WHERE id=$1`, id).Scan(&c)
		return c
	}
	if count("mistakes", expired) != 0 {
		t.Error("expired tombstone should be purged")
	}
	if count("mistakes", withPlan) != 1 || count("mistakes", recent) != 1 || count("mistakes", live) != 1 {
		t.Error("mistake with review plan / recent tombstone / live row must be kept")
	}
	pool.QueryRow(ctx, `SELECT count(*) FROM processed_mutations WHERE mutation_id=ANY($1)`, []uuid.UUID{oldMut, freshMut}).Scan(&n)
	if n != 1 {
		t.Errorf("only the fresh mutation should remain, got %d", n)
	}

	// 已在边界之上的客户端继续正常拉取；边界之下才 410
	if _, err := srv.SyncPull(sctx, &mistakev1.SyncPullRequest{Cursor: drainedCursor, Limit: 500}); err != nil {
		t.Fatalf("up-to-date client got %v", err)
	}
	if res.Floor > 1 {
		if _, err := srv.SyncPull(sctx, &mistakev1.SyncPullRequest{Cursor: res.Floor - 1, Limit: 500}); status.Code(err) != codes.FailedPrecondition {
			t.Fatalf("stale client should get CURSOR_EXPIRED, got %v", err)
		}
	}

	// 再跑一轮：幂等
	again, err := syncretention.RunOnce(ctx, pool, cfg, time.Now())
	if err != nil || again.TombstonesDeleted != 0 || again.Floor != res.Floor {
		t.Fatalf("rerun not idempotent: %+v %v", again, err)
	}
}
