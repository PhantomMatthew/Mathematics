package server

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/google/uuid"
	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

type revokedSessionRPC struct {
	userv1.UserServiceClient
	authorization string
	calls         int
}

func (c *revokedSessionRPC) Family(ctx context.Context, req *userv1.FamilyRequest, _ ...grpc.CallOption) (*userv1.FamilyResponse, error) {
	c.calls++
	md, _ := metadata.FromOutgoingContext(ctx)
	if req.Operation != "session.check" || string(req.Payload) != "{}" ||
		len(md.Get("authorization")) != 1 || md.Get("authorization")[0] != c.authorization {
		return nil, status.Error(codes.Internal, "original credentials not forwarded")
	}
	return nil, status.Error(codes.Unauthenticated, "session revoked")
}

func TestGatewayRecoveryGuardIncludesRawJWT(t *testing.T) {
	manager := auth.NewManager("session-test-only", "session-test")
	token, _, _, err := manager.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	for _, header := range []string{"Bearer " + token, token} {
		rpc := &revokedSessionRPC{authorization: header}
		s := &Server{sessionChecks: true, up: &upstream.Clients{User: rpc}}
		reached := false
		handler := s.sessionMiddleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			reached = true
			md, _ := metadata.FromOutgoingContext(upstream.Context(r))
			ctx := metadata.NewIncomingContext(r.Context(), md)
			_, err := auth.UnaryInterceptor(manager, false, "mistake")(ctx, nil,
				&grpc.UnaryServerInfo{FullMethod: "/mistake.v1.MistakeService/GetMistake"},
				func(context.Context, any) (any, error) { return nil, nil })
			if err != nil {
				writeRPCError(w, r, err)
				return
			}
			w.WriteHeader(http.StatusNoContent)
		}))
		request := httptest.NewRequest("GET", "/mistakes/owned-id", nil)
		request.Header.Set("Authorization", header)
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, request)
		if response.Code != http.StatusUnauthorized || reached || rpc.calls != 1 {
			t.Fatalf("revocation bypass: HTTP=%d reached=%v checks=%d", response.Code, reached, rpc.calls)
		}
	}
}

type sessionGatewayRPC struct {
	userv1.UserServiceClient
	calls int
	err   error
	valid bool
}

func (c *sessionGatewayRPC) Family(ctx context.Context, req *userv1.FamilyRequest, _ ...grpc.CallOption) (*userv1.FamilyResponse, error) {
	c.calls++
	md, _ := metadata.FromOutgoingContext(ctx)
	if req.Operation != "session.check" || string(req.Payload) != "{}" || len(md.Get("authorization")) != 1 || md.Get("authorization")[0] != "Bearer original-access" {
		return nil, status.Error(codes.Internal, "wrong session scope or credentials")
	}
	if c.err != nil {
		return nil, c.err
	}
	body := `{"valid":false}`
	if c.valid {
		body = `{"valid":true}`
	}
	return &userv1.FamilyResponse{Payload: []byte(body)}, nil
}

func TestGatewayRecoverySessionGuardBeforeProtectedHandlers(t *testing.T) {
	for _, test := range []struct {
		name  string
		err   error
		valid bool
		want  int
	}{
		{"revoked", status.Error(codes.Unauthenticated, "revoked"), false, 401},
		{"unavailable", status.Error(codes.Unavailable, "offline"), false, 503},
		{"invalid acknowledgement", nil, false, 503},
		{"live", nil, true, 204},
	} {
		t.Run(test.name, func(t *testing.T) {
			rpc := &sessionGatewayRPC{err: test.err, valid: test.valid}
			s := &Server{sessionChecks: true, up: &upstream.Clients{User: rpc}}
			reached := false
			handler := s.sessionMiddleware(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { reached = true; w.WriteHeader(204) }))
			req := httptest.NewRequest("GET", "/learning/tutor/sessions", nil)
			req.Header.Set("Authorization", "Bearer original-access")
			rec := httptest.NewRecorder()
			handler.ServeHTTP(rec, req)
			if rec.Code != test.want || reached != test.valid || rpc.calls != 1 {
				t.Fatalf("guard: status=%d reached=%v calls=%d", rec.Code, reached, rpc.calls)
			}
			req = httptest.NewRequest("POST", "/auth/learner/recovery", nil)
			req.Header.Set("Authorization", "Bearer original-access")
			handler.ServeHTTP(httptest.NewRecorder(), req)
			if rpc.calls != 1 {
				t.Fatal("public recovery was blocked by the lost session")
			}
		})
	}
}
