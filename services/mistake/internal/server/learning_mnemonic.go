package server

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	llmgatewayv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/learningai"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type learningMnemonicRequest struct {
	KpID            int64  `json:"kp_id"`
	Strategy        string `json:"strategy"`
	RouteID         string `json:"route_id,omitempty"`
	RequestID       string `json:"request_id,omitempty"`
	PreviewToken    string `json:"preview_token,omitempty"`
	ExternalConsent bool   `json:"external_consent,omitempty"`
}

func validMnemonicStrategy(strategy string) bool {
	switch strategy {
	case "rhyme", "chunking", "comparison", "story", "association":
		return true
	default:
		return false
	}
}

func learningMnemonicModels(ctx context.Context, llm llmgatewayv1.LLMGatewayServiceClient) ([]learningTutorModel, error) {
	if llm == nil {
		return nil, status.Error(codes.Unavailable, "learning AI is not configured")
	}
	response, err := llm.ListRoutes(ctx, &llmgatewayv1.ListRoutesRequest{})
	if err != nil {
		return nil, status.Error(codes.Unavailable, "mnemonic model routes unavailable")
	}
	for _, route := range response.Routes {
		if route.TaskType != "generate_mnemonic" {
			continue
		}
		provider, model := learningTutorModelName(route.Primary)
		if provider == "" || model == "" {
			return nil, status.Error(codes.FailedPrecondition, "mnemonic route is not configured")
		}
		items := []learningTutorModel{{RouteID: "", Label: "跟随系统设置", Provider: provider, Model: model}}
		for _, alternative := range route.Alternatives {
			provider, model := learningTutorModelName(alternative.Primary)
			if alternative.RouteId == "" || provider == "" || model == "" {
				continue
			}
			label := strings.TrimSpace(alternative.Label)
			if label == "" {
				label = alternative.Primary
			}
			items = append(items, learningTutorModel{RouteID: alternative.RouteId, Label: label, Provider: provider, Model: model})
		}
		return items, nil
	}
	return nil, status.Error(codes.FailedPrecondition, "mnemonic route is not configured")
}

func (s *MistakeServer) learningMnemonicMessages(ctx context.Context, req learningMnemonicRequest) ([]learningai.Message, *knowledgev1.MnemonicContext, error) {
	if req.KpID < 1 || !validMnemonicStrategy(req.Strategy) {
		return nil, nil, notebookInvalid("valid kp_id and mnemonic strategy required")
	}
	if s.knowledge == nil {
		return nil, nil, status.Error(codes.Unavailable, "knowledge context is not configured")
	}
	kp, err := s.knowledge.MnemonicContext(ctx, req.KpID)
	if err != nil {
		return nil, nil, err
	}
	data := map[string]any{
		"strategy": req.Strategy,
		"knowledge_point": map[string]any{
			"id": kp.Kp.Id, "code": kp.Kp.Code, "name": kp.Kp.Name, "path": kp.Path,
			"summary": kp.Summary, "formulas": kp.Formulas, "examples": kp.Examples,
			"grade_range": kp.Kp.GradeRange, "curriculum_id": kp.Kp.CurriculumId,
			"catalog_version": kp.CatalogVersion,
		},
		"requirements": "Return original learning aid content and the exact supplied source_context. Do not invent sources or review status.",
	}
	raw, _ := json.Marshal(data)
	return []learningai.Message{{Role: "system", Content: learningai.MnemonicSystem}, {Role: "user", Content: string(raw)}}, kp, nil
}

func (s *MistakeServer) learningMnemonic(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte, llm llmgatewayv1.LLMGatewayServiceClient) (json.RawMessage, error) {
	var req learningMnemonicRequest
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	messages, kp, err := s.learningMnemonicMessages(ctx, req)
	if err != nil {
		return nil, err
	}
	models, err := learningMnemonicModels(ctx, llm)
	if err != nil {
		return nil, err
	}
	model, ok := findLearningTutorModel(models, req.RouteID)
	if !ok {
		return nil, notebookInvalid("unknown mnemonic route_id")
	}
	if op == "preview" {
		return learningAIPreviewRoute(messages, req.RouteID, &model), nil
	}
	if op != "generate" {
		return nil, notebookInvalid("unknown mnemonic operation")
	}
	entityID := uuid.NewSHA1(uuid.NameSpaceOID, []byte(fmt.Sprintf("mnemonic:%d:%s", req.KpID, req.Strategy))).String()
	completion, err := s.learningAIComplete(ctx, uid, entityID, req.RequestID, learningai.MnemonicPurpose,
		req.RouteID, req.PreviewToken, req.ExternalConsent, messages, llm, func(raw []byte) error {
			_, err := learningai.ParseMnemonic(raw, learningai.MnemonicContext{
				Strategy: req.Strategy, CatalogVersion: kp.CatalogVersion,
				KpCode: kp.Kp.Code, Formulas: kp.Formulas,
			})
			return err
		})
	if err != nil {
		return nil, err
	}
	output, err := learningai.ParseMnemonic(completion.Output, learningai.MnemonicContext{
		Strategy: req.Strategy, CatalogVersion: kp.CatalogVersion, KpCode: kp.Kp.Code, Formulas: kp.Formulas,
	})
	if err != nil {
		return nil, err
	}
	assistance := map[string]any{
		"purpose_version": learningai.MnemonicPurpose,
		"provider":        completion.Provenance.Provider, "model": completion.Provenance.Model,
		"degraded": completion.Provenance.Degraded, "mock": completion.Provenance.Mock,
	}
	return notebookValue(map[string]any{
		"kp_id": req.KpID, "request_id": req.RequestID,
		"contribution": learningai.MnemonicContributionJSON(output, assistance),
		"provenance":   completion.Provenance,
	}), nil
}
