package clients_test

import (
	"testing"

	"github.com/phantommatthew/mathematics/services/ocr/internal/clients"
	"github.com/phantommatthew/mathematics/services/ocr/internal/provider"
)

func TestRecognizedContentIncludesVisibleAnswerAndAnalysis(t *testing.T) {
	incorrect := true
	content := clients.RecognizedContent("user-1/question.jpg", provider.Result{
		Text:          "求 f(x) 的零点",
		Latex:         "$f(x)=x^{2}-2x-3$",
		Answer:        "$x=-1$ 或 $x=3$",
		Analysis:      "令 $f(x)=0$ 并因式分解。",
		MistakeMarks:  []string{"circle", "red_pen"},
		QuestionCount: 2,
		LLMIncorrect:  &incorrect, IncorrectReason: "验算结果不符",
		Questions: []provider.Result{{
			Text: "第一题", Latex: "$x=1$", Answer: "1", Analysis: "解析",
			MistakeMarks: []string{"circle"}, QuestionCount: 1,
			LLMIncorrect: &incorrect, IncorrectReason: "验算结果不符",
		}, {
			Text: "第二题", Latex: "$x=2$", Answer: "2",
			QuestionCount: 1,
		}},
	})
	if content.StemText != "求 f(x) 的零点" || content.StemLatex != "$f(x)=x^{2}-2x-3$" {
		t.Fatalf("题干映射错误: %+v", content)
	}
	if content.Answer != "$x=-1$ 或 $x=3$" || content.Analysis != "令 $f(x)=0$ 并因式分解。" {
		t.Fatalf("答案/解析映射错误: %+v", content)
	}
	if len(content.Images) != 1 || content.Images[0] != "user-1/question.jpg" {
		t.Fatalf("原图映射错误: %+v", content.Images)
	}
	if len(content.MistakeMarks) != 2 || content.MistakeMarks[0] != "circle" || content.MistakeMarks[1] != "red_pen" {
		t.Fatalf("错题标记映射错误: %+v", content.MistakeMarks)
	}
	if content.QuestionCount != 2 {
		t.Fatalf("题目数量映射错误: %d", content.QuestionCount)
	}
	if len(content.Questions) != 2 || content.Questions[0].StemText != "第一题" || content.Questions[1].StemText != "第二题" {
		t.Fatalf("逐题内容映射错误: %+v", content.Questions)
	}
	if len(content.Questions[0].Images) != 1 || content.Questions[0].Images[0] != "user-1/question.jpg" {
		t.Fatalf("子题原图映射错误: %+v", content.Questions[0].Images)
	}
	if content.Questions[0].QuestionCount != 1 || len(content.Questions[0].Questions) != 0 {
		t.Fatalf("子题不应继续嵌套: %+v", content.Questions[0])
	}
	if content.LlmIncorrect == nil || !*content.LlmIncorrect || content.IncorrectReason != "验算结果不符" {
		t.Fatalf("顶层 LLM 判断映射错误: %+v", content)
	}
	if content.Questions[0].LlmIncorrect == nil || !*content.Questions[0].LlmIncorrect || content.Questions[0].IncorrectReason != "验算结果不符" {
		t.Fatalf("子题 LLM 判断映射错误: %+v", content.Questions[0])
	}
}
