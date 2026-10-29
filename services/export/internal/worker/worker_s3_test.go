package worker

// storeArtifact 单测：local 落盘（现状）与 s3 上传路径。
// s3 用 httptest 伪 MinIO（PUT Object 返回 200 + ETag），不连真实 S3。

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/google/uuid"

	"github.com/phantommatthew/mathematics/pkg/storage"
)

func TestStoreArtifactLocal(t *testing.T) {
	outDir := t.TempDir()
	w := New(nil, nil, outDir, "")
	jobID := uuid.New()
	claimToken := uuid.New()

	url, err := w.storeArtifact(context.Background(), jobID, claimToken, []byte("%PDF-fake"), ".pdf")
	if err != nil {
		t.Fatalf("storeArtifact: %v", err)
	}
	if url != filepath.Join(outDir, jobID.String()+"-"+claimToken.String()+".pdf") {
		t.Fatalf("local download_url 应为本地路径, got %s", url)
	}
	raw, err := os.ReadFile(url)
	if err != nil || string(raw) != "%PDF-fake" {
		t.Fatalf("产物未落盘: %v", err)
	}
	retryURL, err := w.storeArtifact(context.Background(), jobID, uuid.New(), []byte("retry"), ".pdf")
	if err != nil || retryURL == url {
		t.Fatalf("retry must have an isolated artifact: %v", err)
	}
	raw, err = os.ReadFile(url)
	if err != nil || string(raw) != "%PDF-fake" {
		t.Fatal("another claim overwrote the original artifact")
	}
}

func TestStoreArtifactS3(t *testing.T) {
	var gotPath, gotBody, gotContentType string
	fake := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		gotContentType = r.Header.Get("Content-Type")
		b, _ := io.ReadAll(r.Body)
		gotBody = string(b)
		w.Header().Set("ETag", `"d41d8cd98f00b204e9800998ecf8427e"`)
		w.WriteHeader(http.StatusOK)
	}))
	defer fake.Close()

	s3, err := storage.New(strings.TrimPrefix(fake.URL, "http://"), "test-ak", "test-sk", "mistakes-dev", false)
	if err != nil {
		t.Fatalf("storage.New: %v", err)
	}
	w := New(nil, nil, t.TempDir(), "", WithS3(s3))
	jobID := uuid.New()
	claimToken := uuid.New()

	url, err := w.storeArtifact(context.Background(), jobID, claimToken, []byte("%PDF-fake"), ".pdf")
	if err != nil {
		t.Fatalf("storeArtifact: %v", err)
	}
	// Each claim owns its artifact key, including retries of the same job.
	wantKey := "exports/" + jobID.String() + "-" + claimToken.String() + ".pdf"
	if url != "s3://mistakes-dev/"+wantKey {
		t.Fatalf("s3 download_url = %q, want s3://mistakes-dev/%s", url, wantKey)
	}
	if gotPath != "/mistakes-dev/"+wantKey {
		t.Fatalf("PUT path = %q, want /mistakes-dev/%s", gotPath, wantKey)
	}
	// minio-go 用 aws-chunked 流式签名编码 body（真实 MinIO 会解码），此处断言载荷在其中
	if !strings.Contains(gotBody, "%PDF-fake") {
		t.Fatalf("PUT body 应含产物内容, got %q", gotBody)
	}
	if gotContentType != "application/pdf" {
		t.Fatalf("Content-Type = %q, want application/pdf", gotContentType)
	}

	// html 降级产物：text/html
	if _, err := w.storeArtifact(context.Background(), jobID, claimToken, []byte("<html/>"), ".html"); err != nil {
		t.Fatalf("storeArtifact html: %v", err)
	}
	if gotContentType != "text/html; charset=utf-8" {
		t.Fatalf("html Content-Type = %q", gotContentType)
	}
}
