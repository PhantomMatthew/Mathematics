package subjectprofile

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/google/uuid"
)

func configFile(t *testing.T, data string) string {
	t.Helper()
	path := filepath.Join(".", ".subjectprofile-test-"+uuid.NewString()+".yaml")
	if err := os.WriteFile(path, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := os.Remove(path); err != nil {
			t.Error(err)
		}
	})
	return path
}

func TestResolveActualCatalogMetadata(t *testing.T) {
	r := Default()
	for _, tt := range []struct {
		id         int16
		name, code string
		comparison string
	}{
		{271, "数学", "math", MathComparison},
		{16, " MATHEMATICS ", "math", MathComparison},
		{1, "English", "english", StrictComparison},
		{72, "英文", "english", StrictComparison},
		{33, "语文", "chinese", StrictComparison},
		{44, "Physics", "physics", StrictComparison},
		{55, "化学", "chemistry", StrictComparison},
		{1, "音乐", "music", StrictComparison},
		{1, "未配置学科", "generic", StrictComparison},
		{2, "历史", "history", StrictComparison},
		{3, "生物学", "biology", StrictComparison},
		{4, "地理", "geography", StrictComparison},
		{5, "思想政治", "politics", StrictComparison},
		{6, "小学科学", "science", StrictComparison},
		{7, "小学美术", "art", StrictComparison},
		{8, "体育", "pe", StrictComparison},
		{9, "高中信息技术", "information", StrictComparison},
		{10, "劳动教育", "labour", StrictComparison},
		{11, "高中通用技术", "technology", StrictComparison},
		{12, "研究性学习", "inquiry", StrictComparison},
		{0, "", "generic", StrictComparison},
		{0, "数学", "math", MathComparison},
	} {
		p := r.Resolve(tt.id, tt.name)
		if p.ID != tt.id || p.Name != tt.name || p.Code != tt.code || p.Comparison != tt.comparison {
			t.Errorf("Resolve(%d, %q) = %+v", tt.id, tt.name, p)
		}
		if p.GenerationInstructions == "" || p.VerificationInstructions == "" || p.GradingInstructions == "" {
			t.Errorf("missing instructions for %q", tt.name)
		}
	}
	if p := (*Registry)(nil).Resolve(1, "数学"); p.Code != "generic" || p.Comparison != StrictComparison {
		t.Fatalf("nil registry must fail conservatively: %+v", p)
	}
}

const customConfig = `profiles:
  - code: literature
    name: 文学
    aliases: [Literary Studies]
    comparison: strict
    generation_instructions: Generate from the provided text.
    verification_instructions: Check evidence.
    grading_instructions: Assess meaning.
`

func TestLoadReplacesBuiltins(t *testing.T) {
	r, err := Load(configFile(t, customConfig))
	if err != nil {
		t.Fatal(err)
	}
	p := r.Resolve(201, " literary STUDIES ")
	if p.Code != "literature" || p.ID != 201 || p.Name != " literary STUDIES " {
		t.Fatalf("configured alias not resolved: %+v", p)
	}
	if p := r.Resolve(1, "数学"); p.Code != "generic" || p.Comparison != StrictComparison {
		t.Fatalf("configuration must replace builtins: %+v", p)
	}
	if _, err := Load("missing-" + uuid.NewString() + ".yaml"); err == nil {
		t.Fatal("missing config must fail")
	}
}

func TestInvalidConfiguration(t *testing.T) {
	for name, data := range map[string]string{
		"empty":                  "",
		"empty profiles":         "profiles: []",
		"malformed":              "profiles: [",
		"unknown field":          strings.Replace(customConfig, "    comparison:", "    unexpected:", 1),
		"unsupported comparison": strings.Replace(customConfig, "comparison: strict", "comparison: fuzzy", 1),
		"empty instructions":     strings.Replace(customConfig, "Check evidence.", "''", 1),
		"empty name":             strings.Replace(customConfig, "name: 文学", "name: ' '", 1),
		"invalid code":           strings.Replace(customConfig, "code: literature", "code: Literature", 1),
		"reserved code":          strings.Replace(customConfig, "code: literature", "code: generic", 1),
		"fabricated ID":          strings.Replace(customConfig, "    name:", "    id: 1\n    name:", 1),
		"duplicate alias":        strings.Replace(customConfig, "[Literary Studies]", "[Literary Studies, ' literary STUDIES ']", 1),
		"code alias collision":   strings.Replace(customConfig, "[Literary Studies]", "[LITERATURE]", 1),
		"empty alias":            strings.Replace(customConfig, "[Literary Studies]", "[' ']", 1),
		"duplicate code":         customConfig + strings.TrimPrefix(customConfig, "profiles:\n"),
		"cross profile alias": customConfig + strings.ReplaceAll(
			strings.ReplaceAll(strings.TrimPrefix(customConfig, "profiles:\n"), "literature", "reading"), "文学", "阅读"),
		"multiple documents": customConfig + "\n---\nprofiles: []",
	} {
		t.Run(name, func(t *testing.T) {
			if _, err := Load(configFile(t, data)); err == nil {
				t.Fatal("invalid configuration accepted")
			}
		})
	}
}

func TestPartialCreditPolicy(t *testing.T) {
	r := Default()
	for name, want := range map[string]bool{"数学": false, "语文": true, "英语": true, "物理": true, "化学": true, "历史": true, "音乐": true, "美术": true, "体育": true, "信息技术": true, "劳动": true, "通用技术": true, "综合实践": true, "未配置学科": false} {
		if got := r.Resolve(1, name).PartialCredit; got != want {
			t.Errorf("%s partial_credit = %v, want %v", name, got, want)
		}

	}
	// 旧版自定义配置不含 partial_credit：仍可加载且默认关闭
	old, err := Load(configFile(t, customConfig))
	if err != nil {
		t.Fatal(err)
	}
	if old.Resolve(201, "literary studies").PartialCredit {
		t.Fatal("omitted partial_credit must default to false")
	}
	on, err := Load(configFile(t, strings.Replace(customConfig, "comparison: strict", "comparison: strict\n    partial_credit: true", 1)))
	if err != nil {
		t.Fatal(err)
	}
	if !on.Resolve(201, "literary studies").PartialCredit {
		t.Fatal("configured partial_credit lost")
	}
}
