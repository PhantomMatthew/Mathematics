package server_test

// date_from/date_to 格式校验：非法格式在 server 层即拒（InvalidArgument，网关映射 400），
// 不放行给 worker（worker 内 time.Parse 吞错会静默退化为不过滤）。
// 校验先于 DB 写入，故 pool 传 nil 也不会触达；合法路径由既有导出冒烟测试覆盖。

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

func TestCreateExportDateValidation(t *testing.T) {
	srv := server.NewExportServer(nil)
	sctx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uuid.New()})

	cases := []struct {
		name    string
		filters *exportv1.ExportFilters
	}{
		{"非法 date_from", &exportv1.ExportFilters{DateFrom: "2026/01/01"}},
		{"非法 date_to", &exportv1.ExportFilters{DateTo: "2026-13-01"}},
		{"非日期字符串", &exportv1.ExportFilters{DateFrom: "昨天"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := srv.CreateExport(sctx, &exportv1.CreateExportRequest{
				Type:    exportv1.ExportType_WORKBOOK,
				Filters: tc.filters,
			})
			if status.Code(err) != codes.InvalidArgument {
				t.Fatalf("want InvalidArgument, got %v (%v)", status.Code(err), err)
			}
		})
	}
}
