package server

import (
	"strings"
	"testing"

	"github.com/google/uuid"
)

func TestNormalizeTagName(t *testing.T) {
	ok := map[string]string{
		"  易错  ":                "易错",
		"a":                     "a",
		strings.Repeat("字", 20): strings.Repeat("字", 20),
		"带 空格":                  "带 空格",
	}
	for in, want := range ok {
		if got, err := normalizeTagName(in); err != nil || got != want {
			t.Errorf("%q → %q, %v", in, got, err)
		}
	}
	bad := []string{"", "   ", strings.Repeat("字", 21), "a\nb", "a\x00b", "a\u200bb", "\xff"}
	for _, in := range bad {
		if _, err := normalizeTagName(in); err == nil || err.Code != "TAG_NAME_INVALID" {
			t.Errorf("%q 应 TAG_NAME_INVALID, got %v", in, err)
		}
	}
}

func TestNormalizeSearchQuery(t *testing.T) {
	if got, err := normalizeSearchQuery("  函数 100%  "); err != nil || got != "函数 100%" {
		t.Errorf("got %q %v", got, err)
	}
	if _, err := normalizeSearchQuery(strings.Repeat("题", 51)); err == nil {
		t.Error("51 字符应拒绝")
	}
	if _, err := normalizeSearchQuery(strings.Repeat("题", 50)); err != nil {
		t.Error("50 字符应通过")
	}
	if _, err := normalizeSearchQuery("a\x00b"); err == nil {
		t.Error("NUL 应拒绝")
	}
}

func TestParseTagFilter(t *testing.T) {
	a, b := uuid.New().String(), uuid.New().String()
	got, err := parseTagFilter(a, []string{a, b})
	if err != nil || len(got) != 2 {
		t.Fatalf("dedupe: %v %v", got, err)
	}
	if got, _ := parseTagFilter("", nil); got == nil || len(got) != 0 {
		t.Error("空过滤应返回非 nil 空切片")
	}
	if _, err := parseTagFilter("not-uuid", nil); err == nil {
		t.Error("非法 uuid 应拒绝")
	}
	many := make([]string, 11)
	for i := range many {
		many[i] = uuid.New().String()
	}
	if _, err := parseTagFilter("", many); err == nil {
		t.Error("超过 10 个应拒绝")
	}
}
