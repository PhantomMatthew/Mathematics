package server_test

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/export/internal/server"
)

func TestCreateExportQuestionLimitValidation(t *testing.T) {
	srv := server.NewExportServer(nil)
	sctx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uuid.New()})
	for _, limit := range []int32{-1, 0, 501} {
		_, err := srv.CreateExport(sctx, &exportv1.CreateExportRequest{
			Type:    exportv1.ExportType_RETEST_PAPER,
			Options: &exportv1.ExportOptions{QuestionLimit: &limit},
		})
		if status.Code(err) != codes.InvalidArgument {
			t.Fatalf("limit=%d: want InvalidArgument, got %v (%v)", limit, status.Code(err), err)
		}
	}
}
