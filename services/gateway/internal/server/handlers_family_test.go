package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

type familyUserRPC struct {
	userv1.UserServiceClient
	allowed     bool
	begins      int
	finishes    []string
	beginStatus string
	finishErr   error
}

func TestFamilyOptimisticConflictIsHTTPConflict(t *testing.T) {
	rec := httptest.NewRecorder()
	writeRPCError(rec, httptest.NewRequest(http.MethodPut, "/family/relationships/"+uuid.NewString(), nil),
		status.Error(codes.Aborted, "FAMILY_CONFLICT"))
	if rec.Code != http.StatusConflict {
		t.Fatalf("family version/request conflict became %d: %s", rec.Code, rec.Body)
	}
}

func (c *familyUserRPC) Family(_ context.Context, req *userv1.FamilyRequest, _ ...grpc.CallOption) (*userv1.FamilyResponse, error) {
	if req.Operation == "action.begin" {
		c.begins++
		if !c.allowed {
			return nil, status.Error(codes.PermissionDenied, "scope revoked")
		}
		var body struct{ ID string }
		_ = json.Unmarshal(req.Payload, &body)
		state := c.beginStatus
		if state == "" {
			state = "pending"
		}
		raw, _ := json.Marshal(familyActionTicket{ID: body.ID, Attempt: 1, Status: state})
		return &userv1.FamilyResponse{Payload: raw}, nil
	}
	if req.Operation == "action.finish" {
		var body struct {
			Status  string
			Attempt int
		}
		_ = json.Unmarshal(req.Payload, &body)
		if body.Attempt != 1 {
			return nil, status.Error(codes.InvalidArgument, "missing attempt")
		}
		c.finishes = append(c.finishes, body.Status)
		if c.finishErr != nil {
			return nil, c.finishErr
		}
	}
	return &userv1.FamilyResponse{Payload: []byte(`{"status":"ok"}`)}, nil
}

func TestFamilySuccessfulCaptureReplayReauthorizesWithoutReadingDeletedSource(t *testing.T) {
	manager := auth.NewManager(captureTestSecret, "mistake-app")
	parent, child := uuid.New(), uuid.New()
	token, _, _, err := manager.Issue(parent, uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	user := &familyUserRPC{allowed: true, beginStatus: "succeeded"}
	mistake := &familyMistakeRPC{t: t, manager: manager, parent: parent, child: child}
	s := &Server{up: &upstream.Clients{User: user, Mistake: mistake}, authMgr: manager, mux: http.NewServeMux()}
	s.registerFamilyRoutes()
	body := `{"id":"` + uuid.NewString() + `","source_mistake_id":"` + uuid.NewString() + `"}`
	for i := range 2 {
		req := httptest.NewRequest(http.MethodPost, "/family/children/"+child.String()+"/mistakes", strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		s.Handler().ServeHTTP(rec, req)
		want := http.StatusOK
		if i == 1 {
			want = http.StatusForbidden
		}
		if rec.Code != want || mistake.pushes != 0 {
			t.Fatalf("replayed capture: %d %s", rec.Code, rec.Body)
		}
		user.allowed = false
	}
}

func TestFamilyAuditAcknowledgmentFailureDoesNotClaimSuccess(t *testing.T) {
	manager := auth.NewManager(captureTestSecret, "mistake-app")
	parent, child := uuid.New(), uuid.New()
	token, _, _, err := manager.Issue(parent, uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	user := &familyUserRPC{allowed: true, finishErr: status.Error(codes.Unavailable, "audit unavailable")}
	mistake := &familyMistakeRPC{t: t, manager: manager, parent: parent, child: child, source: &mistakev1.Mistake{Id: uuid.NewString()}}
	s := &Server{up: &upstream.Clients{User: user, Mistake: mistake}, authMgr: manager, mux: http.NewServeMux()}
	s.registerFamilyRoutes()
	body := `{"id":"` + uuid.NewString() + `","subject_id":1,"content":{"stem_text":"Record this question"}}`
	for i := range 2 {
		req := httptest.NewRequest(http.MethodPost, "/family/children/"+child.String()+"/mistakes", strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		s.Handler().ServeHTTP(rec, req)
		want := http.StatusServiceUnavailable
		if i == 1 {
			want = http.StatusOK
		}
		if rec.Code != want {
			t.Fatalf("audit retry: %d %s", rec.Code, rec.Body)
		}
		if i == 0 && !strings.Contains(rec.Body.String(), "FAMILY_AUDIT_PENDING") {
			t.Fatal("write uncertainty was hidden")
		}
		user.finishErr = nil
	}
	if mistake.pushes != 2 {
		t.Fatal("same mutation was not safely replayed")
	}
}

type familyMistakeRPC struct {
	mistakev1.MistakeServiceClient
	t               *testing.T
	manager         *auth.Manager
	parent, child   uuid.UUID
	source          *mistakev1.Mistake
	pushes, reports int
	payload         []byte
}

func familyAssertInternal(t *testing.T, manager *auth.Manager, ctx context.Context, child uuid.UUID, audience string) {
	t.Helper()
	md, _ := metadata.FromOutgoingContext(ctx)
	values := md.Get("authorization")
	if len(values) != 1 {
		t.Fatalf("delegation retained parent authorization: %v", values)
	}
	claims, err := manager.ParseServer(strings.TrimPrefix(values[0], "Bearer "))
	if err != nil || claims.UserID != child || claims.Type != auth.TokenInternal || claims.Aud != audience {
		t.Fatalf("invalid scoped child context: %+v %v", claims, err)
	}
}

func (c *familyMistakeRPC) Notebook(ctx context.Context, req *mistakev1.NotebookRequest, _ ...grpc.CallOption) (*mistakev1.NotebookResponse, error) {
	familyAssertInternal(c.t, c.manager, ctx, c.child, "mistake")
	c.reports++
	if req.Operation != "study.report" {
		c.t.Fatalf("unexpected delegated operation: %s", req.Operation)
	}
	return &mistakev1.NotebookResponse{Payload: []byte(`{"attempts":0,"mastery_evidence":"self_reported"}`)}, nil
}

func (c *familyMistakeRPC) GetMistake(ctx context.Context, req *mistakev1.GetMistakeRequest, _ ...grpc.CallOption) (*mistakev1.Mistake, error) {
	md, _ := metadata.FromOutgoingContext(ctx)
	claims, err := c.manager.ParseServer(strings.TrimPrefix(md.Get("authorization")[0], "Bearer "))
	if err != nil {
		c.t.Fatal(err)
	}
	if req.Id == c.source.Id {
		if claims.UserID != c.parent || claims.Type != auth.TokenAccess {
			c.t.Fatal("parent source was not read as the parent")
		}
		return c.source, nil
	}
	familyAssertInternal(c.t, c.manager, ctx, c.child, "mistake")
	return &mistakev1.Mistake{Id: req.Id, Source: "PARENT_ASSISTED"}, nil
}

func (c *familyMistakeRPC) SyncPush(ctx context.Context, req *mistakev1.SyncPushRequest, _ ...grpc.CallOption) (*mistakev1.SyncPushResponse, error) {
	familyAssertInternal(c.t, c.manager, ctx, c.child, "mistake")
	c.pushes++
	if len(req.Mutations) != 1 || req.Mutations[0].Op != "create" {
		c.t.Fatal("family capture attempted a non-create mutation")
	}
	c.payload = append([]byte(nil), req.Mutations[0].Payload...)
	result := "applied"
	if c.pushes > 1 {
		result = "duplicate"
	}
	return &mistakev1.SyncPushResponse{Results: []*mistakev1.MutationResult{{Status: result}}}, nil
}

type familyStatsRPC struct {
	statsv1.StatsServiceClient
	t       *testing.T
	manager *auth.Manager
	child   uuid.UUID
	calls   int
}

func (c *familyStatsRPC) GetOverview(ctx context.Context, _ *statsv1.GetOverviewRequest, _ ...grpc.CallOption) (*statsv1.Overview, error) {
	familyAssertInternal(c.t, c.manager, ctx, c.child, "stats")
	c.calls++
	return &statsv1.Overview{TotalMistakes: 3}, nil
}

func TestFamilyDelegationRechecksGrantsAndDoesNotRetainParentToken(t *testing.T) {
	manager := auth.NewManager(captureTestSecret, "mistake-app")
	parent, child := uuid.New(), uuid.New()
	token, _, _, err := manager.Issue(parent, uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	user := &familyUserRPC{allowed: true}
	mistake := &familyMistakeRPC{t: t, manager: manager, parent: parent, child: child}
	stats := &familyStatsRPC{t: t, manager: manager, child: child}
	s := &Server{up: &upstream.Clients{User: user, Mistake: mistake, Stats: stats}, authMgr: manager, mux: http.NewServeMux()}
	s.registerFamilyRoutes()
	for i := range 2 {
		req := httptest.NewRequest(http.MethodGet, "/family/children/"+child.String()+"/summary", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("X-User-Id", uuid.NewString())
		req = req.WithContext(metadata.NewOutgoingContext(req.Context(), metadata.Pairs("authorization", "Bearer "+token)))
		rec := httptest.NewRecorder()
		s.Handler().ServeHTTP(rec, req)
		if i == 0 {
			if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"total_mistakes":3`) || rec.Header().Get("Cache-Control") != "no-store" {
				t.Fatalf("summary: %d %s", rec.Code, rec.Body)
			}
			user.allowed = false
		} else if rec.Code != http.StatusForbidden {
			t.Fatalf("revoked grant accepted: %d %s", rec.Code, rec.Body)
		}
	}
	if user.begins != 2 || stats.calls != 1 || mistake.reports != 1 {
		t.Fatal("revocation was cached or unauthorized child service was called")
	}
}

func TestFamilyCaptureCopiesOwnedImagesAndNeverCopiesIndependentEvidence(t *testing.T) {
	manager := auth.NewManager(captureTestSecret, "mistake-app")
	parent, child := uuid.New(), uuid.New()
	token, _, _, err := manager.Issue(parent, uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	store := &uploads.Store{Dir: t.TempDir(), PublicBase: "http://localhost:9080"}
	parentKey := parent.String() + "/2026-10/paper.png"
	image := []byte("parent-owned image bytes")
	if err := store.Write(parent.String(), parentKey, bytes.NewReader(image), int64(len(image))); err != nil {
		t.Fatal(err)
	}
	user := &familyUserRPC{allowed: true}
	mistake := &familyMistakeRPC{t: t, manager: manager, parent: parent, child: child,
		source: &mistakev1.Mistake{Id: uuid.NewString(), SubjectId: 1, Mastery: commonv1.MasteryStatus_MASTERED,
			Content: &commonv1.ProblemContent{StemText: "Question", Images: []string{parentKey}, MyAnswer: "parent's private answer",
				NoteImages: []string{parent.String() + "/2026-10/private-note.png"}}}}
	s := &Server{up: &upstream.Clients{User: user, Mistake: mistake}, authMgr: manager, mux: http.NewServeMux(), uploads: store}
	s.registerFamilyRoutes()
	id := uuid.NewString()
	for range 2 {
		req := httptest.NewRequest(http.MethodPost, "/family/children/"+child.String()+"/mistakes",
			strings.NewReader(`{"id":"`+id+`","source_mistake_id":"`+mistake.source.Id+`"}`))
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		s.Handler().ServeHTTP(rec, req)
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"independent":false`) {
			t.Fatalf("assisted capture: %d %s", rec.Code, rec.Body)
		}
	}
	var saved struct {
		Source  string `json:"source"`
		Mastery string `json:"mastery"`
		Content struct {
			Images     []string `json:"images"`
			MyAnswer   string   `json:"my_answer"`
			NoteImages []string `json:"note_images"`
		} `json:"content"`
	}
	if err := json.Unmarshal(mistake.payload, &saved); err != nil {
		t.Fatal(err)
	}
	if saved.Source != "PARENT_ASSISTED" || saved.Mastery != "" || saved.Content.MyAnswer != "" || len(saved.Content.NoteImages) != 0 ||
		len(saved.Content.Images) != 1 || !strings.HasPrefix(saved.Content.Images[0], child.String()+"/family/") {
		t.Fatalf("wrong provenance or copied private evidence: %s", mistake.payload)
	}
	childImage, _, err := store.Read(child.String(), saved.Content.Images[0])
	if err != nil || !bytes.Equal(childImage, image) || mistake.source.Content.Images[0] != parentKey {
		t.Fatalf("image bytes/original source not preserved: %q %v", childImage, err)
	}
	emptyKey := parent.String() + "/2026-10/empty.png"
	if err := store.Write(parent.String(), emptyKey, bytes.NewReader(nil), 0); err != nil {
		t.Fatal(err)
	}
	for _, invalidImage := range []string{uuid.NewString() + "/2026-10/foreign.png", "https://example.invalid/private.png", emptyKey} {
		req := httptest.NewRequest(http.MethodPost, "/family/children/"+child.String()+"/mistakes",
			strings.NewReader(`{"id":"`+uuid.NewString()+`","subject_id":1,"content":{"stem_text":"X","images":["`+invalidImage+`"]}}`))
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		s.Handler().ServeHTTP(rec, req)
		if rec.Code != http.StatusBadRequest || mistake.pushes != 2 || user.finishes[len(user.finishes)-1] != "failed" {
			t.Fatalf("foreign/external/empty image or failed audit accepted: %d %s", rec.Code, rec.Body)
		}
	}
}
