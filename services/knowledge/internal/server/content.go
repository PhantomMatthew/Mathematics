package server

import (
	"context"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/content"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func (s *KnowledgeServer) Content(ctx context.Context, req *knowledgev1.ContentRequest) (*knowledgev1.ContentResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "CONTENT_REQUEST_REQUIRED")
	}
	raw, err := content.Handle(ctx, s.pool, uid, req.Operation, req.Payload)
	if err != nil {
		return nil, err
	}
	return &knowledgev1.ContentResponse{Payload: raw}, nil
}
