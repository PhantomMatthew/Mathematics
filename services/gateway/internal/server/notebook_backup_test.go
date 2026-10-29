package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/google/uuid"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc"
)

type backupRPCClient struct {
	mistakev1.MistakeServiceClient
	manifest []byte
	restored []byte
	calls    int
}

func (c *backupRPCClient) Notebook(_ context.Context, req *mistakev1.NotebookRequest, _ ...grpc.CallOption) (*mistakev1.NotebookResponse, error) {
	c.calls++
	if req.Operation == "backup.export" {
		return &mistakev1.NotebookResponse{Payload: c.manifest}, nil
	}
	c.restored = append([]byte(nil), req.Payload...)
	return &mistakev1.NotebookResponse{Payload: []byte(`{"restored":true}`)}, nil
}

func TestNotebookImageBackupHTTPRoundtrip(t *testing.T) {
	uid := uuid.NewString()
	key := uid + "/2026-10/photo.png"
	store := &uploads.Store{Dir: t.TempDir(), PublicBase: "http://localhost:9080"}
	if err := store.Write(uid, key, bytes.NewReader([]byte("original image")), 14); err != nil {
		t.Fatal(err)
	}
	manifest, _ := json.Marshal(map[string]any{
		"format_version": 1,
		"mistakes":       []any{map[string]any{"content": map[string]any{"images": []string{key}}}},
	})
	rpc := &backupRPCClient{manifest: manifest}
	s := &Server{up: &upstream.Clients{Mistake: rpc}, uploads: store, devMode: true}
	get := httptest.NewRequest(http.MethodGet, "/backups/notebook", nil)
	get.Header.Set("X-User-Id", uid)
	rec := httptest.NewRecorder()
	s.handleNotebookBackupExport(rec, get)
	if rec.Code != http.StatusOK || !bytes.Contains(rec.Body.Bytes(), []byte(`"sha256"`)) {
		t.Fatalf("export: %d %s", rec.Code, rec.Body)
	}
	packed := append([]byte(nil), rec.Body.Bytes()...)
	if err := os.Remove(filepath.Join(store.Dir, filepath.FromSlash(key))); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		post := httptest.NewRequest(http.MethodPost, "/backups/notebook/restore", bytes.NewReader(packed))
		post.Header.Set("X-User-Id", uid)
		rec = httptest.NewRecorder()
		s.handleNotebookBackupRestore(rec, post)
		if rec.Code != http.StatusOK {
			t.Fatalf("restore: %d %s", rec.Code, rec.Body)
		}
		data, _, err := store.Read(uid, key)
		if err != nil || string(data) != "original image" || bytes.Contains(rpc.restored, []byte(`"assets"`)) || !bytes.Contains(rpc.restored, []byte(key)) {
			t.Fatalf("image/manifest not restored: %q %s %v", data, rpc.restored, err)
		}
	}
	before := rpc.calls
	post := httptest.NewRequest(http.MethodPost, "/backups/notebook/restore", bytes.NewReader(packed))
	rec = httptest.NewRecorder()
	s.handleNotebookBackupRestore(rec, post)
	if rec.Code != http.StatusUnauthorized || rpc.calls != before {
		t.Fatal("backup restore must require a verified account")
	}
	if _, err := s.backupImageKey(uid, "http://169.254.169.254/latest/meta-data/image.png"); err == nil {
		t.Fatal("external image references must never be fetched")
	}
	if _, err := s.backupImageKey(uid, uuid.NewString()+"/2026-10/other.png"); err == nil {
		t.Fatal("foreign images must not be exported")
	}
}
