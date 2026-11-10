// 种子文件加载（kp-*.yaml / edges*.yaml），Validate 与 diff/apply 共用。
package seed

import (
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"gopkg.in/yaml.v3"
)

// Dataset 种子目录加载结果。Point.Subject 已从文件头回填，供 diff/apply 对齐 subjects 表。
type Dataset struct {
	Points    []Point
	Edges     []Edge
	Curricula []Curriculum // 来自各教材目录的 meta.yaml；无 meta 的版本由 kp 文件头合成（Synthesized=true）
	Mappings  []Mapping    // 来自各教材目录的 mappings.yaml
	Tracks    []Track      // 来自各竞赛轨道目录的 meta.yaml（track 字段）
	Tags      []CompetitionTag
	Coverage  *CoverageManifest
}

// Load 加载 dir 下全部 kp-*.yaml / edges*.yaml / meta.yaml / mappings*.yaml / tags*.yaml
// （仅解析与回填，不做 §6 校验，校验见 Validate）。
func Load(dir string) (*Dataset, error) {
	ds := &Dataset{}
	type dirInfo struct {
		meta     *Curriculum
		track    *Track
		subjects map[string]bool
		curs     map[string]bool // kp 文件头声明的 curriculum
	}
	dirs := map[string]*dirInfo{}
	info := func(path string) *dirInfo {
		d := filepath.Dir(path)
		if dirs[d] == nil {
			dirs[d] = &dirInfo{subjects: map[string]bool{}, curs: map[string]bool{}}
		}
		return dirs[d]
	}
	var pendingMappings []struct {
		dir string
		f   mappingsFile
	}
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		base := filepath.Base(path)
		switch {
		case base == "coverage.yaml":
			if ds.Coverage != nil {
				return fmt.Errorf("multiple coverage manifests")
			}
			var manifest CoverageManifest
			if err := unmarshalFile(path, &manifest); err != nil {
				return err
			}
			ds.Coverage = &manifest
		case base == "meta.yaml":
			var m Curriculum
			if err := unmarshalFile(path, &m); err != nil {
				return err
			}
			var t Track
			if err := unmarshalFile(path, &t); err != nil {
				return err
			}
			if m.Code != "" && t.Code != "" {
				return fmt.Errorf("%s: meta.yaml 不能同时声明 curriculum 与 track", path)
			}
			if t.Code != "" {
				t.Dir = filepath.Dir(path)
				info(path).track = &t
				return nil
			}
			if m.Code == "" {
				return nil // 非教材 meta（无 curriculum 字段）忽略
			}
			m.Dir = filepath.Dir(path)
			info(path).meta = &m
		case strings.HasPrefix(base, "tags") && strings.HasSuffix(base, ".yaml"):
			var f tagsFile
			if err := unmarshalFile(path, &f); err != nil {
				return err
			}
			ds.Tags = append(ds.Tags, f.Tags...)
		case strings.HasPrefix(base, "mappings") && strings.HasSuffix(base, ".yaml"):
			var f mappingsFile
			if err := unmarshalFile(path, &f); err != nil {
				return err
			}
			pendingMappings = append(pendingMappings, struct {
				dir string
				f   mappingsFile
			}{filepath.Dir(path), f})
		case strings.HasPrefix(base, "kp-") && strings.HasSuffix(base, ".yaml"):
			var f pointsFile
			if err := unmarshalFile(path, &f); err != nil {
				return err
			}
			di := info(path)
			di.subjects[f.Subject] = true
			di.curs[f.Curriculum] = true
			for _, p := range f.Points {
				p.Subject = f.Subject
				p.Curriculum = f.Curriculum
				p.Track = f.Track
				ds.Points = append(ds.Points, p)
			}
		case strings.HasPrefix(base, "edges") && strings.HasSuffix(base, ".yaml"):
			var f edgesFile
			if err := unmarshalFile(path, &f); err != nil {
				return err
			}
			ds.Edges = append(ds.Edges, f.Edges...)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}

	// 教材版本：meta.yaml 为准（subject 取同目录 kp 文件头，或 meta 的可选 subject 字段）；
	// 仅有 kp 文件头、无 meta 的版本合成默认元信息（兼容旧种子 / 冒烟夹具）
	seen := map[string]bool{}
	dirKeys := make([]string, 0, len(dirs))
	for k := range dirs {
		dirKeys = append(dirKeys, k)
	}
	sort.Strings(dirKeys)
	owner := map[string]int{} // 目录 → ds.Curricula 下标（mappings 归属）
	for _, k := range dirKeys {
		di := dirs[k]
		if di.track != nil {
			t := *di.track
			if t.Subject == "" && len(di.subjects) == 1 {
				for sub := range di.subjects {
					t.Subject = sub
				}
			}
			ds.Tracks = append(ds.Tracks, t)
		}
		if di.meta != nil {
			c := *di.meta
			if c.Subject == "" && len(di.subjects) == 1 {
				for sub := range di.subjects {
					c.Subject = sub
				}
			}
			fillCurriculumDefaults(&c)
			ds.Curricula = append(ds.Curricula, c)
			owner[k] = len(ds.Curricula) - 1
			seen[c.Subject+"/"+c.Code] = true
		}
	}
	for _, p := range ds.Points {
		key := p.Subject + "/" + p.Curriculum
		if p.Curriculum == "" || seen[key] {
			continue
		}
		seen[key] = true
		c := Curriculum{Subject: p.Subject, Code: p.Curriculum, Synthesized: true}
		fillCurriculumDefaults(&c)
		ds.Curricula = append(ds.Curricula, c)
	}
	for _, pm := range pendingMappings {
		for _, m := range pm.f.Mappings {
			if i, ok := owner[pm.dir]; ok {
				m.Subject, m.Curriculum = ds.Curricula[i].Subject, ds.Curricula[i].Code
			}
			ds.Mappings = append(ds.Mappings, m)
		}
	}
	return ds, nil
}

func unmarshalFile(path string, v any) error {
	raw, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if err := yaml.Unmarshal(raw, v); err != nil {
		return fmt.Errorf("parse %s: %w", path, err)
	}
	return nil
}
