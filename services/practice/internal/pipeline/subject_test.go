package pipeline

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/phantommatthew/mathematics/services/practice/internal/prompts"
)

func TestPipelineSubjectRouting(t *testing.T) {
	for _, name := range []string{"数学", "语文", "英语", "物理", "化学", "历史"} {
		t.Run(name, func(t *testing.T) {
			v := prompts.Variant{Stem: "独立的新题干", Answer: "Answer", Solution: "完整解答"}
			llm := &fakeLLM{genResponse: genResponse(v), verifyAnswers: map[string]string{v.Stem: v.Answer}}
			store := &fakeStore{template: testTemplate}
			mistake := fakeMistakes{subjectID: 73, content: []byte(`{"stem_text":"原题"}`)}
			p := New(store, llm, mistake, nil).WithSubjectProvider(fakeSubjects{name: name})
			if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
				t.Fatal(err)
			}
			if !store.done || len(store.problems) != 1 {
				t.Fatalf("generation not completed: %+v", store)
			}
			for _, task := range []string{"generate_variant", "verify_answer"} {
				if !strings.Contains(llm.systems[task], name) {
					t.Errorf("%s used wrong subject prompt: %s", task, llm.systems[task])
				}
			}
			if name != "数学" && store.templateQuery.ID != "subject_variant" {
				t.Errorf("legacy nonmath task selected %q", store.templateQuery.ID)
			}
			if store.templateQuery.SubjectID.Int16 != 73 || store.problems[0].SubjectID.Int16 != 73 {
				t.Fatal("arbitrary subject ID was not preserved")
			}
			if llm.lastExclude != "deepseek" {
				t.Fatal("subject routing weakened provider exclusion")
			}
		})
	}
}

func TestPipelineStrictVerificationAndArbitration(t *testing.T) {
	v := prompts.Variant{Stem: "写出钴的元素符号", Answer: "Co", Solution: "钴的元素符号是 Co"}
	llm := &fakeLLM{
		genResponse: genResponse(v), verifyAnswers: map[string]string{v.Stem: "CO"},
		arbAnswers: map[string]string{v.Stem: "CO"},
	}
	store := &fakeStore{template: testTemplate}
	p := New(store, llm, fakeMistakes{subjectID: 52, content: []byte(`{"stem_text":"元素符号"}`)}, nil).
		WithSubjectProvider(fakeSubjects{name: "化学"})
	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	if !store.retried || len(store.problems) != 0 {
		t.Fatal("chemical case mismatch must not pass verification/arbitration")
	}
	if !strings.Contains(llm.systems["arbitration"], "化学") {
		t.Fatal("arbitration lost subject context")
	}
}

func TestPipelineRejectsWrongTemplateOrMissingSubject(t *testing.T) {
	t.Run("wrong subject template", func(t *testing.T) {
		template := testTemplate
		template.SubjectID = pgtype.Int2{Int16: 99, Valid: true}
		store := &fakeStore{template: template}
		llm := &fakeLLM{}
		p := newTestPipeline(store, llm, testMistake, nil)
		if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
			t.Fatal(err)
		}
		if !store.failed || len(llm.systems) != 0 {
			t.Fatal("wrong-subject template reached the model")
		}
	})
	t.Run("subject service unavailable", func(t *testing.T) {
		store := &fakeStore{template: testTemplate}
		llm := &fakeLLM{}
		p := New(store, llm, testMistake, nil).WithSubjectProvider(fakeSubjects{err: errors.New("unavailable")})
		if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
			t.Fatal(err)
		}
		if !store.retried || len(llm.systems) != 0 {
			t.Fatal("missing subject must retry, not fall back to math")
		}
	})
}
