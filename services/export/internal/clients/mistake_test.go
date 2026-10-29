package clients

// MistakeClient.ListMistakes 游标分页循环测试：fake 收窄接口 mistakeLister，
// 多页响应验证续拉、cursor 传递、累计上限截断与错误透传。

import (
	"context"
	"errors"
	"fmt"
	"testing"

	"github.com/google/uuid"
	"google.golang.org/grpc"
	"google.golang.org/grpc/metadata"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
)

type fakeMistakeLister struct {
	pages    []*mistakev1.ListMistakesResponse
	requests []*mistakev1.ListMistakesRequest
	errAt    int // 第几次调用返回 err（-1 = 不报错）
	err      error
	ctx      context.Context
}

func (f *fakeMistakeLister) ListMistakes(ctx context.Context, in *mistakev1.ListMistakesRequest, _ ...grpc.CallOption) (*mistakev1.ListMistakesResponse, error) {
	f.ctx = ctx
	f.requests = append(f.requests, in)
	call := len(f.requests) - 1
	if f.errAt >= 0 && call == f.errAt {
		return nil, f.err
	}
	if call >= len(f.pages) {
		return nil, fmt.Errorf("unexpected call %d", call)
	}
	return f.pages[call], nil
}

// makePages 生成 total 条错题按 pageSize 分页的响应，游标为 "c1","c2",...
func makePages(total, pageSize int) []*mistakev1.ListMistakesResponse {
	var pages []*mistakev1.ListMistakesResponse
	for start := 0; start < total; start += pageSize {
		end := start + pageSize
		if end > total {
			end = total
		}
		resp := &mistakev1.ListMistakesResponse{Page: &commonv1.PageResponse{}}
		for i := start; i < end; i++ {
			resp.Items = append(resp.Items, &mistakev1.Mistake{Id: fmt.Sprintf("m-%03d", i)})
		}
		if end < total {
			resp.Page.HasMore = true
			resp.Page.NextCursor = fmt.Sprintf("c%d", len(pages)+1)
		}
		pages = append(pages, resp)
	}
	return pages
}

func newTestClient(f *fakeMistakeLister) *MistakeClient {
	return &MistakeClient{cli: f} // auth 为 nil：AppendInternalCall 对 nil Manager 安全（回退 x-user-id）
}

// 250 条分 3 页（100/100/50），limit=500 应拉全：3 次调用，cursor 逐页传递。
func TestListMistakesPaginatesAllPages(t *testing.T) {
	f := &fakeMistakeLister{pages: makePages(250, 100), errAt: -1}
	uid := uuid.New()
	items, err := newTestClient(f).ListMistakes(context.Background(), uid, 1, 500)
	if err != nil {
		t.Fatalf("ListMistakes: %v", err)
	}
	if len(items) != 250 {
		t.Fatalf("应拉全 250 条，实际 %d", len(items))
	}
	if items[0].Id != "m-000" || items[249].Id != "m-249" {
		t.Fatalf("条目顺序/边界错误: first=%s last=%s", items[0].Id, items[249].Id)
	}
	if len(f.requests) != 3 {
		t.Fatalf("应调用 3 次，实际 %d", len(f.requests))
	}
	for i, wantLimit := range []int32{100, 100, 100} {
		if got := f.requests[i].Page.GetLimit(); got != wantLimit {
			t.Errorf("第 %d 页 limit 应为 %d，实际 %d", i, wantLimit, got)
		}
	}
	for i, wantCursor := range []string{"", "c1", "c2"} {
		if got := f.requests[i].Page.GetCursor(); got != wantCursor {
			t.Errorf("第 %d 页 cursor 应为 %q，实际 %q", i, wantCursor, got)
		}
	}
	if got := f.requests[0].GetSubjectId(); got != 1 {
		t.Errorf("subject_id 应透传为 1，实际 %d", got)
	}
	// 身份注入：nil auth 回退 x-user-id 出站元数据
	md, ok := metadata.FromOutgoingContext(f.ctx)
	if !ok || len(md.Get("x-user-id")) == 0 || md.Get("x-user-id")[0] != uid.String() {
		t.Errorf("出站 ctx 应携带 x-user-id=%s，实际 %v", uid, md.Get("x-user-id"))
	}
}

// limit=150：第二页只请求剩余 50，累计达到上限即停（不再请求第三页），结果截断为 150。
func TestListMistakesTruncatesAtLimit(t *testing.T) {
	f := &fakeMistakeLister{pages: makePages(250, 100), errAt: -1}
	items, err := newTestClient(f).ListMistakes(context.Background(), uuid.New(), 1, 150)
	if err != nil {
		t.Fatalf("ListMistakes: %v", err)
	}
	if len(items) != 150 {
		t.Fatalf("应截断到 150 条，实际 %d", len(items))
	}
	if len(f.requests) != 2 {
		t.Fatalf("应调用 2 次，实际 %d", len(f.requests))
	}
	if got := f.requests[1].Page.GetLimit(); got != 50 {
		t.Errorf("第二页 limit 应为剩余 50，实际 %d", got)
	}
}

// 单页 has_more=false：一次调用即返回。
func TestListMistakesSinglePage(t *testing.T) {
	f := &fakeMistakeLister{pages: makePages(30, 100), errAt: -1}
	items, err := newTestClient(f).ListMistakes(context.Background(), uuid.New(), 0, 500)
	if err != nil {
		t.Fatalf("ListMistakes: %v", err)
	}
	if len(items) != 30 {
		t.Fatalf("应返回 30 条，实际 %d", len(items))
	}
	if len(f.requests) != 1 {
		t.Fatalf("应调用 1 次，实际 %d", len(f.requests))
	}
}

// 防御：has_more=true 但 next_cursor 为空时停止，避免死循环。
func TestListMistakesStopsOnEmptyCursor(t *testing.T) {
	f := &fakeMistakeLister{
		errAt: -1,
		pages: []*mistakev1.ListMistakesResponse{{
			Items: []*mistakev1.Mistake{{Id: "m-000"}},
			Page:  &commonv1.PageResponse{HasMore: true, NextCursor: ""},
		}},
	}
	items, err := newTestClient(f).ListMistakes(context.Background(), uuid.New(), 0, 500)
	if err != nil {
		t.Fatalf("ListMistakes: %v", err)
	}
	if len(items) != 1 || len(f.requests) != 1 {
		t.Fatalf("空 cursor 应停止续拉: items=%d calls=%d", len(items), len(f.requests))
	}
}

// 第二页报错：错误透传，不吞掉。
func TestListMistakesPropagatesError(t *testing.T) {
	f := &fakeMistakeLister{pages: makePages(250, 100), errAt: 1, err: errors.New("boom")}
	_, err := newTestClient(f).ListMistakes(context.Background(), uuid.New(), 1, 500)
	if err == nil || err.Error() != "boom" {
		t.Fatalf("应透传第二页错误，实际 %v", err)
	}
	if len(f.requests) != 2 {
		t.Fatalf("应调用 2 次后失败，实际 %d", len(f.requests))
	}
}
