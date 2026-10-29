package server_test

// 冒烟测试：错题软删决策收尾（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：删除（SyncPush delete / ConfirmOcr 放弃识别）统一走 deleted_at 软删后，
// 详情/列表不可见、同步下行只下发 delete 事件、GetKpStats 统计计数下降、
// review_plans 不联动删除（复习侧按计划存续）；ApplyOcrResult 补偿通道补发
// mistake.recognized outbox 事件（→ notification-svc 推送「识别完成」）。

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func TestSoftDeleteVisibilitySmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	ctx := context.Background()

	var kpID int64
	if err := pool.QueryRow(ctx,
		`INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, '软删统计知识点', 3) RETURNING id`).Scan(&kpID); err != nil {
		t.Fatalf("insert kp: %v", err)
	}
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1,$2,1,'{"stem_text":"待删除"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistake_kps (mistake_id, kp_id, confirmed) VALUES ($1,$2,true)`, mistakeID, kpID); err != nil {
		t.Fatalf("attach kp: %v", err)
	}
	// 复习计划：软删后应按计划存续（不联动删除）
	if _, err := pool.Exec(ctx,
		`INSERT INTO review_plans (user_id, mistake_id, next_review_at, lapse_count) VALUES ($1,$2, now(), 3)`,
		uid, mistakeID); err != nil {
		t.Fatalf("insert review plan: %v", err)
	}

	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)

	statsOf := func() (int32, int64) {
		resp, err := srv.GetKpStats(sctx, &mistakev1.GetKpStatsRequest{SubjectId: 1, KpIds: []int64{kpID}})
		if err != nil {
			t.Fatalf("GetKpStats: %v", err)
		}
		for _, s := range resp.Stats {
			if s.KpId == kpID {
				return s.MistakeCount, s.TotalLapses
			}
		}
		return 0, 0
	}
	if count, lapses := statsOf(); count != 1 || lapses != 3 {
		t.Fatalf("删除前统计应 count=1/lapses=3, got %d/%d", count, lapses)
	}

	// SyncPush delete → 软删
	resp, err := srv.SyncPush(sctx, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{{
		MutationId: uuid.New().String(), EntityType: "mistake", EntityId: mistakeID.String(),
		Op: "delete", ClientUpdatedAt: timestamppb.Now(),
	}}})
	if err != nil {
		t.Fatalf("SyncPush: %v", err)
	}
	if got := resp.Results[0].Status; got != "applied" {
		t.Fatalf("delete status = %s (%s)", got, resp.Results[0].Message)
	}
	// 软删而非物理删除
	var deleted bool
	if err := pool.QueryRow(ctx,
		`SELECT deleted_at IS NOT NULL FROM mistakes WHERE id = $1`, mistakeID).Scan(&deleted); err != nil {
		t.Fatalf("reload mistake: %v", err)
	}
	if !deleted {
		t.Fatal("删除后 deleted_at 应已置位（软删）")
	}

	// 详情不可见
	if _, err := srv.GetMistake(sctx, &mistakev1.GetMistakeRequest{Id: mistakeID.String()}); status.Code(err) != codes.NotFound {
		t.Fatalf("删除后详情应 NotFound, got %v", err)
	}
	// 列表不可见
	list, err := srv.ListMistakes(sctx, &mistakev1.ListMistakesRequest{SubjectId: 1})
	if err != nil {
		t.Fatalf("ListMistakes: %v", err)
	}
	for _, it := range list.Items {
		if it.Id == mistakeID.String() {
			t.Fatal("删除后列表不应包含该错题")
		}
	}
	// 同步下行：只下发 delete 事件，不下发 upsert
	pull, err := srv.SyncPull(sctx, &mistakev1.SyncPullRequest{Cursor: 0, Limit: 500})
	if err != nil {
		t.Fatalf("SyncPull: %v", err)
	}
	var ops []string
	for _, ch := range pull.Changes {
		if ch.EntityId == mistakeID.String() {
			ops = append(ops, ch.Op)
		}
	}
	if len(ops) != 1 || ops[0] != "delete" {
		t.Fatalf("下行应只有一条 delete 事件, got %v", ops)
	}
	// 统计计数下降
	if count, lapses := statsOf(); count != 0 || lapses != 0 {
		t.Fatalf("删除后统计应 count=0/lapses=0, got %d/%d", count, lapses)
	}
	// review_plans 存续
	var plans int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM review_plans WHERE mistake_id = $1`, mistakeID).Scan(&plans); err != nil {
		t.Fatalf("count plans: %v", err)
	}
	if plans != 1 {
		t.Fatalf("软删不应联动删除 review_plans, got %d", plans)
	}
}

func TestConfirmOcrRejectSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	ctx := context.Background()
	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)

	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content, ocr_status) VALUES ($1,$2,1,'{"stem_text":"识别待确认"}','RECOGNIZING')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}

	// 放弃识别结果 → 整题软删
	if _, err := srv.ConfirmOcr(sctx, &mistakev1.ConfirmOcrRequest{
		Id: mistakeID.String(), Accepted: false,
	}); err != nil {
		t.Fatalf("ConfirmOcr reject: %v", err)
	}
	var deleted bool
	if err := pool.QueryRow(ctx,
		`SELECT deleted_at IS NOT NULL FROM mistakes WHERE id = $1`, mistakeID).Scan(&deleted); err != nil {
		t.Fatalf("reload: %v", err)
	}
	if !deleted {
		t.Fatal("放弃识别结果应软删该错题")
	}
	if _, err := srv.GetMistake(sctx, &mistakev1.GetMistakeRequest{Id: mistakeID.String()}); status.Code(err) != codes.NotFound {
		t.Fatalf("拒绝后详情应 NotFound, got %v", err)
	}
	// 重复拒绝幂等成功（软删语义与 SyncPush delete 一致：重复删除不报错）
	if _, err := srv.ConfirmOcr(sctx, &mistakev1.ConfirmOcrRequest{
		Id: mistakeID.String(), Accepted: false,
	}); err != nil {
		t.Fatalf("重复拒绝应幂等成功: %v", err)
	}
	if _, err := srv.ConfirmOcr(sctx, &mistakev1.ConfirmOcrRequest{
		Id: mistakeID.String(), Accepted: true,
		Content: &commonv1.ProblemContent{StemText: "x"},
	}); status.Code(err) != codes.NotFound {
		t.Fatalf("已删错题确认应 NotFound, got %v", err)
	}
}

func TestApplyOcrResultOutboxSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	ctx := context.Background()
	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)

	var kpID int64
	if err := pool.QueryRow(ctx,
		`INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, '补偿通道知识点', 3) RETURNING id`).Scan(&kpID); err != nil {
		t.Fatalf("insert kp: %v", err)
	}
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content, ocr_status) VALUES ($1,$2,1,'{"stem_text":"原始"}','RECOGNIZING')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}

	// 补偿通道回写：落库 + 补发 mistake.recognized（notification-svc 推送「识别完成」）
	if _, err := srv.ApplyOcrResult(sctx, &mistakev1.ApplyOcrResultRequest{
		MistakeId:      mistakeID.String(),
		Recognized:     &commonv1.ProblemContent{StemText: "补偿识别结果"},
		SuggestedKpIds: []int64{kpID},
	}); err != nil {
		t.Fatalf("ApplyOcrResult: %v", err)
	}
	var stem, ocrStatus string
	if err := pool.QueryRow(ctx,
		`SELECT content->>'stem_text', ocr_status FROM mistakes WHERE id = $1`, mistakeID).Scan(&stem, &ocrStatus); err != nil {
		t.Fatalf("reload: %v", err)
	}
	if stem != "补偿识别结果" || ocrStatus != "DONE" {
		t.Fatalf("stem=%q ocr_status=%q, want 补偿识别结果/DONE", stem, ocrStatus)
	}
	m := fetchOutbox(t, pool, eventbus.TopicMistakeRecognized, mistakeID.String())
	if m["user_id"] != uid.String() {
		t.Fatalf("payload user_id = %v, want %s", m["user_id"], uid)
	}
	if rec, ok := m["recognized"].(map[string]any); !ok || rec["stem_text"] != "补偿识别结果" {
		t.Fatalf("payload recognized 错误: %v", m["recognized"])
	}

	// 已软删错题不可回写（deleted_at 过滤）
	if _, err := pool.Exec(ctx, `UPDATE mistakes SET deleted_at = now() WHERE id = $1`, mistakeID); err != nil {
		t.Fatalf("soft delete: %v", err)
	}
	if _, err := srv.ApplyOcrResult(sctx, &mistakev1.ApplyOcrResultRequest{
		MistakeId:  mistakeID.String(),
		Recognized: &commonv1.ProblemContent{StemText: "迟到回写"},
	}); status.Code(err) != codes.NotFound {
		t.Fatalf("已删错题回写应 NotFound, got %v", err)
	}
}
