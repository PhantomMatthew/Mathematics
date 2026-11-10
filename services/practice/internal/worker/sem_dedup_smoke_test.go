package worker

// 冒烟测试：embedding 语义去重的存储与向量检索（§9.3 第④层增强）。
// 需要真实 pgvector schema（generated_problems.embedding 为 VECTOR(1024)）；
// dev 冒烟库若为 bytea 降级 schema 则 t.Skip——重建库（migrate down/up）后再跑。
// SMOKE_DATABASE_URL 启用，默认跳过。

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/pgvector/pgvector-go"

	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

// requireVectorSchema 检测 embedding 列是否真实 pgvector 类型，否则跳过。
// 连接/查询故障按 Fatal 处理（与其他冒烟测试一致），仅 schema 不匹配才 Skip。
// vector 是扩展类型，information_schema.data_type 显示 USER-DEFINED，须看 udt_name。
func requireVectorSchema(t *testing.T, ctx context.Context, pool *pgxpool.Pool) {
	t.Helper()
	var udtName string
	err := pool.QueryRow(ctx,
		`SELECT udt_name FROM information_schema.columns
		 WHERE table_name = 'generated_problems' AND column_name = 'embedding'`).Scan(&udtName)
	if err != nil {
		t.Fatalf("probe embedding column type: %v", err)
	}
	if udtName != "vector" {
		t.Skipf("generated_problems.embedding 类型为 %q（bytea 降级 schema），跳过向量冒烟；"+
			"请先重建 dev 库（migrate down/up 000001_init）加载真实 pgvector schema", udtName)
	}
}

// unitVec 第 dim 维为 1 的 1024 维单位向量。
func unitVec(dim int) []float32 {
	v := make([]float32, 1024)
	v[dim] = 1
	return v
}

func TestSemanticDedupSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	requireVectorSchema(t, ctx, pool)

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "3"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"原题"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}
	var taskID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO generation_tasks (user_id, mistake_id, gen_type, count) VALUES ($1, $2, 'VARIANT', 1) RETURNING id`,
		uid, mistakeID).Scan(&taskID); err != nil {
		t.Fatalf("insert task: %v", err)
	}

	q := sqlcdb.New(pool)
	content := []byte(`{"stem_text":"变式","answer":"42"}`)
	mkProblem := func(emb *pgvector.Vector) uuid.UUID {
		row, err := q.InsertGeneratedProblem(ctx, sqlcdb.InsertGeneratedProblemParams{
			TaskID: pgtype.UUID{Bytes: taskID, Valid: true}, UserID: uid, MistakeID: pgtype.UUID{Bytes: mistakeID, Valid: true},
			Content:   content,
			Simhash:   pgtype.Int8{Int64: 123, Valid: true},
			Embedding: emb,
		})
		if err != nil {
			t.Fatalf("insert problem: %v", err)
		}
		return row.ID
	}

	// 一题带 embedding（e0 方向），一题 NULL（历史行，不参与语义去重）
	base := pgvector.NewVector(unitVec(0))
	embeddedID := mkProblem(&base)
	nullID := mkProblem(nil)

	// 近邻查询：同方向微扰向量 → 相似度 ≈ 1 > 0.92（命中语义重复），
	// 且最近邻必须是带向量的行（NULL 行被 WHERE embedding IS NOT NULL 排除）
	near := unitVec(0)
	near[1] = 0.01
	row, err := q.FindSimilarProblem(ctx, sqlcdb.FindSimilarProblemParams{
		MistakeID: pgtype.UUID{Bytes: mistakeID, Valid: true}, Embedding: pgvector.NewVector(near),
	})
	if err != nil {
		t.Fatalf("find similar (near): %v", err)
	}
	if row.ID != embeddedID {
		t.Fatalf("最近邻应为带 embedding 的行 %s, got %s（NULL 行 %s 不应参与）", embeddedID, row.ID, nullID)
	}
	if row.Similarity <= 0.92 {
		t.Fatalf("近邻相似度 = %.4f, want > 0.92", row.Similarity)
	}

	// 正交向量 → 相似度 ≈ 0，低于阈值（不判重）
	row, err = q.FindSimilarProblem(ctx, sqlcdb.FindSimilarProblemParams{
		MistakeID: pgtype.UUID{Bytes: mistakeID, Valid: true}, Embedding: pgvector.NewVector(unitVec(511)),
	})
	if err != nil {
		t.Fatalf("find similar (far): %v", err)
	}
	if row.Similarity >= 0.92 {
		t.Fatalf("正交向量相似度 = %.4f, want < 0.92（不命中语义重复）", row.Similarity)
	}

	// 不同 mistake_id 隔离：查不到候选（ErrNoRows）
	other, err := q.FindSimilarProblem(ctx, sqlcdb.FindSimilarProblemParams{
		MistakeID: pgtype.UUID{Bytes: uuid.New(), Valid: true}, Embedding: pgvector.NewVector(near),
	})
	if err == nil {
		t.Fatalf("其他错题不应有语义候选, got %+v", other)
	}
}
