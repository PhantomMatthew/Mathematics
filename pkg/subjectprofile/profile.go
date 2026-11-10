// Package subjectprofile resolves catalog subject names to configurable instructions.
package subjectprofile

import (
	"context"
	_ "embed"
	"fmt"
	"io"
	"os"
	"regexp"
	"strings"

	"github.com/google/uuid"
	"github.com/phantommatthew/mathematics/pkg/education"
	"gopkg.in/yaml.v3"
)

const (
	MathComparison   = "math"
	StrictComparison = "strict"
)

type Profile struct {
	ID                       int16  `json:"id" yaml:"id"`
	Name                     string `json:"name" yaml:"name"`
	Code                     string `json:"code" yaml:"code"`
	GenerationInstructions   string `json:"generation_instructions" yaml:"generation_instructions"`
	VerificationInstructions string `json:"verification_instructions" yaml:"verification_instructions"`
	GradingInstructions      string `json:"grading_instructions" yaml:"grading_instructions"`
	Comparison               string `json:"comparison" yaml:"comparison"`
	// PartialCredit 主观题（LLM 判分）是否按得分点给过程分；缺省 false = 整体对错。
	// 客观题与确定性比对恒为全对/全错，不受此开关影响。
	PartialCredit bool `json:"partial_credit" yaml:"partial_credit"`
}

// ResolveForCompetition 给竞赛题判分追加两条要求，不改动原档案。
func ResolveForCompetition(p Profile) Profile {
	extra := "允许使用超出课标的方法。只有在步骤明确且正确出现时才给分。"
	p.GradingInstructions = strings.TrimSpace(p.GradingInstructions + "\n" + extra)
	return p
}

type Provider interface {
	GetSubjectProfile(ctx context.Context, userID uuid.UUID, subjectID int16) (Profile, error)
}

// Registry is immutable after loading and safe for concurrent resolution.
type Registry struct {
	profiles map[string]Profile
	lookup   map[string]string
}

type configuredProfile struct {
	Profile `yaml:",inline"`
	Aliases []string `yaml:"aliases"`
}

type configuration struct {
	Profiles []configuredProfile `yaml:"profiles"`
}

//go:embed defaults.yaml
var defaults []byte

var canonicalCode = regexp.MustCompile(`^[a-z][a-z0-9_-]*$`)

// Default returns an independent registry of the embedded profiles.
func Default() *Registry {
	r, err := decode(strings.NewReader(string(defaults)))
	if err != nil {
		panic("invalid embedded subject profiles: " + err.Error())
	}
	return r
}

// Load replaces all built-in profiles with the supplied YAML configuration.
// Catalog IDs are never configured: resolution always preserves the caller's ID.
func Load(path string) (*Registry, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return decode(f)
}

func decode(reader io.Reader) (*Registry, error) {
	var config configuration
	decoder := yaml.NewDecoder(reader)
	decoder.KnownFields(true)
	if err := decoder.Decode(&config); err != nil {
		return nil, fmt.Errorf("subject profiles: %w", err)
	}
	var extra any
	if err := decoder.Decode(&extra); err != io.EOF {
		return nil, fmt.Errorf("subject profiles: expected exactly one YAML document")
	}
	if len(config.Profiles) == 0 {
		return nil, fmt.Errorf("subject profiles: at least one profile is required")
	}
	r := &Registry{profiles: make(map[string]Profile), lookup: make(map[string]string)}
	for _, entry := range config.Profiles {
		p := entry.Profile
		if !canonicalCode.MatchString(p.Code) || p.Code == "generic" {
			return nil, fmt.Errorf("subject profiles: invalid or reserved code %q", p.Code)
		}
		if p.ID != 0 {
			return nil, fmt.Errorf("subject profiles %q: catalog IDs must not be configured", p.Code)
		}
		if strings.TrimSpace(p.Name) == "" || strings.TrimSpace(p.GenerationInstructions) == "" ||
			strings.TrimSpace(p.VerificationInstructions) == "" || strings.TrimSpace(p.GradingInstructions) == "" {
			return nil, fmt.Errorf("subject profiles %q: name and all instructions are required", p.Code)
		}
		if p.Comparison != MathComparison && p.Comparison != StrictComparison {
			return nil, fmt.Errorf("subject profiles %q: unsupported comparison %q", p.Code, p.Comparison)
		}
		if _, exists := r.profiles[p.Code]; exists {
			return nil, fmt.Errorf("subject profiles: duplicate code %q", p.Code)
		}
		for _, alias := range append([]string{p.Code, p.Name}, entry.Aliases...) {
			key := metadataKey(alias)
			if key == "" {
				return nil, fmt.Errorf("subject profiles %q: empty alias", p.Code)
			}
			if _, exists := r.lookup[key]; exists {
				return nil, fmt.Errorf("subject profiles: duplicate name/code/alias %q", alias)
			}
			r.lookup[key] = p.Code
		}
		r.profiles[p.Code] = p
	}
	return r, nil
}

func metadataKey(value string) string {
	return strings.ToLower(strings.TrimSpace(value))
}

// Resolve uses only subject metadata, never catalog ID conventions or answer text.
// Unknown names (including missing metadata) use conservative generic instructions.
// The supplied ID and actual catalog name are preserved, including zero/empty values.
func (r *Registry) Resolve(id int16, name string) Profile {
	if r != nil {
		if code, ok := r.lookup[metadataKey(name)]; ok {
			p := r.profiles[code]
			p.ID, p.Name = id, name
			return p
		}

	}
	return Profile{
		ID: id, Name: name, Code: "generic", Comparison: StrictComparison,
		GenerationInstructions:   "Generate questions for the actual subject supplied in the context. Preserve subject-specific notation and answer text; do not assume mathematics.",
		VerificationInstructions: "Verify correctness using the actual subject, source evidence, and stated conditions. Preserve case, punctuation, and internal spaces; do not apply mathematical normalization.",
		GradingInstructions:      "Grade using the actual subject and stated criteria, not mathematical equivalence. Preserve case, punctuation, and internal spaces; deterministic comparison is strict after trimming outer whitespace only.",
	}
}

// ResolveForStage adds curriculum context without changing comparison or scoring policy.
func (r *Registry) ResolveForStage(id int16, name, stage string) Profile {
	p := r.Resolve(id, name)
	var guidance string
	switch stage {
	case education.Primary:
		guidance = "Primary school (grades 1-6): use concrete examples and age-appropriate language. Do not assume secondary-school algebra or advanced notation; follow the supplied knowledge points and grade."
	case education.Junior:
		guidance = "Junior secondary school (grades 7-9): follow the supplied knowledge points and grade. Explain intermediate reasoning; do not require senior-secondary prerequisites."
	case education.Senior:
		guidance = "Senior secondary school (grades 10-12): respect the supplied course scope, including required versus elective topics. Do not assume university-level prerequisites."
	default:
		return p
	}
	guidance += " Explicit question context, knowledge-point scope and requested grade take priority over this default when they differ."
	p.GenerationInstructions += "\n" + guidance
	p.VerificationInstructions += "\n" + guidance
	p.GradingInstructions += "\n" + guidance + " Accept valid alternative methods supported by the task; never penalize a learner solely for using a method from another stage."
	return p
}
