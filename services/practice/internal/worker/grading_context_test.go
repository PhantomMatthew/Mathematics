package worker

import (
	"context"
	"strings"
	"testing"

	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
)

func TestBankGradingIncludesFormulasAndCode(t *testing.T) {
	for _, withRubric := range []bool{false, true} {
		name, response := "binary", `{"is_correct":true,"comment":"ok"}`
		if withRubric {
			name, response = "rubric", `{"awarded":[true],"comment":"ok"}`
		}
		t.Run(name, func(t *testing.T) {
			llm := &fakeGraderLLM{content: response}
			g := NewGrader(nil, llm)
			content := map[string]any{
				"stem_text": "Explain the expression", "stem_latex": `x^{17}+y^{17}`,
				"part_prompt_text": "Show your reasoning", "part_prompt_latex": `x=y=2`,
				"code_blocks": []any{map[string]any{"language": "python", "caption": "Sample", "source": "print(17 ** 2)"}},
				"answer_type": "short_text", "answer": "An explanation", "analysis": "Use the expression",
			}
			if withRubric {
				content["answer_type"] = "proof"
				content["rubric"] = []any{map[string]any{"point": "Justify the expression", "score": float64(5)}}
			}
			_, err := g.gradeBank(context.Background(), subjectprofile.Profile{ID: 1, Name: "Math"}, content, "My explanation")
			if err != nil {
				t.Fatal(err)
			}
			for _, fragment := range []string{`x^{17}+y^{17}`, `x=y=2`, "print(17 ** 2)", "Show your reasoning"} {
				if strings.Count(llm.user, fragment) != 1 {
					t.Errorf("expected question fragment once: %q\n%s", fragment, llm.user)
				}
			}
		})
	}
}
