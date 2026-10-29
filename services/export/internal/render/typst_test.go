package render_test

// typst 渲染测试：真实 typst 出片（二进制缺失时 t.Skip）——断言 %PDF 魔数、页数
// （/Type/Pages/Count 对象）、含中文与转换后公式的文档编译不报错。

import (
	"bytes"
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"testing"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/export/internal/render"
)

func requireTypst(t *testing.T) {
	t.Helper()
	if b := os.Getenv("TYPST_BIN"); b != "" {
		if _, err := os.Stat(b); err != nil {
			t.Skipf("TYPST_BIN=%s 不可用: %v", b, err)
		}
		return
	}
	if _, err := exec.LookPath("typst"); err != nil {
		t.Skip("typst 二进制不在 PATH（brew install typst）")
	}
}

// typstPageCount typst 生成的 PDF 页数：/Type/Pages/Count N（页面树汇总对象）。
func typstPageCount(t *testing.T, pdf []byte) int {
	t.Helper()
	m := regexp.MustCompile(`/Type/Pages/Count (\d+)`).FindSubmatch(pdf)
	if m == nil {
		t.Fatal("PDF 缺少 /Type/Pages/Count 页数对象")
	}
	n, err := strconv.Atoi(string(m[1]))
	if err != nil {
		t.Fatalf("解析页数: %v", err)
	}
	return n
}

// typstMistakes 含中文题干、内嵌公式、stem_latex 整段公式、选项与答案解析。
func typstMistakes(n int) []*mistakev1.Mistake {
	out := make([]*mistakev1.Mistake, 0, n)
	for i := 0; i < n; i++ {
		out = append(out, &mistakev1.Mistake{
			Content: &commonv1.ProblemContent{
				StemText:  `计算 $\frac{1}{2}+\sqrt{4}$ 的值，已知圆的面积公式`,
				StemLatex: `S = \pi r^{2}, \angle ABC = 90^{\circ}`,
				Options: []*commonv1.Option{
					{Key: "A", Text: `$1$`},
					{Key: "B", Text: `$2$ 且 $x \leq y$`},
				},
				Answer:   "B",
				Analysis: `由 $\sum_{i=1}^{n} i = \frac{n(n+1)}{2}$ 可得`,
			},
		})
	}
	return out
}

func TestTypstPDFWorkbook(t *testing.T) {
	requireTypst(t)
	font := testFontPath(t)
	pdf, err := render.TypstPDF(exportv1.ExportType_WORKBOOK, typstMistakes(4), font)
	if err != nil {
		t.Fatalf("TypstPDF: %v", err)
	}
	if !bytes.HasPrefix(pdf, []byte("%PDF")) {
		t.Fatal("缺少 %PDF 魔数")
	}
	if got := typstPageCount(t, pdf); got != 2 { // 4 题 / 每页 3 题 = 2 页（与 gofpdf 版一致）
		t.Fatalf("页数 = %d, want 2", got)
	}
}

func TestTypstPDFRetestPaper(t *testing.T) {
	requireTypst(t)
	font := testFontPath(t)
	pdf, err := render.TypstPDF(exportv1.ExportType_RETEST_PAPER, typstMistakes(3), font)
	if err != nil {
		t.Fatalf("TypstPDF: %v", err)
	}
	if !bytes.HasPrefix(pdf, []byte("%PDF")) {
		t.Fatal("缺少 %PDF 魔数")
	}
	if got := typstPageCount(t, pdf); got != 1 {
		t.Fatalf("页数 = %d, want 1", got)
	}
}

// 单个坏公式降级源码排印，不拖垮整份文档（好公式仍正常排版）。
func TestTypstBadFormulaFallback(t *testing.T) {
	requireTypst(t)
	font := testFontPath(t)
	m := typstMistakes(1)
	m[0].Content.StemLatex = `\notacommand{x}{y` // 未知命令 + 未闭合
	pdf, err := render.TypstPDF(exportv1.ExportType_WORKBOOK, m, font)
	if err != nil {
		t.Fatalf("坏公式应降级而非失败: %v", err)
	}
	if !bytes.HasPrefix(pdf, []byte("%PDF")) {
		t.Fatal("缺少 %PDF 魔数")
	}
}

// typst 二进制缺失：返回 error，调用方回退 gofpdf（不 fatal）。
func TestTypstMissingBinary(t *testing.T) {
	t.Setenv("TYPST_BIN", "/nonexistent/typst-bin")
	if _, err := render.TypstPDF(exportv1.ExportType_WORKBOOK, typstMistakes(1), "/nonexistent/font.ttf"); err == nil {
		t.Fatal("typst 缺失应报错（调用方回退 gofpdf）")
	}
}
