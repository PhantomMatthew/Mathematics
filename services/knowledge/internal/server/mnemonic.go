package server

import (
	"context"
	"errors"

	"github.com/jackc/pgx/v5"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/repo/sqlcdb"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func (s *KnowledgeServer) GetMnemonicContext(ctx context.Context, req *knowledgev1.GetMnemonicContextRequest) (*knowledgev1.MnemonicContext, error) {
	if err := requireCallerService(ctx, mirrorCallerService); err != nil {
		return nil, err
	}
	if req.Id < 1 {
		return nil, status.Error(codes.InvalidArgument, "knowledge point required")
	}
	q := sqlcdb.New(s.pool)
	p, err := q.GetPoint(ctx, req.Id)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "knowledge point not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "get mnemonic knowledge point: %v", err)
	}
	if p.Level != 3 || p.Deprecated {
		return nil, status.Error(codes.FailedPrecondition, "active leaf knowledge point required")
	}
	version, err := q.GetCatalogVersion(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "catalog version: %v", err)
	}
	paths, err := s.GetKpPaths(ctx, &knowledgev1.GetKpPathsRequest{Ids: []int64{req.Id}})
	if err != nil {
		return nil, err
	}
	out := &knowledgev1.MnemonicContext{
		Kp: pointToProto(p), Summary: p.Summary.String,
		Path: paths.Paths[req.Id], CatalogVersion: version,
	}
	out.Formulas = append(out.Formulas, jsonStrings(p.Detail, "formulas")...)
	out.Examples = append(out.Examples, jsonStrings(p.Detail, "examples")...)
	return out, nil
}
