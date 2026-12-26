package server

import (
	"context"
	"strings"
	"testing"

	"github.com/google/uuid"
	llmgatewayv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"google.golang.org/grpc"
	"google.golang.org/grpc/metadata"
)

type learningModelRPC struct {
	llmgatewayv1.LLMGatewayServiceClient
	md metadata.MD
}

func (c *learningModelRPC) Chat(ctx context.Context, _ *llmgatewayv1.ChatRequest, _ ...grpc.CallOption) (*llmgatewayv1.ChatResponse, error) {
	c.md, _ = metadata.FromOutgoingContext(ctx)
	return &llmgatewayv1.ChatResponse{Content: "{}"}, nil
}

func (c *learningModelRPC) ListRoutes(ctx context.Context, _ *llmgatewayv1.ListRoutesRequest, _ ...grpc.CallOption) (*llmgatewayv1.ListRoutesResponse, error) {
	c.md, _ = metadata.FromOutgoingContext(ctx)
	return &llmgatewayv1.ListRoutesResponse{}, nil
}

func TestLearningModelUsesOwnerScopedInternalCredentials(t *testing.T) {
	manager := auth.NewManager(strings.Repeat("test-only-key-", 4), "mistake-app")
	rpc := &learningModelRPC{}
	client := &learningModelClient{LLMGatewayServiceClient: rpc, auth: manager}
	owner := uuid.New()
	ctx := sessionTestContext(owner, uuid.New())
	ctx = metadata.NewOutgoingContext(ctx, metadata.Pairs("authorization", "Bearer stale-access-token", "x-user-id", uuid.NewString()))
	calls := map[string]func() error{
		"Chat":       func() error { _, err := client.Chat(ctx, &llmgatewayv1.ChatRequest{}); return err },
		"ListRoutes": func() error { _, err := client.ListRoutes(ctx, &llmgatewayv1.ListRoutesRequest{}); return err },
	}
	for name, call := range calls {
		t.Run(name, func(t *testing.T) {
			rpc.md = nil
			if err := call(); err != nil {
				t.Fatal(err)
			}
			tokens := rpc.md.Get("authorization")
			if len(tokens) != 1 || len(rpc.md.Get("x-user-id")) != 0 {
				t.Fatal("end-user credentials were forwarded alongside internal authentication")
			}
			claims, err := manager.ParseServer(strings.TrimPrefix(tokens[0], "Bearer "))
			if err != nil || claims.Type != auth.TokenInternal || claims.Aud != "llmgateway" || claims.UserID != owner {
				t.Fatalf("model call lacks authorized owner/service scope: %v", err)
			}
		})
	}
}
