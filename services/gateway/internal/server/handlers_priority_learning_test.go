package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc"
)

type priorityRPCClient struct {
	mistakev1.MistakeServiceClient
	request *mistakev1.NotebookRequest
}

type checkPipelineRPC struct {
	mistakev1.MistakeServiceClient
	id, mistakeID, setID string
	attached             bool
	forged               bool
}

func (c *checkPipelineRPC) Notebook(_ context.Context, req *mistakev1.NotebookRequest, _ ...grpc.CallOption) (*mistakev1.NotebookResponse, error) {
	var body map[string]string
	_ = json.Unmarshal(req.Payload, &body)
	if body["generation_set_id"] == "forged" {
		c.forged = true
	}
	if body["generation_set_id"] == c.setID {
		c.attached = true
	}
	result := map[string]string{"id": c.id, "mistake_id": c.mistakeID, "status": "generating"}
	if c.attached {
		result["generation_set_id"] = c.setID
	}
	raw, _ := json.Marshal(result)
	return &mistakev1.NotebookResponse{Payload: raw}, nil
}

type checkGenerationRPC struct {
	practicev1.PracticeServiceClient
	request *practicev1.CreatePracticeSetRequest
	calls   int
	setID   string
}

func (c *checkGenerationRPC) CreatePracticeSet(_ context.Context, req *practicev1.CreatePracticeSetRequest, _ ...grpc.CallOption) (*practicev1.CreatePracticeSetResponse, error) {
	c.request, c.calls = req, c.calls+1
	return &practicev1.CreatePracticeSetResponse{SetId: c.setID}, nil
}

func TestPriorityCheckStartsKeyedGenerationWithoutOpeningPractice(t *testing.T) {
	id, mistakeID, setID := uuid.NewString(), uuid.NewString(), uuid.NewString()
	notebook := &checkPipelineRPC{id: id, mistakeID: mistakeID, setID: setID}
	practice := &checkGenerationRPC{setID: setID}
	mgr := auth.NewManager(captureTestSecret, "mistake-app")
	token, _, _, err := mgr.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	s := &Server{up: &upstream.Clients{Mistake: notebook, Practice: practice}, authMgr: mgr, mux: http.NewServeMux()}
	s.registerPriorityLearningRoutes()
	for range 2 {
		req := httptest.NewRequest(http.MethodPost, "/learning/checks",
			strings.NewReader(`{"id":"`+id+`","mistake_id":"`+mistakeID+`","kind":"transfer","generation_set_id":"forged"}`))
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		s.Handler().ServeHTTP(rec, req)
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), setID) {
			t.Fatalf("prepare check: %d %s", rec.Code, rec.Body)
		}
	}
	if notebook.forged || !notebook.attached || practice.calls != 1 || practice.request.GetCheckRequestId() != id ||
		practice.request.PerMistake != 1 || practice.request.MistakeIds[0] != mistakeID {
		t.Fatalf("generation not isolated/idempotent: %+v %+v", notebook, practice)
	}
}

func (c *priorityRPCClient) Notebook(_ context.Context, req *mistakev1.NotebookRequest, _ ...grpc.CallOption) (*mistakev1.NotebookResponse, error) {
	c.request = req
	return &mistakev1.NotebookResponse{Payload: []byte(`{"ok":true}`)}, nil
}

func TestPriorityRoutesPreserveMutationIDsAndUsePathOwnership(t *testing.T) {
	mgr := auth.NewManager(captureTestSecret, "mistake-app")
	token, _, _, err := mgr.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	rpc := &priorityRPCClient{}
	s := &Server{up: &upstream.Clients{Mistake: rpc}, authMgr: mgr, mux: http.NewServeMux()}
	s.registerPriorityLearningRoutes()
	pathID, mutationID := uuid.NewString(), uuid.NewString()
	for _, tt := range []struct {
		method, path, body, operation string
	}{
		{"POST", "/learning/papers", `{"id":"` + mutationID + `","name":"Paper"}`, "paper.create"},
		{"POST", "/learning/works/" + pathID + "/feedback",
			`{"id":"forged","feedback_id":"` + mutationID + `"}`, "work.feedback"},
		{"POST", "/learning/checks/" + pathID + "/submit",
			`{"id":"forged","submission_id":"` + mutationID + `","answer":"A"}`, "evidence.check.submit"},
		{"GET", "/mistakes/" + pathID + "/remediation", "", "evidence.remediation"},
	} {
		req := httptest.NewRequest(tt.method, tt.path, strings.NewReader(tt.body))
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		s.Handler().ServeHTTP(rec, req)
		if rec.Code != http.StatusOK || rpc.request == nil || rpc.request.Operation != tt.operation {
			t.Fatalf("%s: %d %s", tt.path, rec.Code, rec.Body)
		}
		var payload map[string]any
		_ = json.Unmarshal(rpc.request.Payload, &payload)
		if tt.operation == "paper.create" {
			if payload["id"] != mutationID {
				t.Fatal("create idempotence UUID changed")
			}
		} else if payload["id"] != pathID {
			t.Fatalf("path identity overridden: %s", rpc.request.Payload)
		}
		if tt.operation == "evidence.check.submit" && payload["submission_id"] != mutationID {
			t.Fatal("submission retry UUID changed")
		}
	}
}
