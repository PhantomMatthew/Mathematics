package server_test

// 标签 / 批量 / 搜索参数的网关契约测试（bufconn fake，无需 DB）。

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
)

// ListMistakes 把收到的过滤参数回显进 Id，便于断言参数映射。
func (f *fakeMistakeSvc) ListMistakes(_ context.Context, req *mistakev1.ListMistakesRequest) (*mistakev1.ListMistakesResponse, error) {
	echo := strings.Join([]string{
		"q=" + req.Q, "tags=" + strings.Join(req.TagIds, "|"), "arch=" + req.Archived,
		"from=" + req.CreatedFrom.AsTime().UTC().Format("2006-01-02T15:04:05Z"),
	}, ";")
	return &mistakev1.ListMistakesResponse{Items: []*mistakev1.Mistake{{Id: echo, ArchivedAt: timestamppb.Now()}}}, nil
}

func (f *fakeMistakeSvc) BatchMistakeAction(_ context.Context, req *mistakev1.BatchMistakeActionRequest) (*mistakev1.BatchMistakeActionResponse, error) {
	if req.Action == "add_tag" && req.TagId == "missing" {
		return nil, status.Error(codes.NotFound, "TAG_NOT_FOUND: 标签不存在")
	}
	if len(req.Ids) > 100 {
		return nil, status.Error(codes.ResourceExhausted, "BATCH_TOO_LARGE: 最多 100 条")
	}
	out := &mistakev1.BatchMistakeActionResponse{}
	for _, id := range req.Ids {
		switch id {
		case "nf":
			out.Results = append(out.Results, &mistakev1.BatchItemResult{Id: id, Status: "not_found"})
		case "full":
			out.Results = append(out.Results, &mistakev1.BatchItemResult{Id: id, Status: "error", Code: "TAG_LIMIT_PER_MISTAKE", Message: "满"})
		default:
			out.Results = append(out.Results, &mistakev1.BatchItemResult{Id: id, Status: "ok", Changed: true, SyncSeq: 7})
		}
	}
	return out, nil
}

func (f *fakeMistakeSvc) CreateTag(_ context.Context, req *mistakev1.CreateTagRequest) (*mistakev1.Tag, error) {
	if req.Name == "dup" {
		return nil, status.Error(codes.AlreadyExists, "TAG_NAME_DUPLICATE: 标签名已存在")
	}
	return &mistakev1.Tag{Id: "t1", Name: req.Name, Type: "custom"}, nil
}

func (f *fakeMistakeSvc) GetMistake(_ context.Context, req *mistakev1.GetMistakeRequest) (*mistakev1.Mistake, error) {
	return &mistakev1.Mistake{Id: req.Id, TagIds: []string{"t1"}}, nil
}

func TestListMistakesSearchParams(t *testing.T) {
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})
	rec := doReq(t, h, "GET", "/mistakes?q=%E5%87%BD%E6%95%B0&tag_ids=a,b&tag_ids=c&archived=include&created_from=2026-01-02T03:04:05Z", nil, syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("status=%d body=%s", rec.Code, rec.Body)
	}
	for _, want := range []string{"q=函数", "tags=a|b|c", "arch=include", "from=2026-01-02T03:04:05Z", "archived_at"} {
		if !strings.Contains(rec.Body.String(), want) {
			t.Errorf("body missing %q: %s", want, rec.Body)
		}
	}
	if rec := doReq(t, h, "GET", "/mistakes?created_to=yesterday", nil, syncHeaders); rec.Code != http.StatusBadRequest {
		t.Errorf("bad time status=%d", rec.Code)
	}
}

func TestBatchMistakesREST(t *testing.T) {
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})
	rec := doReq(t, h, "POST", "/mistakes/batch", []byte(`{"ids":["a","nf","full"],"action":"add_tag","tag_id":"t1"}`), syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("status=%d body=%s", rec.Code, rec.Body)
	}
	var resp struct {
		Results   []map[string]any `json:"results"`
		Succeeded int              `json:"succeeded"`
		Failed    int              `json:"failed"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if len(resp.Results) != 3 || resp.Succeeded != 1 || resp.Failed != 2 {
		t.Fatalf("unexpected: %s", rec.Body)
	}
	if resp.Results[2]["code"] != "TAG_LIMIT_PER_MISTAKE" {
		t.Errorf("item code: %v", resp.Results[2])
	}

	rec = doReq(t, h, "POST", "/mistakes/batch", []byte(`{"ids":["a"],"action":"add_tag","tag_id":"missing"}`), syncHeaders)
	if rec.Code != http.StatusNotFound || !strings.Contains(rec.Body.String(), "TAG_NOT_FOUND") {
		t.Errorf("missing tag: %d %s", rec.Code, rec.Body)
	}
}

func TestTagRoutesREST(t *testing.T) {
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})
	rec := doReq(t, h, "POST", "/tags", []byte(`{"name":"易错"}`), syncHeaders)
	if rec.Code != http.StatusCreated || !strings.Contains(rec.Body.String(), `"name":"易错"`) {
		t.Fatalf("create: %d %s", rec.Code, rec.Body)
	}
	rec = doReq(t, h, "POST", "/tags", []byte(`{"name":"dup"}`), syncHeaders)
	if rec.Code != http.StatusConflict || !strings.Contains(rec.Body.String(), "TAG_NAME_DUPLICATE") {
		t.Errorf("dup: %d %s", rec.Code, rec.Body)
	}
	rec = doReq(t, h, "PUT", "/mistakes/a/tags/t1", nil, syncHeaders)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"tag_ids":["t1"]`) {
		t.Errorf("attach: %d %s", rec.Code, rec.Body)
	}
	if rec = doReq(t, h, "PUT", "/mistakes/nf/tags/t1", nil, syncHeaders); rec.Code != http.StatusNotFound {
		t.Errorf("attach foreign: %d", rec.Code)
	}
	if rec = doReq(t, h, "PUT", "/mistakes/full/tags/t1", nil, syncHeaders); rec.Code != http.StatusConflict {
		t.Errorf("attach full: %d %s", rec.Code, rec.Body)
	}
}
