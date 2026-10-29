package server_test

// 冒烟测试：ListMistakes 关联回填 / ILIKE 转义 / MinMistakeSyncSeq 游标口径
// （SMOKE_DATABASE_URL 启用，默认跳过）。
// 回填：ListMistakes 必须带 kp_ids/tag_ids（export worker 的 kp 过滤依赖，缺则恒空）；
// 转义：q 中的 %/_ 按字面匹配，不得退化为全库通配；
// 游标：min_seq 取 mistakes 与 tags 两侧最小（共用 mistake_sync_seq 序列）。

import (
	"context"
	"strings"
	"testing"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func TestListMistakesAssociationsAndSearchSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)
	ctx := context.Background()

	var kpID int64
	if err := pool.QueryRow(ctx,
		`INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, '回填知识点', 3) RETURNING id`).Scan(&kpID); err != nil {
		t.Fatalf("insert kp: %v", err)
	}
	tagID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO tags (id, user_id, name, type) VALUES ($1, $2, '回填标签', 'CAUSE')`, tagID, uid); err != nil {
		t.Fatalf("insert tag: %v", err)
	}

	// 带关联的错题（题干含 100% 字面量，供 ILIKE 转义验证）
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1,$2,1,'{"stem_text":"正确率 100% 的题"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistake_kps (mistake_id, kp_id, confirmed) VALUES ($1,$2,true)`, mistakeID, kpID); err != nil {
		t.Fatalf("attach kp: %v", err)
	}
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistake_tags (mistake_id, tag_id) VALUES ($1,$2)`, mistakeID, tagID); err != nil {
		t.Fatalf("attach tag: %v", err)
	}
	// 对照错题：无关联、题干不含 %
	otherID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1,$2,1,'{"stem_text":"普通题"}')`,
		otherID, uid); err != nil {
		t.Fatalf("insert other: %v", err)
	}

	// 1. 关联回填：kp_ids/tag_ids 非空且正确
	resp, err := srv.ListMistakes(sctx, &mistakev1.ListMistakesRequest{SubjectId: 1})
	if err != nil {
		t.Fatalf("ListMistakes: %v", err)
	}
	var found *mistakev1.Mistake
	for _, m := range resp.Items {
		if m.Id == mistakeID.String() {
			found = m
		}
		if m.Id == otherID.String() && (len(m.KpIds) > 0 || len(m.TagIds) > 0) {
			t.Fatalf("无关联错题被串填: %+v", m)
		}
	}
	if found == nil {
		t.Fatal("ListMistakes 未返回目标错题")
	}
	if len(found.KpIds) != 1 || found.KpIds[0] != kpID {
		t.Fatalf("kp_ids 回填错误: %v", found.KpIds)
	}
	if len(found.TagIds) != 1 || found.TagIds[0] != tagID.String() {
		t.Fatalf("tag_ids 回填错误: %v", found.TagIds)
	}

	// 2. ILIKE 转义：q="%" 不得匹配全部（未转义时 '%' 是通配符，两题都会命中）
	qResp, err := srv.ListMistakes(sctx, &mistakev1.ListMistakesRequest{SubjectId: 1, Q: "%"})
	if err != nil {
		t.Fatalf("ListMistakes q=%%: %v", err)
	}
	for _, m := range qResp.Items {
		if m.Id == otherID.String() {
			t.Fatal("q=\"%\" 命中了不含 %% 的错题（通配符未转义）")
		}
	}
	hit := false
	for _, m := range qResp.Items {
		if m.Id == mistakeID.String() {
			hit = true
		}
	}
	if !hit {
		t.Fatal("q=\"%\" 应字面命中含 % 的错题")
	}
}

func TestMinSyncSeqUnionTagsSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)
	ctx := context.Background()

	// tag 先建（占较小 sync_seq），mistake 后建：两侧共用 mistake_sync_seq 序列
	tagID := uuid.New()
	var tagSeq int64
	if err := pool.QueryRow(ctx,
		`INSERT INTO tags (id, user_id, name, type) VALUES ($1, $2, '游标标签', 'CAUSE') RETURNING sync_seq`,
		tagID, uid).Scan(&tagSeq); err != nil {
		t.Fatalf("insert tag: %v", err)
	}
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1,$2,1,'{"stem_text":"游标题"}')`,
		uuid.New(), uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}

	// 游标恰为 tag 的 seq：min 取两侧最小（=tagSeq）时不应判过期；
	// 只看 mistakes 的旧实现 min>tagSeq 会误判 CURSOR_EXPIRED
	_, err := srv.SyncPull(sctx, &mistakev1.SyncPullRequest{Cursor: tagSeq, Limit: 10})
	if err != nil {
		if status.Code(err) == codes.FailedPrecondition && strings.Contains(err.Error(), "CURSOR_EXPIRED") {
			t.Fatalf("游标=%d 不应过期（tag 占用的 seq 参与 min 计算）: %v", tagSeq, err)
		}
		t.Fatalf("SyncPull: %v", err)
	}
}
