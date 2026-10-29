package server_test

// 冒烟测试：标签 / 批量 / 搜索 / 归档（SMOKE_DATABASE_URL 启用，默认跳过）。

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"testing"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func wantCode(t *testing.T, err error, c codes.Code, prefix string) {
	t.Helper()
	if status.Code(err) != c || !strings.HasPrefix(status.Convert(err).Message(), prefix) {
		t.Fatalf("want %v/%s, got %v", c, prefix, err)
	}
}

func TestTagsBatchSearchSmoke(t *testing.T) {
	pool := smokePool(t)
	ctx := context.Background()
	srv := server.NewMistakeServer(pool)
	uidA, uidB := smokeUser(t, pool), smokeUser(t, pool)
	ca, cb := smokeCtx(uidA), smokeCtx(uidB)

	push := func(c context.Context, m *mistakev1.Mutation) *mistakev1.MutationResult {
		t.Helper()
		m.MutationId, m.ClientUpdatedAt = uuid.New().String(), timestamppb.Now()
		resp, err := srv.SyncPush(c, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{m}})
		if err != nil {
			t.Fatal(err)
		}
		return resp.Results[0]
	}
	newMistake := func(c context.Context, stem string) string {
		t.Helper()
		id := uuid.New().String()
		b, _ := json.Marshal(map[string]any{"subject_id": 1, "content": map[string]any{"stem_text": stem}})
		if r := push(c, &mistakev1.Mutation{EntityType: "mistake", EntityId: id, Op: "create", Payload: b}); r.Status != "applied" {
			t.Fatalf("create mistake: %+v", r)
		}
		return id
	}
	list := func(c context.Context, req *mistakev1.ListMistakesRequest) []string {
		t.Helper()
		resp, err := srv.ListMistakes(c, req)
		if err != nil {
			t.Fatalf("list: %v", err)
		}
		var ids []string
		for _, m := range resp.Items {
			ids = append(ids, m.Id)
		}
		return ids
	}
	contains := func(ids []string, id string) bool {
		for _, x := range ids {
			if x == id {
				return true
			}
		}
		return false
	}

	// ---- 标签规则 ----
	tag, err := srv.CreateTag(ca, &mistakev1.CreateTagRequest{Name: "  易错 Tag "})
	if err != nil || tag.Name != "易错 Tag" {
		t.Fatalf("create: %v %v", tag, err)
	}
	_, err = srv.CreateTag(ca, &mistakev1.CreateTagRequest{Name: "易错 TAG"})
	wantCode(t, err, codes.AlreadyExists, "TAG_NAME_DUPLICATE")
	if _, err = srv.CreateTag(cb, &mistakev1.CreateTagRequest{Name: "易错 tag"}); err != nil {
		t.Fatalf("另一用户可同名: %v", err)
	}
	for _, bad := range []string{"", "  ", strings.Repeat("a", 21), "x\ny"} {
		_, err = srv.CreateTag(ca, &mistakev1.CreateTagRequest{Name: bad})
		wantCode(t, err, codes.InvalidArgument, "TAG_NAME_INVALID")
	}
	// 重命名：撞名 / 自身改大小写允许
	other, _ := srv.CreateTag(ca, &mistakev1.CreateTagRequest{Name: "other"})
	_, err = srv.UpdateTag(ca, &mistakev1.UpdateTagRequest{Id: other.Id, Name: ptr("易错 tag")})
	wantCode(t, err, codes.AlreadyExists, "TAG_NAME_DUPLICATE")
	if _, err = srv.UpdateTag(ca, &mistakev1.UpdateTagRequest{Id: tag.Id, Name: ptr("易错 tag")}); err != nil {
		t.Fatalf("自身改大小写: %v", err)
	}
	// 越权：B 不能改/删 A 的标签
	_, err = srv.UpdateTag(cb, &mistakev1.UpdateTagRequest{Id: tag.Id, Name: ptr("hack")})
	wantCode(t, err, codes.NotFound, "TAG_NOT_FOUND")
	_, err = srv.DeleteTag(cb, &mistakev1.DeleteTagRequest{Id: tag.Id})
	wantCode(t, err, codes.NotFound, "TAG_NOT_FOUND")

	// 每用户上限 50（已有 2 个：tag、other）
	for i := 0; i < 48; i++ {
		if _, err = srv.CreateTag(ca, &mistakev1.CreateTagRequest{Name: fmt.Sprintf("t%02d", i)}); err != nil {
			t.Fatalf("tag %d: %v", i, err)
		}
	}
	_, err = srv.CreateTag(ca, &mistakev1.CreateTagRequest{Name: "overflow"})
	wantCode(t, err, codes.FailedPrecondition, "TAG_LIMIT_EXCEEDED")
	// sync 通道同样受限
	r := push(ca, &mistakev1.Mutation{EntityType: "tag", EntityId: uuid.New().String(), Op: "create", Payload: []byte(`{"name":"viaSync","type":"CAUSE"}`)})
	if r.Status != "error" || r.Code != "TAG_LIMIT_EXCEEDED" {
		t.Fatalf("sync 超限: %+v", r)
	}

	// ---- 批量：打标签 / 部分成功 / 越权 / 幂等 / 每题 ≤10 ----
	m1, m2 := newMistake(ca, "函数单调性 100% 的题"), newMistake(ca, "几何 a_b 题")
	foreign := newMistake(cb, "别人的题")
	resp, err := srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{
		Ids: []string{m1, foreign, uuid.New().String(), "bad-id", m1}, Action: "add_tag", TagId: tag.Id})
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]*mistakev1.BatchItemResult{}
	for _, it := range resp.Results {
		got[it.Id] = it
	}
	if len(resp.Results) != 4 { // 重复 id 去重
		t.Fatalf("results=%d", len(resp.Results))
	}
	if got[m1].Status != "ok" || !got[m1].Changed || got[foreign].Status != "not_found" || got["bad-id"].Status != "error" {
		t.Fatalf("partial: %+v", resp.Results)
	}
	resp, _ = srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{Ids: []string{m1}, Action: "add_tag", TagId: tag.Id})
	if resp.Results[0].Status != "ok" || resp.Results[0].Changed {
		t.Fatalf("幂等: %+v", resp.Results[0])
	}
	// B 的错题不能被 A 的批量碰到；A 不能用 B 的标签
	var bTag string
	if lt, _ := srv.ListTags(cb, &mistakev1.ListTagsRequest{}); lt != nil {
		for _, x := range lt.Items {
			if !x.System {
				bTag = x.Id
			}
		}
	}
	_, err = srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{Ids: []string{m1}, Action: "add_tag", TagId: bTag})
	wantCode(t, err, codes.NotFound, "TAG_NOT_FOUND")
	_, err = srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{Action: "archive"})
	wantCode(t, err, codes.InvalidArgument, "VALIDATION_FAILED")
	_, err = srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{Ids: make([]string, 101), Action: "archive"})
	wantCode(t, err, codes.ResourceExhausted, "BATCH_TOO_LARGE")
	_, err = srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{Ids: []string{m1}, Action: "explode"})
	wantCode(t, err, codes.InvalidArgument, "VALIDATION_FAILED")

	// 每题 ≤10：已有 1 个，再挂 9 个成功，第 11 个失败
	lt, _ := srv.ListTags(ca, &mistakev1.ListTagsRequest{})
	added := 1
	for _, x := range lt.Items {
		if x.System || x.Id == tag.Id {
			continue
		}
		resp, _ = srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{Ids: []string{m1}, Action: "add_tag", TagId: x.Id})
		if added < 10 {
			if resp.Results[0].Status != "ok" {
				t.Fatalf("第 %d 个应成功: %+v", added+1, resp.Results[0])
			}
			added++
			continue
		}
		if resp.Results[0].Status != "error" || resp.Results[0].Code != "TAG_LIMIT_PER_MISTAKE" {
			t.Fatalf("第 11 个应失败: %+v", resp.Results[0])
		}
		break
	}

	// ---- 搜索：转义 / 中文 / 标签 AND / 隔离 ----
	if ids := list(ca, &mistakev1.ListMistakesRequest{Q: "100%"}); len(ids) != 1 || ids[0] != m1 {
		t.Fatalf("%% 应按字面匹配: %v", ids)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{Q: "%"}); len(ids) != 1 {
		t.Fatalf("单个 %% 不得匹配全部: %v", ids)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{Q: "a_b"}); len(ids) != 1 || ids[0] != m2 {
		t.Fatalf("_ 应按字面匹配: %v", ids)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{Q: `\`}); len(ids) != 0 {
		t.Fatalf("反斜杠: %v", ids)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{Q: "'; DROP TABLE mistakes;--"}); len(ids) != 0 {
		t.Fatalf("注入串: %v", ids)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{Q: "单调性"}); len(ids) != 1 || ids[0] != m1 {
		t.Fatalf("中文: %v", ids)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{Q: "别人的"}); len(ids) != 0 {
		t.Fatalf("越权搜索: %v", ids)
	}
	if _, err = srv.ListMistakes(ca, &mistakev1.ListMistakesRequest{Q: strings.Repeat("a", 51)}); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("q 超长: %v", err)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{TagIds: []string{tag.Id}}); len(ids) != 1 || ids[0] != m1 {
		t.Fatalf("tag 过滤: %v", ids)
	}
	var unattached string
	if err := pool.QueryRow(ctx, `SELECT id FROM tags WHERE user_id=$1 AND deleted_at IS NULL AND id NOT IN (SELECT tag_id FROM mistake_tags WHERE mistake_id=$2 AND deleted_at IS NULL) LIMIT 1`, uidA, m1).Scan(&unattached); err != nil {
		t.Fatal(err)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{TagIds: []string{tag.Id, unattached}}); len(ids) != 0 {
		t.Fatalf("tag_ids 为 AND 语义: %v", ids)
	}
	// 知识点名称搜索
	var kpID int64
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, $1, 3) RETURNING id`, "独特知识点"+uuid.NewString()[:8]).Scan(&kpID); err != nil {
		t.Fatal(err)
	}
	var kpName string
	_ = pool.QueryRow(ctx, `SELECT name FROM knowledge_points WHERE id=$1`, kpID).Scan(&kpName)
	if _, err := pool.Exec(ctx, `INSERT INTO mistake_kps (mistake_id, kp_id) VALUES ($1, $2)`, m2, kpID); err != nil {
		t.Fatal(err)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{Q: kpName}); len(ids) != 1 || ids[0] != m2 {
		t.Fatalf("KP 名搜索: %v", ids)
	}

	// ---- 归档 / 同步往返 ----
	resp, _ = srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{Ids: []string{m2}, Action: "archive"})
	if resp.Results[0].Status != "ok" || !resp.Results[0].Changed {
		t.Fatalf("archive: %+v", resp.Results[0])
	}
	if contains(list(ca, &mistakev1.ListMistakesRequest{}), m2) {
		t.Fatal("默认列表不应含归档")
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{Archived: "only"}); len(ids) != 1 || ids[0] != m2 {
		t.Fatalf("archived=only: %v", ids)
	}
	if !contains(list(ca, &mistakev1.ListMistakesRequest{Archived: "include"}), m2) {
		t.Fatal("archived=include")
	}
	// 老客户端全量 push（无 archived 字段）不得取消归档
	var seq2 int64
	if err := pool.QueryRow(ctx, `SELECT sync_seq FROM mistakes WHERE id=$1`, m2).Scan(&seq2); err != nil {
		t.Fatal(err)
	}
	r = push(ca, &mistakev1.Mutation{EntityType: "mistake", EntityId: m2, Op: "update",
		BaseSeq: seq2, Payload: []byte(`{"subject_id":1,"content":{"stem_text":"几何 a_b 题 改"}}`)})
	if r.Status != "applied" {
		t.Fatalf("旧客户端 push: %+v", r)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{Archived: "only"}); len(ids) != 1 {
		t.Fatalf("旧客户端 push 不应取消归档 (push=%+v): %v", r, ids)
	}
	pull, err := srv.SyncPull(ca, &mistakev1.SyncPullRequest{Limit: 500})
	if err != nil {
		t.Fatal(err)
	}
	var sawArchived bool
	for _, ch := range pull.Changes {
		if ch.EntityType == "mistake" && ch.EntityId == m2 && ch.Op == "upsert" && strings.Contains(string(ch.Payload), `"archived_at"`) {
			sawArchived = true
		}
	}
	if !sawArchived {
		t.Fatal("sync pull 应下发 archived_at")
	}
	resp, _ = srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{Ids: []string{m2}, Action: "unarchive"})
	if !resp.Results[0].Changed {
		t.Fatal("unarchive")
	}

	// ---- 删标签：摘除 + 其他设备通过 mistake upsert 收到新 tag_ids ----
	cursor := pull.NextCursor
	dres, err := srv.DeleteTag(ca, &mistakev1.DeleteTagRequest{Id: tag.Id})
	if err != nil || dres.DetachedMistakes != 1 {
		t.Fatalf("delete tag: %v %v", dres, err)
	}
	if _, err = srv.DeleteTag(ca, &mistakev1.DeleteTagRequest{Id: tag.Id}); err != nil {
		t.Fatalf("删除幂等: %v", err)
	}
	pull, _ = srv.SyncPull(ca, &mistakev1.SyncPullRequest{Cursor: cursor, Limit: 500})
	var tagDel, mistakeUp bool
	for _, ch := range pull.Changes {
		if ch.EntityType == "tag" && ch.EntityId == tag.Id && ch.Op == "delete" {
			tagDel = true
		}
		if ch.EntityType == "mistake" && ch.EntityId == m1 && ch.Op == "upsert" && !strings.Contains(string(ch.Payload), tag.Id) {
			mistakeUp = true
		}
	}
	if !tagDel || !mistakeUp {
		t.Fatalf("tagDel=%v mistakeUp=%v", tagDel, mistakeUp)
	}
	if ids := list(ca, &mistakev1.ListMistakesRequest{TagIds: []string{tag.Id}}); len(ids) != 0 {
		t.Fatalf("已删标签过滤应无结果: %v", ids)
	}

	// ---- 批量删除：墓碑 + 幂等 + 越权 ----
	cursor = pull.NextCursor
	resp, _ = srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{Ids: []string{m1, foreign}, Action: "delete"})
	if resp.Results[0].Status != "ok" || resp.Results[1].Status != "not_found" {
		t.Fatalf("delete: %+v", resp.Results)
	}
	resp, _ = srv.BatchMistakeAction(ca, &mistakev1.BatchMistakeActionRequest{Ids: []string{m1}, Action: "delete"})
	if resp.Results[0].Status != "ok" {
		t.Fatalf("重复删除应幂等: %+v", resp.Results[0])
	}
	pull, _ = srv.SyncPull(ca, &mistakev1.SyncPullRequest{Cursor: cursor, Limit: 500})
	var tomb bool
	for _, ch := range pull.Changes {
		if ch.EntityType == "mistake" && ch.EntityId == m1 && ch.Op == "delete" {
			tomb = true
		}
	}
	if !tomb {
		t.Fatal("sync 应下发墓碑")
	}
	if contains(list(ca, &mistakev1.ListMistakesRequest{Archived: "include"}), m1) {
		t.Fatal("软删不应出现在列表")
	}
	if ids := list(cb, &mistakev1.ListMistakesRequest{}); len(ids) != 1 || ids[0] != foreign {
		t.Fatalf("B 的错题不受影响: %v", ids)
	}
}

func ptr[T any](v T) *T { return &v }
