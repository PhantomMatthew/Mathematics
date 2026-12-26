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

// internalContext 去掉用户自己的凭证，换成面向 llmgateway 的服务间令牌。
// llm-gateway 的所有方法都要求该令牌，新增调用的方法必须在此类型上包一层。
func (c *learningModelClient) internalContext(ctx context.Context) (context.Context, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	md, _ := metadata.FromOutgoingContext(ctx)
	md = md.Copy()
	md.Delete("authorization")
	md.Delete("x-user-id")
	ctx = metadata.NewOutgoingContext(ctx, md)
	return c.auth.AppendInternalCall(ctx, "mistake-svc", "llmgateway", uid), nil
}

func (c *learningModelClient) Chat(ctx context.Context, req *llmgatewayv1.ChatRequest, opts ...grpc.CallOption) (*llmgatewayv1.ChatResponse, error) {
	ctx, err := c.internalContext(ctx)
	if err != nil {
		return nil, err
	}
	return c.LLMGatewayServiceClient.Chat(ctx, req, opts...)
}

func (c *learningModelClient) ListRoutes(ctx context.Context, req *llmgatewayv1.ListRoutesRequest, opts ...grpc.CallOption) (*llmgatewayv1.ListRoutesResponse, error) {
	ctx, err := c.internalContext(ctx)
	if err != nil {
		return nil, err
	}
	return c.LLMGatewayServiceClient.ListRoutes(ctx, req, opts...)
}
