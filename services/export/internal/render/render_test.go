package render_test

// PDF 渲染单元测试：真实字体（缺失时按 CDN 下载，无网络则跳过）出片，
// 断言 %PDF 魔数、页数（/Type /Page 对象数扣掉 /Pages 汇总对象）与内嵌字体子集。

import (
	"bytes"
	"context"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/export/internal/fontdl"
	"github.com/phantommatthew/mathematics/services/export/internal/render"
)

func testFontPath(t *testing.T) string {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	root := filepath.Join(filepath.Dir(file), "..", "..", "..", "..")
	p := filepath.Join(root, fontdl.DefaultPath)
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	if err := fontdl.Ensure(ctx, p); err != nil {
		t.Skipf("字体不可用（无网络？）: %v", err)
	}
	return p
}

func testMistakes(n int) []*mistakev1.Mistake {
	out := make([]*mistakev1.Mistake, 0, n)
	for i := 0; i < n; i++ {
		out = append(out, &mistakev1.Mistake{
			Content: &commonv1.ProblemContent{
				StemText:  "计算下列各式的值",
				StemLatex: "1+1=2",
				Options: []*commonv1.Option{
					{Key: "A", Text: "1"},
					{Key: "B", Text: "2"},
				},
				Answer:   "B",
				Analysis: "直接相加即可",
			},
		})
	}
	return out
}

// pdfPageCount 数页面对象：/Type /Pages 汇总对象含 /Type /Page 前缀，需扣除。
func pdfPageCount(pdf []byte) int {
	return bytes.Count(pdf, []byte("/Type /Page")) - 1
}

func TestPDFWorkbook(t *testing.T) {
	font := testFontPath(t)
	pdf, err := render.PDF(exportv1.ExportType_WORKBOOK, testMistakes(4), font)
	if err != nil {
		t.Fatalf("PDF: %v", err)
	}
	if !bytes.HasPrefix(pdf, []byte("%PDF")) {
		t.Fatal("缺少 %PDF 魔数")
	}
	if got := pdfPageCount(pdf); got != 2 { // 4 题 / 每页 3 题 = 2 页
		t.Fatalf("页数 = %d, want 2", got)
	}
	// 中文可读的前提：TrueType 子集内嵌（FontFile2）
	if !bytes.Contains(pdf, []byte("FontFile2")) {
		t.Fatal("未内嵌字体子集（FontFile2），中文将乱码")
	}
}

func TestPDFRetestPaper(t *testing.T) {
	font := testFontPath(t)
	pdf, err := render.PDF(exportv1.ExportType_RETEST_PAPER, testMistakes(3), font)
	if err != nil {
		t.Fatalf("PDF: %v", err)
	}
	if !bytes.HasPrefix(pdf, []byte("%PDF")) {
		t.Fatal("缺少 %PDF 魔数")
	}
	if got := pdfPageCount(pdf); got != 1 { // 3 题 = 1 页
		t.Fatalf("页数 = %d, want 1", got)
	}
}

func TestHTMLRetestPaperHasStudentFieldsAndBlankAreas(t *testing.T) {
	html := render.HTML(exportv1.ExportType_RETEST_PAPER, testMistakes(1))
	for _, want := range []string{"姓名：", "班级：", "日期：", `class="answer-blank"`} {
		if !strings.Contains(html, want) {
			t.Errorf("HTML 整卷缺少 %q", want)
		}
	}
	for _, unwanted := range []string{"答案：", "解析："} {
		if strings.Contains(html, unwanted) {
			t.Errorf("HTML 整卷不应包含 %q", unwanted)
		}
	}
}

func TestPDFMissingFont(t *testing.T) {
	if _, err := render.PDF(exportv1.ExportType_WORKBOOK, testMistakes(1), "/nonexistent/font.ttf"); err == nil {
		t.Fatal("字体缺失应报错（调用方降级 HTML）")
	}
}
