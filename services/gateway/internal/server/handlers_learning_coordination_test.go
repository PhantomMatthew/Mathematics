package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

type coordinationMistakeRPC struct {
	mistakev1.MistakeServiceClient
	t             *testing.T
	manager       *auth.Manager
	parent, child uuid.UUID
	calls         int
}

func (c *coordinationMistakeRPC) Notebook(ctx context.Context, req *mistakev1.NotebookRequest, _ ...grpc.CallOption) (*mistakev1.NotebookResponse, error) {
	c.calls++
	familyAssertInternal(c.t, c.manager, ctx, c.child, "mistake")
	md, _ := metadata.FromOutgoingContext(ctx)
	if values := md.Get("x-family-actor-id"); len(values) != 1 || values[0] != c.parent.String() {
		c.t.Fatalf("forged/missing parent operator: %v", values)
	}
	if req.Operation != "learning.companion.create" {
		c.t.Fatalf("unexpected delegated operation %s", req.Operation)
	}
	return &mistakev1.NotebookResponse{Payload: []byte(`{"independent":false,"assistance":"reading"}`)}, nil
}

func TestCompanionDelegationUsesRealParentAndRechecksNewScope(t *testing.T) {
	manager := auth.NewManager(captureTestSecret, "mistake-app")
	parent, child := uuid.New(), uuid.New()
	token, _, _, err := manager.Issue(parent, uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	user := &familyUserRPC{allowed: true}
	mistake := &coordinationMistakeRPC{t: t, manager: manager, parent: parent, child: child}
	s := &Server{up: &upstream.Clients{User: user, Mistake: mistake}, authMgr: manager, mux: http.NewServeMux()}
	s.registerLearningCoordinationRoutes()
	body := `{"id":"` + uuid.NewString() + `","answer":"A","assistance":"reading","learner_participated":true}`
	for i := range 2 {
		req := httptest.NewRequest(http.MethodPost, "/family/children/"+child.String()+"/companion-works", strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("X-Family-Actor-Id", uuid.NewString())
		req = req.WithContext(metadata.NewOutgoingContext(req.Context(), metadata.Pairs("authorization", "Bearer "+token,
			"x-family-actor-id", uuid.NewString())))
		rec := httptest.NewRecorder()
		s.Handler().ServeHTTP(rec, req)
		want := http.StatusOK
		if i == 1 {
			want = http.StatusForbidden
		}
		if rec.Code != want || rec.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("companion request: %d %s", rec.Code, rec.Body)
		}
		user.allowed = false
	}
	if mistake.calls != 1 || user.begins != 2 {
		t.Fatal("companion call reused an expired authorization")
	}
}

type contentGatewayRPC struct {
	knowledgev1.KnowledgeServiceClient
	operation string
	body      map[string]any
	calls     int
	failErr   error
}

type learnerAuthGatewayRPC struct {
	userv1.UserServiceClient
	operation string
}

func (c *learnerAuthGatewayRPC) LearnerAuth(_ context.Context, req *userv1.FamilyRequest, _ ...grpc.CallOption) (*userv1.FamilyResponse, error) {
	c.operation = req.Operation
	return &userv1.FamilyResponse{Payload: []byte(`{"access_token":"test-access-token","user":{"nickname":"Learner"}}`)}, nil
}

func TestLearnerLoginIsPublicAndDoesNotCacheCredentials(t *testing.T) {
	user := &learnerAuthGatewayRPC{}
	s := &Server{up: &upstream.Clients{User: user}, mux: http.NewServeMux()}
	s.registerLearningCoordinationRoutes()
	req := httptest.NewRequest(http.MethodPost, "/auth/learner/login", strings.NewReader(
		`{"username":"test-learner","password":"not-a-real-password","device_id":"`+uuid.NewString()+`"}`))
	rec := httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || user.operation != "login" || rec.Header().Get("Cache-Control") != "no-store" ||
		strings.Contains(rec.Body.String(), "not-a-real-password") || !strings.Contains(rec.Body.String(), `"access_token"`) {
		t.Fatalf("learner login adapter: %d %s", rec.Code, rec.Body)
	}
}

func (c *contentGatewayRPC) Content(_ context.Context, req *knowledgev1.ContentRequest, _ ...grpc.CallOption) (*knowledgev1.ContentResponse, error) {
	c.operation, c.calls = req.Operation, c.calls+1
	_ = json.Unmarshal(req.Payload, &c.body)
	if c.failErr != nil {
		return nil, c.failErr
	}
	return &knowledgev1.ContentResponse{Payload: []byte(`{"items":[],"can_review":false}`)}, nil
}

func TestRemediationOnlyLoadsPublishedLessonsAndPreservesPersonalMaterialOnFailure(t *testing.T) {
	manager := auth.NewManager(captureTestSecret, "mistake-app")
	token, _, _, err := manager.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	knowledge := &contentGatewayRPC{}
	s := &Server{up: &upstream.Clients{Knowledge: knowledge}, authMgr: manager}
	req := httptest.NewRequest(http.MethodGet, "/mistakes/"+uuid.NewString()+"/remediation", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	for _, unavailable := range []bool{false, true} {
		if unavailable {
			knowledge.failErr = status.Error(codes.Unavailable, "content unavailable")
		}
		knowledge.calls = 0
		response := &mistakev1.NotebookResponse{Payload: []byte(`{"knowledge_points":[{"id":12,"materials":[{"id":"personal"}],"prerequisites":[{"id":12,"materials":[]}]}]}`)}
		s.remediationReviewedContent(req, response)
		var root struct {
			Points []struct {
				Status    string            `json:"reviewed_lessons_status"`
				Materials []json.RawMessage `json:"materials"`
			} `json:"knowledge_points"`
		}
		if json.Unmarshal(response.Payload, &root) != nil || len(root.Points) != 1 || len(root.Points[0].Materials) != 1 ||
			knowledge.calls != 1 || knowledge.body["scope"] != "published" {
			t.Fatalf("private drafts requested, repeated KP refetched or personal material lost: %s", response.Payload)
		}
		want := "available"
		if unavailable {
			want = "unavailable"
		}
		if root.Points[0].Status != want {
			t.Fatalf("content availability hidden: %s", response.Payload)
		}
	}
}

func TestContentGatewayAuthenticatesAndProtectsPathAndNumericQueries(t *testing.T) {
	manager := auth.NewManager(captureTestSecret, "mistake-app")
	token, _, _, err := manager.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	knowledge := &contentGatewayRPC{}
	s := &Server{up: &upstream.Clients{Knowledge: knowledge}, authMgr: manager, mux: http.NewServeMux()}
	s.registerLearningCoordinationRoutes()
	id := uuid.NewString()
	for _, test := range []struct {
		method, path, body string
		auth               bool
		want               int
	}{
		{http.MethodGet, "/knowledge/content?scope=mine", "", false, http.StatusUnauthorized},
		{http.MethodGet, "/knowledge/content?kp_id=12&kp_id=13", "", true, http.StatusBadRequest},
		{http.MethodGet, "/knowledge/coverage?curriculum_id=12&stage=primary", "", true, http.StatusOK},
		{http.MethodPost, "/knowledge/content/" + id + "/review", `{"id":"` + uuid.NewString() + `","base_revision":2,"decision":"approve","comment":"Reviewed"}`, true, http.StatusOK},
	} {
		req := httptest.NewRequest(test.method, test.path, strings.NewReader(test.body))
		if test.auth {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		rec := httptest.NewRecorder()
		s.Handler().ServeHTTP(rec, req)
		if rec.Code != test.want {
			t.Fatalf("%s returned %d %s", test.path, rec.Code, rec.Body)
		}
		if strings.Contains(test.path, "coverage") && knowledge.body["curriculum_id"] != float64(12) {
			t.Fatal("numeric query reached service as text")
		}
	}
	if knowledge.calls != 2 || knowledge.operation != "content.review" || knowledge.body["id"] != id {
		t.Fatal("unauthorized/ambiguous request reached content service or body overrode path")
	}
}
