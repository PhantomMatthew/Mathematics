package server

import (
	"context"
	"strings"

	llmgatewayv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type learningTutorModel struct {
	RouteID  string `json:"route_id"`
	Label    string `json:"label"`
	Provider string `json:"provider"`
	Model    string `json:"model"`
}

func learningTutorModels(ctx context.Context, llm llmgatewayv1.LLMGatewayServiceClient) ([]learningTutorModel, error) {
	if llm == nil {
		return nil, status.Error(codes.Unavailable, "learning AI is not configured")
	}
	response, err := llm.ListRoutes(ctx, &llmgatewayv1.ListRoutesRequest{})
	if err != nil {
		return nil, status.Error(codes.Unavailable, "tutor model routes unavailable")
	}
	for _, route := range response.Routes {
		if route.TaskType != "learning_tutor" {
			continue
		}
		provider, model := learningTutorModelName(route.Primary)
		if provider == "" || model == "" {
			return nil, status.Error(codes.FailedPrecondition, "learning tutor route is not configured")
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
	return nil, status.Error(codes.FailedPrecondition, "learning tutor route is not configured")
}

func learningTutorModelName(primary string) (string, string) {
	provider, model, ok := strings.Cut(primary, "/")
	if !ok || strings.TrimSpace(provider) == "" || strings.TrimSpace(model) == "" {
		return "", ""
	}
	return provider, model
}

func findLearningTutorModel(items []learningTutorModel, routeID string) (learningTutorModel, bool) {
	for _, item := range items {
		if item.RouteID == routeID {
			return item, true
		}
	}
	return learningTutorModel{}, false
}
