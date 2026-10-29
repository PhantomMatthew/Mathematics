package render_test

// LaTeX→typst 转换层表驱动单测：每类语法至少一条 + 组合 + 畸形输入不 panic +
// 未知命令返回 error（调用方按公式粒度降级源码排印）。

import (
	"testing"

	"github.com/phantommatthew/mathematics/services/export/internal/render"
)

func TestLatexToTypst(t *testing.T) {
	cases := []struct {
		name string
		in   string
		want string
	}{
		// 分式 / 根式
		{"frac", `\frac{1}{2}`, "frac(1, 2)"},
		{"dfrac", `\dfrac{a+b}{c}`, "frac(a + b, c)"},
		{"frac-shorthand", `\frac12`, "frac(1, 2)"},
		{"sqrt", `\sqrt{2}`, "sqrt(2)"},
		{"sqrt-nth", `\sqrt[3]{8}`, "root(3, 8)"},
		{"sqrt-nested", `\sqrt{\frac{x}{2}}`, "sqrt(frac(x, 2))"},
		// 上下标
		{"sup-group", `x^{2}`, "x ^(2)"},
		{"sub-single", `x_1`, "x _(1)"},
		{"sub-sup", `a_i^{2}`, "a _(i) ^(2)"},
		{"sup-command", `e^{i\pi}`, "e ^(i π)"},
		{"sup-circ-degree", `30^{\circ}`, "30 degree"},
		// 希腊字母
		{"greek-lower", `\alpha + \beta = \gamma`, "α + β = γ"},
		{"greek-pi", `\pi r^{2}`, "π r ^(2)"},
		{"greek-upper", `\Delta = b^{2} - 4ac`, "Δ = b ^(2) - 4 a c"},
		{"greek-variant", `\varepsilon \varphi`, "ε ϕ"},
		// 二元运算 / 关系
		{"binops", `\times \div \cdot \pm`, "× ÷ ⋅ ±"},
		{"relations", `\leq \geq \neq \approx`, "≤ ≥ ≠ ≈"},
		{"set-ops", `x \in A, y \notin B, A \subseteq B \cup C \cap D`, "x ∈ A , y ∉ B , A ⊆ B ∪ C ∩ D"},
		{"emptyset", `\emptyset`, "∅"},
		{"logic", `\forall x > 0, \exists y`, "∀ x > 0 , ∃ y"},
		{"because-therefore", `\because a \therefore b`, "∵ a ∴ b"},
		{"arrows", `x \rightarrow y \Rightarrow z \Leftrightarrow w`, "x → y ⇒ z ⇔ w"},
		// 大型运算符 / 函数
		{"sum", `\sum_{i=1}^{n} i`, "sum _(i = 1) ^(n) i"},
		{"int", `\int_{0}^{1} x \, dx`, "integral _(0) ^(1) x d x"},
		{"infty", `x \to \infty`, "x → ∞"},
		{"lim", `\lim_{x \to 0} f(x)`, "lim _(x → 0) f ( x )"},
		{"trig", `\sin x + \cos y`, "sin x + cos y"},
		{"log-sub", `\log_2 8 = 3`, "log _(2) 8 = 3"},
		{"lg", `\lg 100`, "lg 100"},
		// 几何符号
		{"angle-degree", `\angle ABC = 90^{\circ}`, "∠ A B C = 90 degree"},
		{"triangle-cong", `\triangle ABC \cong \triangle DEF`, "△ A B C ≅ △ D E F"},
		{"parallel-perp", `AB \parallel CD, AB \perp EF`, "A B ∥ C D , A B ⊥ E F"},
		{"odot", `\odot O`, "⊙ O"},
		// 上下装饰
		{"overrightarrow", `\overrightarrow{AB}`, "arrow(A B)"},
		{"vec", `\vec{a} + \vec{b}`, "arrow(a) + arrow(b)"},
		{"overline", `\overline{AB}`, "overline(A B)"},
		{"overbrace-sup", `\overbrace{a+b}^{n}`, "overbrace(a + b) ^(n)"},
		{"mathbf", `\mathbf{R}`, "bold(R)"},
		{"binom", `\binom{n}{k}`, "binom(n, k)"},
		// \left\right 定界符
		{"left-right-paren", `\left( \frac{1}{2} \right)`, "lr(( frac(1, 2) ))"},
		{"left-right-brace", `\left\{ x \mid x > 0 \right\}`, "lr({ x ∣ x > 0 })"},
		{"left-right-abs", `\left| x \right|`, "lr(| x |)"},
		{"left-dot", `\left. x \right)`, "x )"},
		{"left-arrow-delim", `\left\uparrow x \right)`, "lr(↑ x ))"},
		// \text 与字面标点
		{"text-cjk", `\text{因为} x > 0`, `"因为" x > 0`},
		{"percent", `50\% = \frac{1}{2}`, `50 "%" = frac(1, 2)`},
		{"literal-brace", `\{ a \}`, "brace.l a brace.r"},
		// 矩阵与对齐环境
		{"pmatrix", `\begin{pmatrix} a & b \\ c & d \end{pmatrix}`, "mat(a, b; c, d)"},
		{"bmatrix", `\begin{bmatrix} 1 & 0 \\ 0 & 1 \end{bmatrix}`, `mat(delim: "[", 1, 0; 0, 1)`},
		{"vmatrix", `\begin{vmatrix} a & b \\ c & d \end{vmatrix}`, `mat(delim: "|", a, b; c, d)`},
		{"cases", `\begin{cases} x & x>0 \\ -x & x<0 \end{cases}`, "cases(x & x > 0, - x & x < 0)"},
		{"aligned", `\begin{aligned} x &= 1+2 \\ &= 3 \end{aligned}`, "x & = 1 + 2 \\ & = 3"},
		// 手工间距命令剔除
		{"spacing", `a \! + \, b \; - \: c`, "a + b - c"},
		// 组合
		{"combo-ellipse", `\frac{x^{2}}{a^{2}} - \frac{y^{2}}{b^{2}} = 1`,
			"frac(x ^(2), a ^(2)) - frac(y ^(2), b ^(2)) = 1"},
		{"combo-distance", `\sqrt{\left( x_1 - x_2 \right)^{2} + \left( y_1 - y_2 \right)^{2}}`,
			"sqrt(lr(( x _(1) - x _(2) )) ^(2) + lr(( y _(1) - y _(2) )) ^(2))"},
		{"combo-gauss", `\sum_{i=1}^{n} i = \frac{n(n+1)}{2}`,
			"sum _(i = 1) ^(n) i = frac(n ( n + 1 ), 2)"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := render.LatexToTypst(tc.in)
			if err != nil {
				t.Fatalf("LatexToTypst(%q) error: %v", tc.in, err)
			}
			if got != tc.want {
				t.Fatalf("LatexToTypst(%q)\n got: %q\nwant: %q", tc.in, got, tc.want)
			}
		})
	}
}

// 畸形输入 / 未知命令 → error（不 panic），调用方降级源码排印。
func TestLatexToTypstErrors(t *testing.T) {
	bad := []string{
		`\frac{1}{`,               // 未闭合
		`\frac{1}`,                // 缺第二参数
		`\sqrt`,                   // 参数到末尾
		`x^`,                      // 上标为空
		`a_b_{`,                   // 下标组未闭合
		`}`,                       // 多余右括号
		`\left( x`,                // \left 未配对
		`\begin{foo} a \end{foo}`, // 未知环境
		`\begin{pmatrix} a`,       // 环境未闭合
		`\text{未闭合`,               // 文本组未闭合
		`\unknowncmd{x}`,          // 未知命令
		`\not\subset`,             // \not 前缀组合不支持
		`\right)`,                 // 无配对 \left
		`\end{aligned}`,           // 无配对 \begin
	}
	for _, in := range bad {
		if got, err := render.LatexToTypst(in); err == nil {
			t.Errorf("LatexToTypst(%q) = %q, 应返回 error", in, got)
		}
	}
}

// adversarial 输入不 panic（成败均可）。
func TestLatexToTypstNoPanic(t *testing.T) {
	nasty := []string{
		"", " ", "\\", "{", "}", "^^^", "___", "&&&", "$$", "%注释",
		`\frac`, `\begin`, `\\`, `\left`, `\right`, `\end`,
		"中文公式 1+1=2", "\x00\x01", `\sqrt[`, `\text`, `{{{{}}}}`,
		`\frac{\frac{\frac{1}{2}}{\frac{3}{4}}}{x}`, "a^b^c", "x_{y_{z_{w}}}",
	}
	for _, in := range nasty {
		_, _ = render.LatexToTypst(in) // panic 即测试失败
	}
}

func TestSplitInline(t *testing.T) {
	cases := []struct {
		name string
		in   string
		want []render.Segment
	}{
		{"plain", "无公式文本", []render.Segment{{Text: "无公式文本"}}},
		{"dollar", "已知 $x^2$ 结束", []render.Segment{
			{Text: "已知 "}, {IsMath: true, Text: "x^2"}, {Text: " 结束"}}},
		{"double-dollar", "a $$b$$ c", []render.Segment{
			{Text: "a "}, {IsMath: true, Text: "b"}, {Text: " c"}}},
		{"paren", `\(a+b\) 和 \(c\)`, []render.Segment{
			{IsMath: true, Text: "a+b"}, {Text: " 和 "}, {IsMath: true, Text: "c"}}},
		{"bracket", `\[x\]`, []render.Segment{{IsMath: true, Text: "x"}}},
		{"unclosed", "值 $x^2 没了", []render.Segment{{Text: "值 $x^2 没了"}}},
		{"adjacent", "$a$$b$", []render.Segment{
			{IsMath: true, Text: "a"}, {IsMath: true, Text: "b"}}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := render.SplitInline(tc.in)
			if len(got) != len(tc.want) {
				t.Fatalf("SplitInline(%q) = %v, want %v", tc.in, got, tc.want)
			}
			for i := range got {
				if got[i] != tc.want[i] {
					t.Fatalf("SplitInline(%q)[%d] = %+v, want %+v", tc.in, i, got[i], tc.want[i])
				}
			}
		})
	}
}
