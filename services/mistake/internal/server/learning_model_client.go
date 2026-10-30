package server

import (
	"context"
	"io"

	llmgatewayv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"google.golang.org/grpc"
	"google.golang.org/grpc/metadata"
)

type learningModelClient struct {
	llmgatewayv1.LLMGatewayServiceClient
	auth *auth.Manager
}

func NewLearningModelClient(address string, manager *auth.Manager) (llmgatewayv1.LLMGatewayServiceClient, io.Closer, error) {
	conn, err := grpcx.Dial(address)
	if err != nil {
		return nil, nil, err
	}
	return &learningModelClient{LLMGatewayServiceClient: llmgatewayv1.NewLLMGatewayServiceClient(conn), auth: manager}, conn, nil
}

func (c *learningModelClient) Chat(ctx context.Context, req *llmgatewayv1.ChatRequest, opts ...grpc.CallOption) (*llmgatewayv1.ChatResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	md, _ := metadata.FromOutgoingContext(ctx)
	md = md.Copy()
	md.Delete("authorization")
	md.Delete("x-user-id")
	ctx = metadata.NewOutgoingContext(ctx, md)
	ctx = c.auth.AppendInternalCall(ctx, "mistake-svc", "llmgateway", uid)
	return c.LLMGatewayServiceClient.Chat(ctx, req, opts...)
}
