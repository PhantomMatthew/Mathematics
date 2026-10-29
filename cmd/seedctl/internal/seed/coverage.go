package seed

import (
	"fmt"
	"sort"
)

type CoverageRequirement struct {
	Subject             string `yaml:"subject" json:"subject"`
	Curriculum          string `yaml:"curriculum" json:"curriculum"`
	GradeMin            int    `yaml:"grade_min" json:"grade_min"`
	GradeMax            int    `yaml:"grade_max" json:"grade_max"`
	MinConceptsPerGrade int    `yaml:"min_concepts_per_grade" json:"min_concepts_per_grade"`
	Notes               string `yaml:"notes" json:"notes,omitempty"`
}

type CoverageManifest struct {
	Scope     string                `yaml:"scope" json:"scope"`
	Curricula []CoverageRequirement `yaml:"curricula" json:"curricula"`
}

type CoverageEntry struct {
	CoverageRequirement
	Concepts      int         `json:"concepts"`
	ByGrade       map[int]int `json:"by_grade"`
	MissingGrades []int       `json:"missing_grades"`
	ReviewStatus  string      `json:"review_status"`
}

type CoverageReport struct {
	Scope      string          `json:"scope"`
	Disclaimer string          `json:"disclaimer"`
	Curricula  []CoverageEntry `json:"curricula"`
	Errors     []string        `json:"errors"`
}

func ReportCoverage(ds *Dataset) CoverageReport {
	out := CoverageReport{
		Disclaimer: "结构和年级覆盖不代表教材内容完整或教师审核通过。",
		Curricula:  []CoverageEntry{}, Errors: []string{},
	}
	if ds.Coverage == nil {
		out.Errors = append(out.Errors, "缺少 coverage.yaml 覆盖声明")
		return out
	}
	out.Scope = ds.Coverage.Scope
	if out.Scope == "" || len(ds.Coverage.Curricula) == 0 {
		out.Errors = append(out.Errors, "覆盖声明须包含范围说明和课程要求")
	}
	curricula := make(map[string]Curriculum)
	for _, c := range ds.Curricula {
		curricula[c.Subject+"/"+c.Code] = c
	}
	seen := make(map[string]bool)
	for _, req := range ds.Coverage.Curricula {
		key := req.Subject + "/" + req.Curriculum
		entry := CoverageEntry{CoverageRequirement: req, ByGrade: make(map[int]int), MissingGrades: []int{}}
		c, ok := curricula[key]
		if !ok {
			out.Errors = append(out.Errors, "覆盖声明引用不存在的教材 "+key)
		} else {
			m := c.metadata()
			entry.ReviewStatus = m.ReviewStatus
			if req.GradeMin < m.GradeMin || req.GradeMax > m.GradeMax {
				out.Errors = append(out.Errors, "覆盖声明超出教材适用年级 "+key)
			}
		}
		if seen[key] || req.GradeMin < 1 || req.GradeMax > 12 || req.GradeMin > req.GradeMax || req.MinConceptsPerGrade < 1 {
			out.Errors = append(out.Errors, "覆盖声明重复或年级/概念下限非法 "+key)
		}
		seen[key] = true
		for _, p := range ds.Points {
			if p.Subject != req.Subject || p.Curriculum != req.Curriculum || p.Level != 3 || p.Deprecated || len(p.GradeRange) != 2 {
				continue
			}
			if p.GradeRange[0] < 1 || p.GradeRange[1] > 12 || p.GradeRange[0] > p.GradeRange[1] {
				out.Errors = append(out.Errors, "概念年级范围非法 "+p.Code)
				continue
			}
			entry.Concepts++
			for grade := p.GradeRange[0]; grade <= p.GradeRange[1]; grade++ {
				entry.ByGrade[grade]++
			}
		}
		if req.GradeMin >= 1 && req.GradeMax <= 12 {
			for grade := req.GradeMin; grade <= req.GradeMax; grade++ {
				if entry.ByGrade[grade] < req.MinConceptsPerGrade {
					entry.MissingGrades = append(entry.MissingGrades, grade)
					out.Errors = append(out.Errors, fmt.Sprintf("覆盖 %s 年级 %d 概念不足：%d < %d", key, grade, entry.ByGrade[grade], req.MinConceptsPerGrade))
				}
			}
		}
		out.Curricula = append(out.Curricula, entry)
	}
	sort.Slice(out.Curricula, func(i, j int) bool {
		a, b := out.Curricula[i], out.Curricula[j]
		return a.Subject+"/"+a.Curriculum < b.Subject+"/"+b.Curriculum
	})
	sort.Strings(out.Errors)
	return out
}
