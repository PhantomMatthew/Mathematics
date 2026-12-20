// Package render 错题导出渲染：typst（latex2typst 转换层 + typst.go 模板，公式真排版）
// 为主引擎；gofpdf 内嵌 CJK TTF 出 PDF 保留为降级引擎，打印友好 HTML
// （MathJax 渲染 LaTeX）为最终降级产物。
package render

import (
	"bytes"
	"fmt"
	"html"
	"os"
	"strings"

	"github.com/jung-kurt/gofpdf/v2"

	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
)

// ProblemsPerPage 排版密度：每页 3 题（worker 的页数估算同源引用）。
const ProblemsPerPage = 3

// mathjaxScript HTML 降级产物的 MathJax 引入：钉死 3.2.2 + SRI integrity，
// 防 CDN 投毒/劫持替换脚本（SRI 值变更须先核对官方发布物）。
const mathjaxScript = `<script>
window.MathJax = {tex: {inlineMath: [['\\(', '\\)'], ['$', '$']]}};
</script>
<script async src="https://cdn.jsdelivr.net/npm/mathjax@3.2.2/es5/tex-chtml.js"
	integrity="sha384-AHAnt9ZhGeHIrydA1Kp1L7FN+2UosbF7RQg6C+9Is/a7kDpQ1684C2iH2VWil6r4"
	crossorigin="anonymous"></script>`

const pageStyle = `<style>
@page { size: A4; margin: 2cm; }
body { font-family: "Songti SC", "SimSun", serif; font-size: 12pt; line-height: 1.8; color: #000; }
h1 { text-align: center; font-size: 18pt; }
.problem { margin-bottom: 1.5em; page-break-inside: avoid; }
.problem .no { font-weight: bold; margin-right: .5em; }
.options { margin: .3em 0 .3em 2em; }
.answer-block { margin: .3em 0 .3em 2em; color: #333; }
.answer-block .label { font-weight: bold; }
.answer-blank { margin: .5em 0 0 2em; border: 1px dashed #999; min-height: 8em; }
.meta { text-align: center; color: #666; margin-bottom: 2em; }
</style>`

// HTML 渲染一份导出文档。WORKBOOK 含答案解析；RETEST_PAPER 无答案、留答题空白区。
func HTML(jobType exportv1.ExportType, mistakes []*mistakev1.Mistake) string {
	var b strings.Builder
	title := "错题本"
	if jobType == exportv1.ExportType_RETEST_PAPER {
		title = "错题再测试卷"
	}
	b.WriteString("<!DOCTYPE html>\n<html lang=\"zh-CN\">\n<head>\n<meta charset=\"utf-8\">\n<title>")
	b.WriteString(html.EscapeString(title))
	b.WriteString("</title>\n")
	b.WriteString(pageStyle)
	b.WriteString("\n")
	b.WriteString(mathjaxScript)
	b.WriteString("\n</head>\n<body>\n<h1>")
	b.WriteString(html.EscapeString(title))
	b.WriteString("</h1>\n")
	if jobType == exportv1.ExportType_RETEST_PAPER {
		b.WriteString("<p class=\"meta\">姓名：____________　班级：________　日期：____________</p>\n")
	}
	fmt.Fprintf(&b, "<p class=\"meta\">共 %d 题</p>\n", len(mistakes))

	for i, m := range mistakes {
		b.WriteString("<div class=\"problem\">\n")
		fmt.Fprintf(&b, "<p><span class=\"no\">%d.</span>", i+1)
		writeProblemBody(&b, m)
		b.WriteString("</p>\n")
		if c := m.GetContent(); c != nil && len(c.Options) > 0 {
			b.WriteString("<div class=\"options\">\n")
			for _, opt := range c.Options {
				b.WriteString("<p>")
				b.WriteString(html.EscapeString(opt.Key))
				b.WriteString(". ")
				b.WriteString(html.EscapeString(opt.Text))
				b.WriteString("</p>\n")
			}
			b.WriteString("</div>\n")
		}
		if jobType == exportv1.ExportType_RETEST_PAPER {
			b.WriteString("<div class=\"answer-blank\"></div>\n")
		} else {
			writeAnswerBlock(&b, m)
		}
		b.WriteString("</div>\n")
	}
	b.WriteString("</body>\n</html>\n")
	return b.String()
}

// PDF 用 gofpdf 渲染一份导出文档（A4），排版与 HTML 同源：WORKBOOK 含答案解析；RETEST_PAPER 无答案、留答题空白区。
// 该引擎为 typst 不可用时的降级路径：LaTeX 无 MathJax/排版引擎可用，题干按「文本 + \(...\) 源码」原样排印。
// fontPath 为 CJK TrueType 字体（glyf 轮廓，gofpdf 不收 CFF/OTTO），内嵌为子集保证中文可读。
func PDF(jobType exportv1.ExportType, mistakes []*mistakev1.Mistake, fontPath string) ([]byte, error) {
	ttf, err := os.ReadFile(fontPath)
	if err != nil {
		return nil, fmt.Errorf("read font: %w", err)
	}
	pdf := gofpdf.New("P", "mm", "A4", "")
	pdf.SetMargins(20, 20, 20)
	pdf.SetAutoPageBreak(true, 20)
	// AddUTF8Font 的路径会拼接 fontpath 且对绝对路径处理有坑，直接喂字节
	pdf.AddUTF8FontFromBytes("cjk", "", ttf)
	if err := pdf.Error(); err != nil {
		return nil, fmt.Errorf("load font %s: %w", fontPath, err)
	}

	title := "错题本"
	if jobType == exportv1.ExportType_RETEST_PAPER {
		title = "错题再测试卷"
	}
	pdf.AddPage()
	pdf.SetFont("cjk", "", 18)
	pdf.MultiCell(0, 12, title, "", "C", false)
	pdf.SetFont("cjk", "", 10)
	if jobType == exportv1.ExportType_RETEST_PAPER {
		pdf.MultiCell(0, 7, "姓名：____________　班级：________　日期：____________", "", "C", false)
	}
	pdf.MultiCell(0, 8, fmt.Sprintf("共 %d 题", len(mistakes)), "", "C", false)
	pdf.Ln(2)

	for i, m := range mistakes {
		// 每 ProblemsPerPage 题换页（与 worker 页数估算一致）
		if i > 0 && i%ProblemsPerPage == 0 {
			pdf.AddPage()
		}
		pdf.SetFont("cjk", "", 12)
		pdf.MultiCell(0, 7, fmt.Sprintf("%d. %s", i+1, problemBodyText(m)), "", "L", false)
		if c := m.GetContent(); c != nil && len(c.Options) > 0 {
			for _, opt := range c.Options {
				pdf.MultiCell(0, 7, "    "+opt.Key+". "+opt.Text, "", "L", false)
			}
		}
		if jobType == exportv1.ExportType_RETEST_PAPER {
			writePDFAnswerBlank(pdf)
		} else {
			writePDFAnswerBlock(pdf, m)
		}
		pdf.Ln(4)
	}

	var buf bytes.Buffer
	if err := pdf.Output(&buf); err != nil {
		return nil, fmt.Errorf("output pdf: %w", err)
	}
	return buf.Bytes(), nil
}

// problemBodyText 题干纯文本：文本 + LaTeX 源码（\(...\) 包裹，与 HTML 版一致）。
func problemBodyText(m *mistakev1.Mistake) string {
	c := m.GetContent()
	if c == nil {
		return ""
	}
	s := c.StemText
	if c.StemLatex != "" {
		s += " \\(" + c.StemLatex + "\\)"
	}
	return s
}

// writePDFAnswerBlank RETEST_PAPER 答题空白区（虚线框）。
func writePDFAnswerBlank(pdf *gofpdf.Fpdf) {
	pdf.Ln(2)
	x, y := pdf.GetXY()
	pdf.SetDashPattern([]float64{1, 1}, 0)
	pdf.Rect(x+5, y, 160, 30, "D")
	pdf.SetDashPattern([]float64{}, 0)
	pdf.SetXY(x, y+32)
}

// writePDFAnswerBlock WORKBOOK 答案/解析区。
func writePDFAnswerBlock(pdf *gofpdf.Fpdf, m *mistakev1.Mistake) {
	c := m.GetContent()
	if c == nil || (c.Answer == "" && c.Analysis == "") {
		return
	}
	pdf.SetFont("cjk", "", 11)
	if c.Answer != "" {
		pdf.MultiCell(0, 6, "    答案："+c.Answer, "", "L", false)
	}
	if c.Analysis != "" {
		pdf.MultiCell(0, 6, "    解析："+c.Analysis, "", "L", false)
	}
}

// writeProblemBody 题干：文本 + LaTeX（\(...\) 包裹，交 MathJax 渲染）。
// 所有内容经 HTML 转义；浏览器解码实体后 MathJax 仍拿到原始 LaTeX。
func writeProblemBody(b *strings.Builder, m *mistakev1.Mistake) {
	c := m.GetContent()
	if c == nil {
		return
	}
	if c.StemText != "" {
		b.WriteString(html.EscapeString(c.StemText))
	}
	if c.StemLatex != "" {
		b.WriteString(" \\(")
		b.WriteString(html.EscapeString(c.StemLatex))
		b.WriteString("\\)")
	}
}

func writeAnswerBlock(b *strings.Builder, m *mistakev1.Mistake) {
	c := m.GetContent()
	if c == nil || (c.Answer == "" && c.Analysis == "") {
		return
	}
	b.WriteString("<div class=\"answer-block\">\n")
	if c.Answer != "" {
		b.WriteString("<p><span class=\"label\">答案：</span>")
		b.WriteString(html.EscapeString(c.Answer))
		b.WriteString("</p>\n")
	}
	if c.Analysis != "" {
		b.WriteString("<p><span class=\"label\">解析：</span>")
		b.WriteString(html.EscapeString(c.Analysis))
		b.WriteString("</p>\n")
	}
	b.WriteString("</div>\n")
}
