package main

import (
	"testing"

	"github.com/phantommatthew/mathematics/services/llmgateway/internal/router"
)

func TestApplyRouteConfig(t *testing.T) {
	rt := router.New(nil, router.Config{Routes: map[string]router.Route{
		"generate_variant": {Primary: router.ModelRef{Provider: "old", Model: "old-model"}},
	}})
	valid := `routes:
  generate_variant:
    primary: { provider: new, model: new-model }
    fallback: { provider: backup, model: backup-model }
    alternatives:
      glm:
        label: GLM
        primary: { provider: glm, model: glm-5.4 }
`
	if err := applyRouteConfig(rt, valid); err != nil {
		t.Fatalf("apply valid routes: %v", err)
	}
	got, ok := rt.Route("generate_variant")
	if !ok || got.Primary.Provider != "new" || got.Fallback.Model != "backup-model" {
		t.Fatalf("unexpected routes: %+v, %v", got, ok)
	}
	alternative, ok := rt.SelectedRoute("generate_variant", "glm")
	if !ok || alternative.Label != "GLM" || alternative.Primary.Model != "glm-5.4" {
		t.Fatalf("unexpected named route: %+v, %v", alternative, ok)
	}

	invalid := `routes:
  generate_variant:
    primary: { provider: "", model: broken }
`
	if err := applyRouteConfig(rt, invalid); err == nil {
		t.Fatal("expected invalid route rejection")
	}
	got, _ = rt.Route("generate_variant")
	if got.Primary.Provider != "new" || got.Fallback.Model != "backup-model" {
		t.Fatalf("invalid update replaced active routes: %+v", got)
	}
}

func TestApplyRouteConfigRejectsEmptyAndMalformed(t *testing.T) {
	for name, raw := range map[string]string{
		"empty":                        "routes: {}\n",
		"malformed":                    "routes: [\n",
		"missing":                      "listen: 127.0.0.1:9100\n",
		"bad alternative ID":           "routes:\n  learning_tutor:\n    primary: {provider: kimi, model: k3}\n    alternatives:\n      '../glm': {primary: {provider: glm, model: glm-5.4}}\n",
		"missing alternative provider": "routes:\n  learning_tutor:\n    primary: {provider: kimi, model: k3}\n    alternatives:\n      glm: {primary: {provider: '', model: glm-5.4}}\n",
	} {
		t.Run(name, func(t *testing.T) {
			rt := router.New(nil, router.Config{})
			if err := applyRouteConfig(rt, raw); err == nil {
				t.Fatal("expected config rejection")
			}
		})
	}
}
