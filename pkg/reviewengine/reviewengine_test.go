package reviewengine_test

import (
	"encoding/json"
	"os"
	"testing"
	"time"

	"github.com/phantommatthew/mathematics/pkg/reviewengine"
)

// 用例文件是唯一权威规格；本测试直接执行它，不做二次转写。
const casesPath = "../../review_algorithm_test_cases.json"

type specFile struct {
	SpecVersion string `json:"spec_version"`
	Cases       []struct {
		ID    string `json:"id"`
		Input *struct {
			State      stateJSON `json:"state"`
			Grade      string    `json:"grade"`
			ReviewedAt string    `json:"reviewed_at"`
		} `json:"input"`
		Expected *struct {
			State        stateJSON `json:"state"`
			NextReviewAt string    `json:"next_review_at"`
		} `json:"expected"`
		Steps []struct {
			Grade               string  `json:"grade"`
			ExpectedInterval    float64 `json:"expected_interval"`
			ExpectedMastery     string  `json:"expected_mastery"`
			ExpectedConsecutive int     `json:"expected_consecutive"`
		} `json:"steps"`
		InitialState  *stateJSON `json:"initial_state"`
		FinalExpected *stateJSON `json:"final_expected"`
	} `json:"cases"`
}

type stateJSON struct {
	IntervalDays          float64 `json:"interval_days"`
	EaseFactor            float64 `json:"ease_factor"`
	ReviewCount           int     `json:"review_count"`
	LapseCount            int     `json:"lapse_count"`
	ConsecutiveRemembered int     `json:"consecutive_remembered"`
	Mastery               string  `json:"mastery"`
}

func toState(s stateJSON) reviewengine.State {
	return reviewengine.State{
		IntervalDays:          s.IntervalDays,
		EaseFactor:            s.EaseFactor,
		ReviewCount:           s.ReviewCount,
		LapseCount:            s.LapseCount,
		ConsecutiveRemembered: s.ConsecutiveRemembered,
		Mastery:               reviewengine.Mastery(s.Mastery),
	}
}

func assertState(t *testing.T, id string, got reviewengine.State, want stateJSON) {
	t.Helper()
	if got.IntervalDays != want.IntervalDays ||
		got.EaseFactor != want.EaseFactor ||
		got.ReviewCount != want.ReviewCount ||
		got.LapseCount != want.LapseCount ||
		got.ConsecutiveRemembered != want.ConsecutiveRemembered ||
		string(got.Mastery) != want.Mastery {
		t.Errorf("%s: state mismatch\n got: %+v\nwant: %+v", id, got, want)
	}
}

func TestSpecCases(t *testing.T) {
	data, err := os.ReadFile(casesPath)
	if err != nil {
		t.Fatalf("read cases: %v", err)
	}
	var spec specFile
	if err := json.Unmarshal(data, &spec); err != nil {
		t.Fatalf("parse cases: %v", err)
	}

	for _, c := range spec.Cases {
		t.Run(c.ID, func(t *testing.T) {
			if len(c.Steps) > 0 {
				// 序列回放用例
				s := toState(*c.InitialState)
				for i, step := range c.Steps {
					s = reviewengine.Schedule(s, reviewengine.Grade(step.Grade))
					if s.IntervalDays != step.ExpectedInterval ||
						string(s.Mastery) != step.ExpectedMastery ||
						s.ConsecutiveRemembered != step.ExpectedConsecutive {
						t.Fatalf("step %d mismatch: got %+v", i, s)
					}
				}
				assertState(t, c.ID+"-final", s, *c.FinalExpected)
				return
			}

			s := reviewengine.Schedule(toState(c.Input.State), reviewengine.Grade(c.Input.Grade))
			assertState(t, c.ID, s, c.Expected.State)

			reviewedAt, err := time.Parse(time.RFC3339, c.Input.ReviewedAt)
			if err != nil {
				t.Fatalf("parse reviewed_at: %v", err)
			}
			wantAt, err := time.Parse(time.RFC3339, c.Expected.NextReviewAt)
			if err != nil {
				t.Fatalf("parse next_review_at: %v", err)
			}
			if got := reviewengine.NextReviewAt(s, reviewedAt); !got.Equal(wantAt) {
				t.Errorf("%s: next_review_at = %v, want %v", c.ID, got, wantAt)
			}
		})
	}
}

// 未知 grade 兜底：不计 ReviewCount、状态原样返回（调用方漏校验时不污染统计）。
// 跨端 JSON 规格仅覆盖合法 grade，本用例为 Go 侧补充（Swift/Kotlin 应同步此语义）。
func TestUnknownGradeUnchanged(t *testing.T) {
	before := reviewengine.Initial()
	after := reviewengine.Schedule(before, reviewengine.Grade("BOGUS"))
	if after != before {
		t.Fatalf("未知 grade 不应改变状态: got %+v want %+v", after, before)
	}
	after = reviewengine.Schedule(before, "")
	if after != before {
		t.Fatalf("空 grade 不应改变状态: got %+v", after)
	}
	// 合法 grade 仍正常计数（防回归：default 分支不能吞掉正常路径）
	if got := reviewengine.Schedule(before, reviewengine.GradeForgot); got.ReviewCount != 1 {
		t.Fatalf("合法 grade 应计数, ReviewCount=%d", got.ReviewCount)
	}
}
