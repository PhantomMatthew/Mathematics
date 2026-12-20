package render

// 转换器+模板联合 golden 测试：一批代表性 K12 公式全部转换成功（零降级）
// 且通过真实 typst 编译（probe 文档逐公式验证 + 最终文档整体编译）。

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
)

// goldenK12Formulas 代表性 K12 公式清单（覆盖转换器全部语法类目）。
var goldenK12Formulas = []string{
	// 分式 / 根式 / 上下标
	`\frac{1}{2}`,
	`\frac{a+b}{c-d}`,
	`\sqrt{2}`,
	`\sqrt[3]{x+1}`,
	`x^{2}+y^{2}=r^{2}`,
	`a_{1}+a_{n}=a_{1}+(n-1)d`,
	`\frac{x^{2}}{a^{2}}-\frac{y^{2}}{b^{2}}=1`,
	// 希腊字母
	`\alpha+\beta=\gamma`,
	`\pi r^{2}`,
	`\Delta=b^{2}-4ac`,
	`\theta \in \left(0, \frac{\pi}{2}\right)`,
	// 几何
	`\angle ABC=90^{\circ}`,
	`\triangle ABC \cong \triangle DEF`,
	`AB \parallel CD`,
	`AB \perp CD`,
	`\overrightarrow{AB}`,
	`\overline{AB}`,
	`\odot O`,
	// 大型运算符 / 极限 / 函数
	`\sum_{i=1}^{n} i = \frac{n(n+1)}{2}`,
	`\prod_{i=1}^{n} i = n!`,
	`\int_{0}^{1} x^{2} dx`,
	`\lim_{x \to 0} \frac{\sin x}{x} = 1`,
	`\log_{2} 8 = 3`,
	`\lg 100 = 2`,
	`\sin^{2} x + \cos^{2} x = 1`,
	`\tan \alpha = \frac{\sin \alpha}{\cos \alpha}`,
	// 运算与关系
	`2 \times 3 \div 6 \cdot 5 \pm 1`,
	`a \leq b \geq c \neq d \approx e`,
	`x \in A, y \notin B`,
	`A \subseteq B, A \cup B, A \cap B, \emptyset`,
	`\forall x > 0, \exists y < x`,
	`\because a \parallel b \therefore \angle 1 = \angle 2`,
	`x \rightarrow y \Rightarrow z \Leftrightarrow w`,
	// 定界符
	`\left( \frac{1}{2} + \frac{1}{3} \right)`,
	`\left\{ x \mid x > 0 \right\}`,
	`\left| x - 1 \right|`,
	`\sqrt{\left( x_{1} - x_{2} \right)^{2} + \left( y_{1} - y_{2} \right)^{2}}`,
	// 矩阵 / 对齐环境
	`\begin{pmatrix} a & b \\ c & d \end{pmatrix}`,
	`\begin{bmatrix} 1 & 0 \\ 0 & 1 \end{bmatrix}`,
	`\begin{vmatrix} a & b \\ c & d \end{vmatrix}`,
	`\begin{cases} x + y = 5 \\ x - y = 1 \end{cases}`,
	`\begin{aligned} x &= 1 + 2 \\ &= 3 \end{aligned}`,
	// 文本 / 装饰 / 杂项
	`\text{当} x > 0 \text{时}`,
	`50\% = \frac{1}{2}`,
	`\binom{n}{k} = \frac{n!}{k!(n-k)!}`,
	`e^{i\pi} + 1 = 0`,
	`\overbrace{a+b+c}^{n}`,
	`\vec{a} + \vec{b} = \vec{c}`,
	`a \! b \, c \; d`,
	`30^{\circ}`,
	`\infty`,
	`\mathbf{R}`,
}

func TestGoldenK12FormulasCompile(t *testing.T) {
	bin, err := typstBinary()
	if err != nil {
		t.Skipf("typst 不可用: %v", err)
	}
	_, file, _, _ := runtime.Caller(0)
	fontDir := filepath.Join(filepath.Dir(file), "..", "..", "assets", "fonts")
	if _, err := os.Stat(filepath.Join(fontDir, "NotoSansSC-Regular.ttf")); err != nil {
		t.Skipf("字体不可用: %v", err)
	}

	mistakes := make([]*mistakev1.Mistake, 0, len(goldenK12Formulas))
	for _, f := range goldenK12Formulas {
		mistakes = append(mistakes, &mistakev1.Mistake{
			Content: &commonv1.ProblemContent{StemLatex: f},
		})
	}
	doc := buildTypstDoc(exportv1.ExportType_WORKBOOK, mistakes)
	if len(doc.formulas) != len(goldenK12Formulas) {
		t.Fatalf("登记公式数 = %d, want %d", len(doc.formulas), len(goldenK12Formulas))
	}
	for i, f := range doc.formulas {
		if f.fallback {
			t.Errorf("公式 #%d 转换被降级: %s", i, f.raw)
		}
	}

	dir := t.TempDir()
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()

	// 逐公式 probe：全部公式应一次通过编译
	if err := os.WriteFile(filepath.Join(dir, "probe.typ"), []byte(doc.probeSource()), 0o644); err != nil {
		t.Fatal(err)
	}
	stderr, err := compileTypst(ctx, bin, dir, fontDir, "probe.typ", "probe.pdf")
	if err != nil {
		t.Fatalf("golden 公式 probe 编译失败:\n%s", stderr)
	}

	// 最终文档整体编译（验证模板本身）
	if err := os.WriteFile(filepath.Join(dir, "export.typ"), []byte(doc.source()), 0o644); err != nil {
		t.Fatal(err)
	}
	stderr, err = compileTypst(ctx, bin, dir, fontDir, "export.typ", "export.pdf")
	if err != nil {
		t.Fatalf("golden 文档编译失败:\n%s", stderr)
	}
}

func TestRetestPaperSourceHasStudentFieldsAndBlankAreas(t *testing.T) {
	doc := buildTypstDoc(exportv1.ExportType_RETEST_PAPER, []*mistakev1.Mistake{{
		Content: &commonv1.ProblemContent{StemText: "计算 1+1", Answer: "2", Analysis: "直接相加"},
	}})
	source := doc.source()
	for _, want := range []string{"姓名：", "班级：", "日期：", "#for _ in range(4)"} {
		if !strings.Contains(source, want) {
			t.Errorf("整卷源缺少 %q", want)
		}
	}
	for _, unwanted := range []string{"答案：", "解析："} {
		if strings.Contains(source, unwanted) {
			t.Errorf("整卷源不应包含 %q", unwanted)
		}
	}
}

// 注入回归：生成源含禁止序列（@preview 网络下载 / #import / #include / #eval）
// 必须在编译前被拒绝；正常文档不受影响。
func TestAssertTypstSourceSafe(t *testing.T) {
	for _, bad := range []string{
		`#import "@preview/cetz:0.3.0": *`,
		`#import "/etc/passwd"`,
		`#include "secret.typ"`,
		`#eval("1+1")`,
	} {
		if err := assertTypstSourceSafe("#set page(paper: \"a4\")\n" + bad); err == nil {
			t.Errorf("含 %q 的源应被拒绝", bad)
		}
	}
	// 转义形式（奇数个前导反斜杠）放行；偶数个前导反斜杠仍为未转义，拒绝
	if err := assertTypstSourceSafe(`\@preview \#import`); err != nil {
		t.Errorf("转义形式应放行: %v", err)
	}
	if err := assertTypstSourceSafe(`\\#import "x"`); err == nil {
		t.Error(`\\#import（反斜杠已转义、指令未转义）应被拒绝`)
	}
	// 转义后的用户文本（\@ \#）不命中禁止序列，正常放行
	doc := buildTypstDoc(exportv1.ExportType_WORKBOOK, []*mistakev1.Mistake{{
		Content: &commonv1.ProblemContent{
			StemText: `文本含 #import @preview #eval 等字样应被转义`,
			Answer:   "B",
		},
	}})
	if err := assertTypstSourceSafe(doc.source()); err != nil {
		t.Errorf("正常文档不应被拒绝: %v", err)
	}
}
