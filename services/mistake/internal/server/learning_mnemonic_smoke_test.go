package server

import (
	"context"
	"strings"
	"testing"

	"github.com/google/uuid"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	llmgatewayv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type learningMnemonicSmokeKnowledge struct {
	context *knowledgev1.MnemonicContext
}

func (k learningMnemonicSmokeKnowledge) MnemonicContext(context.Context, int64) (*knowledgev1.MnemonicContext, error) {
	return k.context, nil
}

func learningMnemonicSmokeContext() *knowledgev1.MnemonicContext {
	return &knowledgev1.MnemonicContext{
		Kp:      &knowledgev1.KnowledgePoint{Id: 42, Code: "math.test", Name: "平方差公式"},
		Summary: "两数平方的差", Formulas: []string{"a^2-b^2=(a+b)(a-b)"},
		Path: "数学 / 代数 / 平方差公式", CatalogVersion: 7,
	}
}

func learningMnemonicSmokeOutput() string {
	return string(notebookValue(map[string]any{
		"source_title": "原创整理", "license": "original",
		"mnemonic": map[string]any{
			"title": "平方差助记", "strategy": "rhyme",
			"lines":          []any{map[string]any{"text": "平方差，和乘差", "meaning": "两数平方的差等于和与差的乘积", "formula_anchors": []string{"a^2-b^2=(a+b)(a-b)"}}},
			"cautions":       []string{"注意两项的位置"},
			"recall_cards":   []any{map[string]any{"kind": "reconstruct", "cue": "写出平方差公式", "answer": "a^2-b^2=(a+b)(a-b)"}},
			"source_context": map[string]any{"catalog_version": 7, "kp_code": "math.test", "formulas": []string{"a^2-b^2=(a+b)(a-b)"}},
		},
	}))
}

func TestLearningMnemonicPreviewGenerateAndValidationSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := sessionTestContext(f.owner, uuid.New())
	client := &learningAISmokeClient{content: learningMnemonicSmokeOutput()}
	f.s.WithLearningAI(client).WithMnemonicKnowledge(learningMnemonicSmokeKnowledge{context: learningMnemonicSmokeContext()})
	preview := f.must(ctx, "learning.mnemonic.preview", map[string]any{"kp_id": 42, "strategy": "rhyme"})
	if len(client.requests) != 0 || preview["provider"] != "service-smoke-mock" || !strings.Contains(string(notebookValue(preview["messages"])), "a^2-b^2") {
		t.Fatalf("unsafe mnemonic preview: %+v", preview)
	}
	requestID := uuid.NewString()
	if _, err := f.call(ctx, "learning.mnemonic.generate", map[string]any{
		"kp_id": 42, "strategy": "rhyme", "request_id": requestID,
		"preview_token": preview["preview_token"], "external_consent": false,
	}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("generation without consent: %v", err)
	}
	request := map[string]any{
		"kp_id": 42, "strategy": "rhyme", "request_id": requestID,
		"preview_token": preview["preview_token"], "external_consent": true,
	}
	generated := f.must(ctx, "learning.mnemonic.generate", request)
	if len(client.requests) != 1 || client.requests[0].TaskType != llmgatewayv1.TaskType_GENERATE_MNEMONIC ||
		client.requests[0].Temperature != 0.6 || generated["provenance"].(map[string]any)["mock"] != true {
		t.Fatalf("invalid mnemonic generation: %+v", generated)
	}
	contribution := generated["contribution"].(map[string]any)
	if contribution["license"] != "original" || contribution["mnemonic"] == nil {
		t.Fatalf("missing governed contribution: %+v", contribution)
	}
	_ = f.must(ctx, "learning.mnemonic.generate", request)
	if len(client.requests) != 1 {
		t.Fatal("stable request regenerated")
	}
	client.content = strings.Replace(learningMnemonicSmokeOutput(), "a^2-b^2=(a+b)(a-b)", "a^2+b^2", 1)
	freshPreview := f.must(ctx, "learning.mnemonic.preview", map[string]any{"kp_id": 42, "strategy": "rhyme"})
	if _, err := f.call(ctx, "learning.mnemonic.generate", map[string]any{
		"kp_id": 42, "strategy": "rhyme", "request_id": uuid.NewString(),
		"preview_token": freshPreview["preview_token"], "external_consent": true,
	}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("invalid formula anchor accepted: %v", err)
	}
}
