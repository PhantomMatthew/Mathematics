// typst.go typst 排版引擎渲染：生成 .typ 源（WORKBOOK 题干+解答/分析；
// RETEST_PAPER 题干+答题横线区），exec `typst compile --font-path` 出 PDF。
//
// 错误隔离（逐公式）：先转换全部公式 → probe 文档逐行验证每个公式 →
// 编译失败的公式降级为 LaTeX 源码排印（等宽字体框）→ 生成最终文档编译。
// 单公式失败不拖垮整份文档；文档级失败返回 error，调用方回退 gofpdf。
package render

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
)

// typstFontFamily 正文 CJK 字体族名：与 fontdl 下载的 Noto Sans SC 对应
// （EXPORT_FONT_PATH 指向其他字体时以系统/字体目录解析为准）。
// 数学字体用 typst 内嵌的 New Computer Modern Math，无需随文档提供。
const typstFontFamily = "Noto Sans SC"

// typstCompileTimeout 单次 typst compile 超时（导出为后台批任务，留足余量）。
const typstCompileTimeout = 90 * time.Second

// typstBinary 解析 typst 可执行文件：TYPST_BIN 优先，缺省 PATH 查找。
// 找不到时返回 error，调用方回退 gofpdf 渲染（不 fatal）。
func typstBinary() (string, error) {
	if b := strings.TrimSpace(os.Getenv("TYPST_BIN")); b != "" {
		if st, err := os.Stat(b); err != nil || st.IsDir() {
			return "", fmt.Errorf("TYPST_BIN=%s 不可用: %v", b, err)
		}
		return b, nil
	}
	b, err := exec.LookPath("typst")
	if err != nil {
		return "", fmt.Errorf("PATH 中未找到 typst（可用 TYPST_BIN 指定，或 brew install typst）")
	}
	return b, nil
}

// TypstPDF 用 typst 渲染导出 PDF。fontPath 为 fontdl 下载的 CJK TTF
// （其目录经 --font-path 传给 typst）。
func TypstPDF(jobType exportv1.ExportType, mistakes []*mistakev1.Mistake, fontPath string) ([]byte, error) {
	bin, err := typstBinary()
	if err != nil {
		return nil, err
	}
	if _, err := os.Stat(fontPath); err != nil {
		return nil, fmt.Errorf("read font: %w", err)
	}
	fontDir := filepath.Dir(fontPath)
	doc := buildTypstDoc(jobType, mistakes)

	dir, err := os.MkdirTemp("", "export-typst-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)

	ctx, cancel := context.WithTimeout(context.Background(), typstCompileTimeout)
	defer cancel()

	// 逐公式验证：编译失败的公式标记降级（源码排印），其余保留排版结果
	for round := 0; doc.hasPendingFormulas(); round++ {
		if round >= 8 {
			return nil, fmt.Errorf("typst probe 超过 8 轮仍有公式无法编译")
		}
		base := fmt.Sprintf("probe%d.typ", round)
		probeSrc := doc.probeSource()
		if err := assertTypstSourceSafe(probeSrc); err != nil {
			return nil, err
		}
		if err := os.WriteFile(filepath.Join(dir, base), []byte(probeSrc), 0o644); err != nil {
			return nil, err
		}
		stderr, err := compileTypst(ctx, bin, dir, fontDir, base, base+".pdf")
		if err == nil {
			break
		}
		if !doc.markProbeFailures(stderr, base) {
			return nil, fmt.Errorf("typst probe compile: %w: %s", err, trimStderr(stderr))
		}
	}

	finalSrc := doc.source()
	if err := assertTypstSourceSafe(finalSrc); err != nil {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(dir, "export.typ"), []byte(finalSrc), 0o644); err != nil {
		return nil, err
	}
	stderr, err := compileTypst(ctx, bin, dir, fontDir, "export.typ", "export.pdf")
	if err != nil {
		return nil, fmt.Errorf("typst compile: %w: %s", err, trimStderr(stderr))
	}
	pdf, err := os.ReadFile(filepath.Join(dir, "export.pdf"))
	if err != nil {
		return nil, fmt.Errorf("read typst output: %w", err)
	}
	return pdf, nil
}

// typstForbidden 生成源中禁止出现的序列：@preview 触发网络下载包，
// #import/#include/#eval 可访问 root 外文件或执行代码。正常输出
// （正文经转义、公式经转换器）不含这些序列；命中即视为注入，拒绝编译。
var typstForbidden = []string{"@preview", "#import", "#include", "#eval"}

// assertTypstSourceSafe 编译前扫描生成源：禁止序列未转义出现（前面反斜杠
// 个数为偶数，含 0）即拒绝，调用方回退 gofpdf。与 --root、文本转义构成纵深防御。
func assertTypstSourceSafe(src string) error {
	for _, bad := range typstForbidden {
		for off := 0; ; {
			i := strings.Index(src[off:], bad)
			if i < 0 {
				break
			}
			i += off
			// 数紧邻的反斜杠：奇数个表示该序列被转义（如 \@preview），跳过
			bs := 0
			for j := i - 1; j >= 0 && src[j] == '\\'; j-- {
				bs++
			}
			if bs%2 == 0 {
				return fmt.Errorf("typst 源含禁止序列 %q（疑似注入），拒绝编译", bad)
			}
			off = i + len(bad)
		}
	}
	return nil
}

// compileTypst 执行 typst compile 并返回 stderr（报错定位用）。
// --root 显式锁定工作目录：typst 的文件访问（read/image 等）被限制在 root 内。
// 工作目录为源文件所在目录，stderr 里的行列号因而以短文件名呈现。
func compileTypst(ctx context.Context, bin, workDir, fontDir, src, out string) (string, error) {
	args := []string{"compile", "--root", workDir}
	if fontDir != "" && fontDir != "." {
		args = append(args, "--font-path", fontDir)
	}
	args = append(args, src, out)
	cmd := exec.CommandContext(ctx, bin, args...)
	cmd.Dir = workDir
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return stderr.String(), err
	}
	return stderr.String(), nil
}

func trimStderr(s string) string {
	s = strings.TrimSpace(s)
	if len(s) > 400 {
		return s[:400] + "..."
	}
	return s
}

// ---------- 文档模型 ----------

// typstFormula 单个公式：converted 为 typst 数学片段；fallback=true 按 raw 源码排印。
type typstFormula struct {
	converted string
	raw       string
	fallback  bool
}

type typstInline struct {
	text    string // 普通文本（渲染时转义）
	bold    bool
	formula *typstFormula // 非 nil 时为公式
}

type typstBlock struct {
	answerArea bool // RETEST_PAPER 答题横线区
	indent     bool // 选项/答案缩进段落
	items      []typstInline
}

type typstProblem struct {
	blocks []typstBlock
}

type typstDoc struct {
	title    string
	retest   bool
	problems []typstProblem
	formulas []*typstFormula // probe 清单（按出现顺序，与 probeSource 行号对应）
}

// buildTypstDoc 从错题组装文档模型：WORKBOOK 题干+选项+答案/解析；
// RETEST_PAPER 题干+选项+答题横线区。
func buildTypstDoc(jobType exportv1.ExportType, mistakes []*mistakev1.Mistake) *typstDoc {
	d := &typstDoc{title: "错题本"}
	if jobType == exportv1.ExportType_RETEST_PAPER {
		d.title = "错题再测试卷"
		d.retest = true
	}
	for i, m := range mistakes {
		prob := typstProblem{}
		stem := typstBlock{items: []typstInline{{text: fmt.Sprintf("%d. ", i+1), bold: true}}}
		if c := m.GetContent(); c != nil {
			stem.items = d.addMixed(stem.items, c.StemText)
			if c.StemLatex != "" { // stem_latex 整段是公式
				stem.items = d.appendFormula(stem.items, c.StemLatex)
			}
		}
		prob.blocks = append(prob.blocks, stem)
		if c := m.GetContent(); c != nil {
			for _, opt := range c.Options {
				items := []typstInline{{text: opt.Key + ". ", bold: true}}
				prob.blocks = append(prob.blocks, typstBlock{indent: true, items: d.addMixed(items, opt.Text)})
			}
		}
		if jobType == exportv1.ExportType_RETEST_PAPER {
			prob.blocks = append(prob.blocks, typstBlock{answerArea: true})
		} else if c := m.GetContent(); c != nil {
			if c.Answer != "" {
				items := []typstInline{{text: "答案：", bold: true}}
				prob.blocks = append(prob.blocks, typstBlock{indent: true, items: d.addMixed(items, c.Answer)})
			}
			if c.Analysis != "" {
				items := []typstInline{{text: "解析：", bold: true}}
				prob.blocks = append(prob.blocks, typstBlock{indent: true, items: d.addMixed(items, c.Analysis)})
			}
		}
		d.problems = append(d.problems, prob)
	}
	return d
}

// addMixed 切分文本中的内嵌公式（$...$ / \(...\) 等）：文本走正文，公式走转换。
func (d *typstDoc) addMixed(items []typstInline, s string) []typstInline {
	for _, seg := range SplitInline(s) {
		if seg.IsMath {
			items = d.appendFormula(items, seg.Text)
		} else if seg.Text != "" {
			items = append(items, typstInline{text: seg.Text})
		}
	}
	return items
}

// appendFormula 转换并登记公式；转换失败立即标记降级（源码排印框）。
func (d *typstDoc) appendFormula(items []typstInline, latex string) []typstInline {
	conv, err := LatexToTypst(latex)
	if err != nil {
		return append(items, typstInline{formula: &typstFormula{raw: latex, fallback: true}})
	}
	if strings.TrimSpace(conv) == "" {
		return items // 空公式忽略
	}
	f := &typstFormula{converted: conv, raw: latex}
	d.formulas = append(d.formulas, f)
	return append(items, typstInline{formula: f})
}

func (d *typstDoc) hasPendingFormulas() bool {
	for _, f := range d.formulas {
		if !f.fallback {
			return true
		}
	}
	return false
}

// probeSource probe 文档：每个待验证公式独占一行（行号 = 公式序号 + 1 行头部）。
// 已降级的公式以 `$1$` 占位保持行号稳定。
func (d *typstDoc) probeSource() string {
	var b strings.Builder
	b.WriteString("#set text(font: (\"" + typstFontFamily + "\", \"New Computer Modern\"))\n")
	for _, f := range d.formulas {
		if f.fallback {
			b.WriteString("$1$\n") // 占位保持行号稳定（$ok$ 会被当成未知变量）
			continue
		}
		b.WriteString("$ " + f.converted + " $\n")
	}
	return b.String()
}

// markProbeFailures 从 probe 编译 stderr 解析出错行号并标记对应公式降级。
// 返回 false 表示无法定位（stderr 无行号或行号越界），调用方应整体报错。
func (d *typstDoc) markProbeFailures(stderr, base string) bool {
	re := regexp.MustCompile(regexp.QuoteMeta(base) + `:(\d+):`)
	progress := false
	for _, m := range re.FindAllStringSubmatch(stderr, -1) {
		ln, err := strconv.Atoi(m[1])
		if err != nil {
			continue
		}
		idx := ln - 2 // 头部 1 行
		if idx >= 0 && idx < len(d.formulas) && !d.formulas[idx].fallback {
			d.formulas[idx].fallback = true
			progress = true
		}
	}
	return progress
}

// ---------- 模板渲染 ----------

// typstTextEscaper 转义 typst 标记模式特殊字符（正文/标题用；公式不走这里）。
var typstTextEscaper = strings.NewReplacer(
	`\`, `\\`,
	"#", `\#`, "$", `\$`, "@", `\@`,
	"[", `\[`, "]", `\]`, "{", `\{`, "}", `\}`,
	"<", `\<`, ">", `\>`,
	"*", `\*`, "_", `\_`, "`", "\\`",
	"~", `\~`, "-", `\-`, "+", `\+`, "=", `\=`, "/", `\/`, ":", `\:`,
)

func escapeTypstText(s string) string { return typstTextEscaper.Replace(s) }

// source 生成最终 .typ 源：A4、页边距、页码、题号加粗、每题 breakable:false 块、
// 每 ProblemsPerPage 题分页（与 gofpdf 版及 worker 页数估算一致）。
func (d *typstDoc) source() string {
	var b strings.Builder
	b.WriteString(`#set page(paper: "a4", margin: (x: 2cm, y: 1.8cm), numbering: "1")` + "\n")
	b.WriteString(`#set text(font: ("` + typstFontFamily + `", "New Computer Modern"), size: 11pt, lang: "zh")` + "\n")
	b.WriteString("#set par(leading: 0.7em, justify: true)\n")
	b.WriteString("#align(center, text(size: 18pt, weight: \"bold\")[" + escapeTypstText(d.title) + "])\n")
	if d.retest {
		b.WriteString("#align(center, text(size: 10pt)[姓名：____________　班级：________　日期：____________])\n")
	}
	fmt.Fprintf(&b, "#align(center, text(size: 10pt, fill: gray)[共 %d 题])\n", len(d.problems))
	b.WriteString("#v(0.8em)\n")

	for i, prob := range d.problems {
		if i > 0 && i%ProblemsPerPage == 0 {
			b.WriteString("#pagebreak(weak: true)\n")
		}
		b.WriteString("#block(breakable: false)[\n")
		for _, blk := range prob.blocks {
			if blk.answerArea {
				b.WriteString(`#v(0.4em)` + "\n")
				b.WriteString("#for _ in range(4) [\n#v(1.2em)\n" +
					`#line(length: 100%, stroke: (paint: luma(170), thickness: 0.4pt, dash: "dotted"))` + "\n]\n")
				continue
			}
			if blk.indent {
				b.WriteString("#h(1.6em)")
			}
			for _, it := range blk.items {
				writeTypstInline(&b, it)
			}
			b.WriteString("\n\n")
		}
		b.WriteString("]\n")
	}
	return b.String()
}

// writeTypstInline 渲染行内元素：文本转义（可选加粗）；公式 $...$ 或降级源码框。
func writeTypstInline(b *strings.Builder, it typstInline) {
	if it.formula == nil {
		t := escapeTypstText(it.text)
		if it.bold {
			t = "*" + t + "*"
		}
		b.WriteString(t)
		return
	}
	f := it.formula
	if f.fallback {
		fmt.Fprintf(b, `#box(stroke: 0.4pt + luma(150), inset: (x: 3pt, y: 1pt), radius: 2pt, text(font: "DejaVu Sans Mono", size: 8.5pt)[%s])`,
			escapeTypstText(f.raw))
		return
	}
	b.WriteString("$" + f.converted + "$")
}
