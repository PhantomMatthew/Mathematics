// latex2typst.go LaTeX 数学公式 → typst 数学标记转换层。
// 覆盖 K12 错题常见公式子集：分式/根式/上下标/希腊字母/常用关系与运算符、
// \left\right 定界符、\text、矩阵（pmatrix/bmatrix 等）、align/aligned 对齐换行、
// 空格命令剔除。严格转换：遇未知命令或畸形输入返回 error，调用方（typst.go）
// 按公式粒度降级为源码排印，不让单个坏公式拖垮整份导出文档。
package render

import (
	"fmt"
	"strings"
	"unicode"
)

// Segment 混合文本切分片段：IsMath=true 时 Text 为 LaTeX 公式体（不含定界符），
// 否则为普通文本。
type Segment struct {
	IsMath bool
	Text   string
}

// SplitInline 切分题干/答案中内嵌的公式：$...$、$$...$$、\(...\)、\[...\]。
// 宽松策略：定界符不配对时余下整段按普通文本处理，不报错。
func SplitInline(s string) []Segment {
	var segs []Segment
	for len(s) > 0 {
		idx, openLen, closeTok := findMathOpen(s)
		if idx < 0 {
			segs = append(segs, Segment{Text: s})
			break
		}
		if idx > 0 {
			segs = append(segs, Segment{Text: s[:idx]})
		}
		rest := s[idx+openLen:]
		end := strings.Index(rest, closeTok)
		if end < 0 { // 定界符不配对：余下整段并入上一条文本
			if len(segs) > 0 && !segs[len(segs)-1].IsMath {
				segs[len(segs)-1].Text += s[idx:]
			} else {
				segs = append(segs, Segment{Text: s[idx:]})
			}
			break
		}
		segs = append(segs, Segment{IsMath: true, Text: rest[:end]})
		s = rest[end+len(closeTok):]
	}
	return segs
}

// findMathOpen 找最早出现的公式起始定界符，返回其下标、长度与对应闭合定界符。
func findMathOpen(s string) (idx, openLen int, closeTok string) {
	idx = -1
	for _, d := range []struct{ open, close string }{
		{"$$", "$$"}, {"$", "$"}, {`\(`, `\)`}, {`\[`, `\]`},
	} {
		i := strings.Index(s, d.open)
		if i >= 0 && (idx < 0 || i < idx || (i == idx && len(d.open) > openLen)) {
			idx, openLen, closeTok = i, len(d.open), d.close
		}
	}
	return idx, openLen, closeTok
}

// LatexToTypst 把一段 LaTeX 数学公式转成 typst 数学标记（不含 $ 定界符）。
// 空公式返回空串；未知命令/畸形输入返回 error。
func LatexToTypst(src string) (string, error) {
	p := &latexParser{src: []rune(src)}
	parts, err := p.parseUntil(stopEOF)
	if err != nil {
		return "", err
	}
	return strings.Join(parts, " "), nil
}

type stopKind int

const (
	stopEOF   stopKind = iota // 解析到源末尾
	stopBrace                 // 解析到配对的 }（消耗之）
	stopRight                 // 解析到 \right（消耗之，定界符留给调用方读）
	stopEnd                   // 解析到 \end（消耗之，环境名留给调用方读）
)

type latexParser struct {
	src []rune
	pos int
}

func (p *latexParser) eof() bool { return p.pos >= len(p.src) }

func (p *latexParser) skipSpace() {
	for !p.eof() {
		r := p.src[p.pos]
		if r == '%' { // LaTeX 注释：剔到行尾
			for !p.eof() && p.src[p.pos] != '\n' {
				p.pos++
			}
			continue
		}
		if !unicode.IsSpace(r) {
			return
		}
		p.pos++
	}
}

// parseUntil 顺序解析到停止条件，返回 typst 片段列表（调用方以空格连接）。
func (p *latexParser) parseUntil(stop stopKind) ([]string, error) {
	var parts []string
	for {
		p.skipSpace()
		if p.eof() {
			if stop == stopEOF {
				return parts, nil
			}
			return nil, fmt.Errorf("latex2typst: 意外到达公式末尾（括号/\\left/\\begin 未闭合）")
		}
		r := p.src[p.pos]
		switch {
		case r == '}':
			if stop != stopBrace {
				return nil, fmt.Errorf("latex2typst: 多余的 }")
			}
			p.pos++
			return parts, nil
		case r == '{':
			p.pos++
			inner, err := p.parseUntil(stopBrace)
			if err != nil {
				return nil, err
			}
			parts = append(parts, "{ "+strings.Join(inner, " ")+" }")
		case r == '^' || r == '_':
			p.pos++
			atom, err := p.parseScriptAtom()
			if err != nil {
				return nil, err
			}
			if r == '^' && atom == "∘" { // ^\circ 是角度：30^\circ → 30 degree
				parts = append(parts, "degree")
			} else {
				parts = append(parts, string(r)+"("+atom+")")
			}
		case r == '&':
			p.pos++
			parts = append(parts, "&")
		case r == '~' || r == '$':
			p.pos++ // ~ 不断行空格 / 源里残留的 $ 定界符：剔除
		case r == '\\':
			tok, stopHit, err := p.parseCommand(stop)
			if err != nil {
				return nil, err
			}
			if stopHit {
				return parts, nil
			}
			if tok != "" {
				parts = append(parts, tok)
			}
		default:
			parts = append(parts, p.parsePlain())
		}
	}
}

// parseScriptAtom 上下标原子：{...} 组、单命令或单字符。
func (p *latexParser) parseScriptAtom() (string, error) {
	p.skipSpace()
	if p.eof() {
		return "", fmt.Errorf("latex2typst: ^/_ 后缺少内容")
	}
	if p.src[p.pos] == '{' {
		p.pos++
		inner, err := p.parseUntil(stopBrace)
		if err != nil {
			return "", err
		}
		return strings.Join(inner, " "), nil
	}
	if p.src[p.pos] == '\\' {
		tok, stopHit, err := p.parseCommand(stopEOF)
		if err != nil {
			return "", err
		}
		if stopHit || tok == "" {
			return "", fmt.Errorf("latex2typst: ^/_ 后内容无效")
		}
		return tok, nil
	}
	r := p.src[p.pos]
	if r == '^' || r == '_' || r == '}' || r == '&' {
		return "", fmt.Errorf("latex2typst: ^/_ 后出现非法字符 %q", r)
	}
	p.pos++
	return plainChar(r), nil
}

// parsePlain 普通字符：数字含小数点连成数；ASCII 字母逐字母空格分隔
// （LaTeX 数学里连写字母本就是单字母乘积，而 typst 把多字母标识符当变量，
// 未定义会报 unknown variable）；其余单字符。
func (p *latexParser) parsePlain() string {
	r := p.src[p.pos]
	if isASCIILetter(r) {
		var letters []string
		for !p.eof() && isASCIILetter(p.src[p.pos]) {
			letters = append(letters, string(p.src[p.pos]))
			p.pos++
		}
		return strings.Join(letters, " ")
	}
	if unicode.IsDigit(r) {
		start := p.pos
		for !p.eof() && (unicode.IsDigit(p.src[p.pos]) || p.src[p.pos] == '.') {
			p.pos++
		}
		return string(p.src[start:p.pos])
	}
	p.pos++
	return plainChar(r)
}

// plainChar 单字符映射：typst 数学里绝大多数标点可直接使用。
func plainChar(r rune) string {
	switch r {
	case '"': // typst 数学中 " 是字符串起始，映射为双撇号避免破坏解析
		return "″"
	case '`':
		return "′"
	default:
		return string(r)
	}
}

func isASCIILetter(r rune) bool {
	return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')
}

// parseCommand 解析 \xxx 命令。stopHit=true 表示命中停止命令（\right/\end），
// 此时 tok 为空且命令已消耗。
func (p *latexParser) parseCommand(stop stopKind) (string, bool, error) {
	p.pos++ // 消耗反斜杠
	if p.eof() {
		return "", false, fmt.Errorf("latex2typst: \\ 后到达公式末尾")
	}
	var name string
	if isASCIILetter(p.src[p.pos]) {
		start := p.pos
		for !p.eof() && isASCIILetter(p.src[p.pos]) {
			p.pos++
		}
		name = string(p.src[start:p.pos])
	} else {
		name = string(p.src[p.pos])
		p.pos++
	}

	switch name {
	case "right":
		if stop == stopRight {
			return "", true, nil
		}
		return "", false, fmt.Errorf("latex2typst: \\right 缺少配对的 \\left")
	case "end":
		if stop == stopEnd {
			return "", true, nil
		}
		return "", false, fmt.Errorf("latex2typst: \\end 缺少配对的 \\begin")
	case "begin":
		tok, err := p.parseEnvironment()
		return tok, false, err
	case "frac", "dfrac", "tfrac", "cfrac":
		a, b, err := p.parseTwoArgs(`\` + name)
		if err != nil {
			return "", false, err
		}
		return "frac(" + a + ", " + b + ")", false, nil
	case "binom", "dbinom", "tbinom":
		a, b, err := p.parseTwoArgs(`\` + name)
		if err != nil {
			return "", false, err
		}
		return "binom(" + a + ", " + b + ")", false, nil
	case "sqrt":
		p.skipSpace()
		if !p.eof() && p.src[p.pos] == '[' { // \sqrt[n]{x}
			p.pos++
			idx, err := p.parseBracketArg()
			if err != nil {
				return "", false, err
			}
			radicand, err := p.parseArg(`\sqrt`)
			if err != nil {
				return "", false, err
			}
			return "root(" + idx + ", " + radicand + ")", false, nil
		}
		radicand, err := p.parseArg(`\sqrt`)
		if err != nil {
			return "", false, err
		}
		return "sqrt(" + radicand + ")", false, nil
	case "text", "textrm", "textnormal", "textbf", "textit", "textsl", "textsf", "texttt",
		"mathrm", "operatorname", "mbox", "hbox":
		s, err := p.parseRawGroup()
		if err != nil {
			return "", false, fmt.Errorf("latex2typst: \\%s 缺少文本参数", name)
		}
		return quoteTypstString(s), false, nil
	case "mathbf", "bm", "boldsymbol", "pmb":
		a, err := p.parseArg(`\` + name)
		if err != nil {
			return "", false, err
		}
		return "bold(" + a + ")", false, nil
	case "vec", "overrightarrow":
		a, err := p.parseArg(`\` + name)
		if err != nil {
			return "", false, err
		}
		return "arrow(" + a + ")", false, nil
	case "overline":
		a, err := p.parseArg(`\overline`)
		if err != nil {
			return "", false, err
		}
		return "overline(" + a + ")", false, nil
	case "underline":
		a, err := p.parseArg(`\underline`)
		if err != nil {
			return "", false, err
		}
		return "underline(" + a + ")", false, nil
	case "bar":
		a, err := p.parseArg(`\bar`)
		if err != nil {
			return "", false, err
		}
		return "macron(" + a + ")", false, nil
	case "hat", "widehat":
		a, err := p.parseArg(`\` + name)
		if err != nil {
			return "", false, err
		}
		return "hat(" + a + ")", false, nil
	case "dot":
		a, err := p.parseArg(`\dot`)
		if err != nil {
			return "", false, err
		}
		return "dot(" + a + ")", false, nil
	case "ddot":
		a, err := p.parseArg(`\ddot`)
		if err != nil {
			return "", false, err
		}
		return "ddot(" + a + ")", false, nil
	case "tilde", "widetilde":
		a, err := p.parseArg(`\` + name)
		if err != nil {
			return "", false, err
		}
		return "tilde(" + a + ")", false, nil
	case "overbrace":
		a, err := p.parseArg(`\overbrace`)
		if err != nil {
			return "", false, err
		}
		return "overbrace(" + a + ")", false, nil
	case "underbrace":
		a, err := p.parseArg(`\underbrace`)
		if err != nil {
			return "", false, err
		}
		return "underbrace(" + a + ")", false, nil
	case "boxed", "fcolorbox":
		// 盒子降级为内容直排（K12 场景语义损失可接受）
		a, err := p.parseArg(`\` + name)
		if err != nil {
			return "", false, err
		}
		return a, false, nil
	case "colorbox":
		if _, err := p.parseRawGroup(); err != nil { // 丢弃颜色名
			return "", false, fmt.Errorf("latex2typst: \\colorbox 缺少颜色参数")
		}
		a, err := p.parseArg(`\colorbox`)
		if err != nil {
			return "", false, err
		}
		return a, false, nil
	case "color", "textcolor":
		if _, err := p.parseRawGroup(); err != nil { // 丢弃颜色名
			return "", false, fmt.Errorf("latex2typst: \\%s 缺少颜色参数", name)
		}
		p.skipSpace()
		if !p.eof() && p.src[p.pos] == '{' { // \textcolor{red}{x} 形式：返回内容
			a, err := p.parseArg(`\` + name)
			if err != nil {
				return "", false, err
			}
			return a, false, nil
		}
		return "", false, nil // \color{red} 作用于后续：颜色丢弃，无输出
	case "left":
		return p.parseLeftRight()
	case "quad":
		return "quad", false, nil
	case "qquad":
		return "quad quad", false, nil
	case " ", ",", ";", ":", "!", "/":
		return "", false, nil // 手工间距命令（\! \, \; \: \/ 等）：剔除
	case "\\":
		return `\`, false, nil // 换行：\\ → typst 数学换行 \
	case "%", "&", "$", "#", "_":
		return quoteTypstString(name), false, nil // 字面标点走字符串，避开 typst 特殊语义
	case "{":
		return "brace.l", false, nil
	case "}":
		return "brace.r", false, nil
	case "not":
		return "", false, fmt.Errorf("latex2typst: \\not 前缀组合不支持（请用 \\neq \\notin 等整体命令）")
	}
	if sym, ok := latexSymbols[name]; ok {
		return sym, false, nil
	}
	return "", false, fmt.Errorf("latex2typst: 未知命令 \\%s", name)
}

// parseArg 单个命令参数：{...} 组或单 token（支持 \frac12 这类省略写法）。
func (p *latexParser) parseArg(cmd string) (string, error) {
	p.skipSpace()
	if p.eof() {
		return "", fmt.Errorf("latex2typst: %s 缺少参数", cmd)
	}
	r := p.src[p.pos]
	if r == '{' {
		p.pos++
		inner, err := p.parseUntil(stopBrace)
		if err != nil {
			return "", err
		}
		return strings.Join(inner, " "), nil
	}
	if r == '\\' {
		tok, stopHit, err := p.parseCommand(stopEOF)
		if err != nil {
			return "", err
		}
		if stopHit || tok == "" {
			return "", fmt.Errorf("latex2typst: %s 参数无效", cmd)
		}
		return tok, nil
	}
	if r == '^' || r == '_' || r == '}' || r == '&' {
		return "", fmt.Errorf("latex2typst: %s 参数位置出现非法字符 %q", cmd, r)
	}
	p.pos++
	return plainChar(r), nil
}

// parseTwoArgs 两个连续参数（\frac{a}{b} / \binom{n}{k}）。
func (p *latexParser) parseTwoArgs(cmd string) (string, string, error) {
	a, err := p.parseArg(cmd)
	if err != nil {
		return "", "", err
	}
	b, err := p.parseArg(cmd)
	if err != nil {
		return "", "", err
	}
	return a, b, nil
}

// parseBracketArg [n] 可选参数（\sqrt[n]{x} 的阶数）。
func (p *latexParser) parseBracketArg() (string, error) {
	var parts []string
	for {
		p.skipSpace()
		if p.eof() {
			return "", fmt.Errorf("latex2typst: [ 未闭合")
		}
		if p.src[p.pos] == ']' {
			p.pos++
			return strings.Join(parts, " "), nil
		}
		r := p.src[p.pos]
		if r == '\\' {
			tok, stopHit, err := p.parseCommand(stopEOF)
			if err != nil {
				return "", err
			}
			if stopHit {
				return "", fmt.Errorf("latex2typst: [ 内出现停止命令")
			}
			if tok != "" {
				parts = append(parts, tok)
			}
			continue
		}
		p.pos++
		parts = append(parts, plainChar(r))
	}
}

// parseRawGroup 读取 {...} 原文（不转换，用于 \text{...} 与环境名），支持嵌套。
func (p *latexParser) parseRawGroup() (string, error) {
	p.skipSpace()
	if p.eof() || p.src[p.pos] != '{' {
		return "", fmt.Errorf("latex2typst: 期望 { 参数")
	}
	p.pos++
	depth := 1
	start := p.pos
	for !p.eof() {
		switch p.src[p.pos] {
		case '{':
			depth++
		case '}':
			depth--
			if depth == 0 {
				s := string(p.src[start:p.pos])
				p.pos++
				return s, nil
			}
		}
		p.pos++
	}
	return "", fmt.Errorf("latex2typst: { 未闭合")
}

// parseLeftRight \left<d1> body \right<d2> → lr(d1 body d2)；
// 任一侧为空定界符 . 时放弃 lr 缩放，只排印另一侧定界符。
func (p *latexParser) parseLeftRight() (string, bool, error) {
	d1, err := p.parseDelimiter()
	if err != nil {
		return "", false, err
	}
	inner, err := p.parseUntil(stopRight)
	if err != nil {
		return "", false, err
	}
	d2, err := p.parseDelimiter()
	if err != nil {
		return "", false, err
	}
	body := strings.Join(inner, " ")
	switch {
	case d1 == "" && d2 == "":
		return body, false, nil
	case d1 == "":
		return body + " " + d2, false, nil
	case d2 == "":
		return d1 + " " + body, false, nil
	default:
		return "lr(" + d1 + " " + body + " " + d2 + ")", false, nil
	}
}

// parseDelimiter 读取 \left/\right 后的定界符；返回 "" 表示空定界符 . 。
func (p *latexParser) parseDelimiter() (string, error) {
	p.skipSpace()
	if p.eof() {
		return "", fmt.Errorf("latex2typst: \\left/\\right 后缺少定界符")
	}
	r := p.src[p.pos]
	switch r {
	case '(', ')', '[', ']', '|':
		p.pos++
		return string(r), nil
	case '.':
		p.pos++
		return "", nil
	case '\\':
		p.pos++
		if p.eof() {
			return "", fmt.Errorf("latex2typst: \\left/\\right 后缺少定界符")
		}
		r2 := p.src[p.pos]
		switch r2 {
		case '{':
			p.pos++
			return "{", nil
		case '}':
			p.pos++
			return "}", nil
		case '|':
			p.pos++
			return "||", nil
		}
		if !isASCIILetter(r2) {
			return "", fmt.Errorf("latex2typst: 不支持的定界符 \\%c", r2)
		}
		start := p.pos
		for !p.eof() && isASCIILetter(p.src[p.pos]) {
			p.pos++
		}
		name := string(p.src[start:p.pos])
		if d, ok := latexDelimiters[name]; ok {
			return d, nil
		}
		return "", fmt.Errorf("latex2typst: 不支持的定界符 \\%s", name)
	}
	return "", fmt.Errorf("latex2typst: \\left/\\right 后需定界符，得到 %q", r)
}

// parseEnvironment \begin{env}...\end{env}：矩阵族转 mat/cases，对齐族铺开保留 & 与换行。
func (p *latexParser) parseEnvironment() (string, error) {
	name, err := p.parseRawGroup()
	if err != nil {
		return "", fmt.Errorf("latex2typst: \\begin 缺少环境名")
	}
	switch name {
	case "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "matrix", "cases",
		"array", "aligned", "align", "align*", "alignedat", "gathered", "gather", "gather*",
		"split", "equation", "equation*", "eqnarray", "eqnarray*":
	default:
		return "", fmt.Errorf("latex2typst: 不支持的环境 %s", name)
	}
	if name == "array" || name == "alignedat" {
		if _, err := p.parseRawGroup(); err != nil { // 列格式 {cc} / 列数：丢弃
			return "", fmt.Errorf("latex2typst: %s 缺少列格式参数", name)
		}
	}
	body, err := p.parseUntil(stopEnd)
	if err != nil {
		return "", err
	}
	if _, err := p.parseRawGroup(); err != nil { // \end{name}：宽松处理不校验配对
		return "", fmt.Errorf("latex2typst: \\end 缺少环境名")
	}

	switch name {
	case "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "matrix", "array":
		rows := splitMatrixRows(body)
		delim := map[string]string{
			"bmatrix": "[", "Bmatrix": "{", "vmatrix": "|", "Vmatrix": "||",
		}[name]
		return emitMat(delim, name == "matrix" || name == "array", rows), nil
	case "cases":
		rows := splitMatrixRows(body)
		var rowStrs []string
		for _, row := range rows {
			rowStrs = append(rowStrs, strings.Join(row, " & "))
		}
		return "cases(" + strings.Join(rowStrs, ", ") + ")", nil
	default: // align 家族：& 对齐与 \ 换行与 typst 数学同构，直接铺开
		return strings.Join(body, " "), nil
	}
}

// splitMatrixRows 把环境体按 \\ 切行、& 切列。
func splitMatrixRows(parts []string) [][]string {
	rows := [][]string{{}}
	for _, tok := range parts {
		switch tok {
		case `\`:
			rows = append(rows, []string{})
		case "&":
			rows[len(rows)-1] = append(rows[len(rows)-1], "")
		default:
			row := rows[len(rows)-1]
			if len(row) == 0 {
				row = append(row, tok)
			} else {
				row[len(row)-1] = strings.TrimSpace(row[len(row)-1] + " " + tok)
			}
			rows[len(rows)-1] = row
		}
	}
	// 丢弃末尾空行（\\ 结尾的源常见）
	for len(rows) > 0 && len(rows[len(rows)-1]) == 0 {
		rows = rows[:len(rows)-1]
	}
	return rows
}

// emitMat 生成 typst mat(...)：行内元素逗号分隔、行间分号分隔。
func emitMat(delim string, noDelim bool, rows [][]string) string {
	rowStrs := make([]string, 0, len(rows))
	for _, row := range rows {
		rowStrs = append(rowStrs, strings.Join(row, ", "))
	}
	head := "mat("
	if noDelim {
		head += "delim: none, "
	} else if delim != "" {
		head += fmt.Sprintf("delim: %q, ", delim)
	}
	return head + strings.Join(rowStrs, "; ") + ")"
}

// quoteTypstString 生成 typst 字符串字面量（数学模式内排印文本）。
func quoteTypstString(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	return `"` + s + `"`
}

// latexDelimiters \left/\right 可用的命名定界符。
var latexDelimiters = map[string]string{
	"langle": "⟨", "rangle": "⟩",
	"lfloor": "⌊", "rfloor": "⌋",
	"lceil": "⌈", "rceil": "⌉",
	"uparrow": "↑", "downarrow": "↓", "updownarrow": "↕",
	"lvert": "|", "rvert": "|", "lVert": "||", "rVert": "||",
}

// latexSymbols 单命令符号/函数名映射。希腊字母与多数符号直接用 unicode
// （typst 数学原生支持），大型运算符与函数名用 typst 内建名以上下标/极限排版正确。
var latexSymbols = map[string]string{
	// 希腊字母（小写）
	"alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ",
	"zeta": "ζ", "eta": "η", "theta": "θ", "iota": "ι", "kappa": "κ",
	"lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ",
	"sigma": "σ", "tau": "τ", "upsilon": "υ", "phi": "φ", "chi": "χ",
	"psi": "ψ", "omega": "ω", "omicron": "ο",
	"varepsilon": "ε", "vartheta": "ϑ", "varphi": "ϕ", "varsigma": "ς", "varrho": "ϱ",
	// 希腊字母（大写）
	"Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ",
	"Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
	// 二元运算
	"times": "×", "div": "÷", "cdot": "⋅", "ast": "∗", "star": "⋆",
	"pm": "±", "mp": "∓", "circ": "∘", "bigcirc": "○", "bullet": "•",
	"odot": "⊙", "oplus": "⊕", "ominus": "⊖", "otimes": "⊗", "oslash": "⊘",
	"cap": "∩", "cup": "∪", "setminus": "∖", "smallsetminus": "∖",
	"wedge": "∧", "land": "∧", "vee": "∨", "lor": "∨",
	"triangleleft": "◁", "triangleright": "▷",
	// 关系
	"leq": "≤", "le": "≤", "leqslant": "≤", "geq": "≥", "ge": "≥", "geqslant": "≥",
	"neq": "≠", "ne": "≠", "approx": "≈", "equiv": "≡", "approxeq": "≊",
	"sim": "∼", "simeq": "≃", "backsim": "∽", "cong": "≅", "propto": "∝",
	"ll": "≪", "gg": "≫",
	"in": "∈", "notin": "∉", "ni": "∋", "owns": "∋",
	"subset": "⊂", "supset": "⊃", "subseteq": "⊆", "supseteq": "⊇",
	"subsetneq": "⊊", "supsetneq": "⊋", "sqsubseteq": "⊑", "sqsupseteq": "⊒",
	"prec": "≺", "succ": "≻", "preceq": "≼", "succeq": "≽",
	"parallel": "∥", "nparallel": "∦", "perp": "⊥", "mid": "∣", "nmid": "∤",
	"asymp": "≍", "doteq": "≐", "vdash": "⊢", "models": "⊨",
	// 箭头
	"rightarrow": "→", "to": "→", "leftarrow": "←", "gets": "←",
	"leftrightarrow": "↔", "Rightarrow": "⇒", "Leftarrow": "⇐",
	"Leftrightarrow": "⇔", "mapsto": "↦", "longrightarrow": "⟶",
	"longleftarrow": "⟵", "Longleftrightarrow": "⟺", "Longrightarrow": "⟹", "Longleftarrow": "⟸",
	"uparrow": "↑", "downarrow": "↓", "updownarrow": "↕",
	"nearrow": "↗", "searrow": "↘", "nwarrow": "↖", "swarrow": "↙",
	"hookrightarrow": "↪", "twoheadrightarrow": "↠", "rightleftharpoons": "⇌",
	// 杂项
	"infty": "∞", "partial": "∂", "nabla": "∇", "emptyset": "∅", "varnothing": "∅",
	"forall": "∀", "exists": "∃", "nexists": "∄", "neg": "¬", "lnot": "¬",
	"because": "∵", "therefore": "∴", "angle": "∠", "measuredangle": "∠", "sphericalangle": "∢",
	"triangle": "△", "square": "□", "blacksquare": "■", "lozenge": "◊", "diamond": "⋄",
	"ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱",
	"prime": "′", "degree": "°", "hbar": "ℏ", "ell": "ℓ",
	"Re": "ℜ", "Im": "ℑ", "aleph": "ℵ", "wp": "℘",
	"S": "§", "P": "¶", "dag": "†", "dagger": "†", "ddagger": "‡",
	"checkmark": "✓",
	// 大型运算符（sum/product/integral 用 typst 内建名以上下标按极限位置排版；
	// sect.big/plus.circle.big 等修饰符不存在，其余用 unicode 直出）
	"sum": "sum", "prod": "product", "coprod": "∐",
	"bigcup": "union.big", "bigcap": "⋂",
	"int": "integral", "iint": "integral.double", "iiint": "integral.triple", "oint": "integral.cont",
	"bigoplus": "⨁", "bigotimes": "⨂",
	// 函数名（typst 数学内建，正体排印）
	"sin": "sin", "cos": "cos", "tan": "tan", "cot": "cot", "sec": "sec", "csc": "csc",
	"arcsin": "arcsin", "arccos": "arccos", "arctan": "arctan",
	"sinh": "sinh", "cosh": "cosh", "tanh": "tanh", "coth": "coth",
	"log": "log", "ln": "ln", "lg": "lg", "exp": "exp",
	"lim": "lim", "max": "max", "min": "min", "sup": "sup", "inf": "inf",
	"arg": "arg", "deg": "deg", "det": "det", "gcd": "gcd", "mod": "mod",
}
