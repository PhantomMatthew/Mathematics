package grading

import (
	"testing"

	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
)

func TestNormalize(t *testing.T) {
	cases := []struct{ in, want string }{
		{"A", "a"},
		{"答案：B", "b"},
		{"答案:B", "b"},
		{"  x = 2  ", "x=2"},
		{"ＡＢ", "ab"},    // 全角字母转半角
		{"２", "2"},      // 全角数字
		{"x=2。", "x=2"}, // 尾部句号
		{"Answer: C", "c"},
	}
	for _, c := range cases {
		if got := Normalize(c.in); got != c.want {
			t.Errorf("Normalize(%q) = %q, want %q", c.in, got, c.want)
		}
	}
}

func TestEqual(t *testing.T) {
	if !Equal("答案：A", "a") {
		t.Error("答案：A 应等于 a")
	}
	if Equal("A", "B") {
		t.Error("A 不应等于 B")
	}
}

func TestIsObjective(t *testing.T) {
	if !IsObjective("A") {
		t.Error("选项字母应为客观题")
	}
	if IsObjective("这道题需要分类讨论：当 a>0 时……当 a<0 时……结论如下所示") {
		t.Error("长文本应为主观题")
	}
}

func TestSubjectSensitiveAnswers(t *testing.T) {
	for _, name := range []string{"语文", "英语", "物理", "化学", "历史"} {
		profile := subjectprofile.Default().Resolve(51, name)
		for _, answers := range [][2]string{{"Co", "CO"}, {"Polish", "polish"}, {"a b", "ab"}, {"Let's eat.", "Lets eat"}} {
			if EqualFor(profile, answers[0], answers[1], false) {
				t.Errorf("%s incorrectly equated %q and %q", name, answers[0], answers[1])
			}
		}
		if !EqualFor(profile, " Co ", "Co", false) {
			t.Errorf("%s should tolerate surrounding whitespace", name)
		}
		if CanAutoGrade(profile, "Co", nil) || CanAutoGrade(profile, "a", nil) {
			t.Errorf("%s short text answers must go through subject-aware grading", name)
		}
		if !CanAutoGrade(profile, "B", []string{"A", "B"}) || !EqualFor(profile, "答案：b", "B", true) {
			t.Errorf("%s explicit option answers should retain automatic grading", name)
		}
	}
	math := subjectprofile.Default().Resolve(83, "数学")
	if !CanAutoGrade(math, "x=2", nil) || !EqualFor(math, "答案：x = 2。", "x=2", false) {
		t.Fatal("legacy math normalization changed")
	}
}
