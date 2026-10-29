package study

import (
	"fmt"
	"sort"
	"time"
)

type Candidate struct {
	ID          string
	Wrong       int
	Recurrences int
	Lapses      int
	LastReview  *time.Time
}

type Task struct {
	ID               string `json:"id"`
	Date             string `json:"date"`
	MistakeID        string `json:"mistake_id"`
	EstimatedMinutes int    `json:"estimated_minutes"`
	Status           string `json:"status"`
}

type Schedule struct {
	Tasks       []Task   `json:"tasks"`
	Unscheduled []string `json:"unscheduled"`
	Warnings    []string `json:"warnings"`
}

func Build(now time.Time, deadline string, dailyMinutes, questionMinutes int, candidates []Candidate) (Schedule, error) {
	out := Schedule{Tasks: []Task{}, Unscheduled: []string{}, Warnings: []string{}}
	end, err := time.ParseInLocation("2006-01-02", deadline, now.Location())
	today := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location())
	if err != nil || end.Before(today) || end.After(today.AddDate(0, 0, 730)) {
		return out, fmt.Errorf("exam_date must be today through the next 730 days")
	}
	if dailyMinutes < 5 || dailyMinutes > 240 || questionMinutes < 1 || questionMinutes > 60 || questionMinutes > dailyMinutes {
		return out, fmt.Errorf("invalid daily or per-question time budget")
	}
	ranked := append([]Candidate(nil), candidates...)
	score := func(c Candidate) int {
		value := c.Wrong*10 + c.Recurrences*20 + c.Lapses*2
		if c.LastReview == nil {
			return value + 30
		}
		days := int(now.Sub(*c.LastReview).Hours() / 24)
		if days > 90 {
			days = 90
		}
		if days > 0 {
			value += days
		}
		return value
	}
	sort.SliceStable(ranked, func(i, j int) bool {
		a, b := score(ranked[i]), score(ranked[j])
		if a != b {
			return a > b
		}
		return ranked[i].ID < ranked[j].ID
	})
	date, used := today, 0
	for _, c := range ranked {
		if used+questionMinutes > dailyMinutes {
			date, used = date.AddDate(0, 0, 1), 0
		}
		if date.After(end) {
			out.Unscheduled = append(out.Unscheduled, c.ID)
			continue
		}
		out.Tasks = append(out.Tasks, Task{
			ID: c.ID, Date: date.Format("2006-01-02"), MistakeID: c.ID,
			EstimatedMinutes: questionMinutes, Status: "pending",
		})
		used += questionMinutes
	}
	if len(out.Unscheduled) > 0 {
		out.Warnings = append(out.Warnings, "时间预算不足，部分题目未排入；请调整范围、截止日期或每日时长。")
	}
	if len(out.Tasks) == 0 && len(out.Unscheduled) == 0 {
		out.Warnings = append(out.Warnings, "当前范围没有可安排的活跃错题。")
	}
	return out, nil
}
