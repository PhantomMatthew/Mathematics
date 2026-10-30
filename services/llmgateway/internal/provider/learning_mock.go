package provider

import (
	"encoding/json"
	"errors"
	"strings"
)

// learningChat preserves a visibly mock model identity even when a deployment
// gives its mock provider/model a name that does not contain "mock".
func (m *MockProvider) learningChat(model string, req ChatRequest) (*ChatResponse, bool, error) {
	content, handled, err := learningMockResponse(req)
	if !handled || err != nil {
		return nil, handled, err
	}
	if !m.hasModel(model) {
		return nil, true, errors.New("learning mock model is not configured")
	}
	promptBytes := 0
	for _, message := range req.Messages {
		promptBytes += len(message.Content)
	}
	return &ChatResponse{
		Content: content, Model: "mock-learning/" + model,
		Usage: Usage{PromptTokens: promptBytes/4 + 1, OutputTokens: len(content)/4 + 1},
	}, true, nil
}

// learningMockResponse is only called by MockProvider, never by a real
// provider or fallback router. Existing task routes remain unchanged.
func learningMockResponse(req ChatRequest) (string, bool, error) {
	purpose := req.Metadata["purpose"]
	if purpose != "learning_tutor_v1" && purpose != "learning_assessment_v1" {
		return "", false, nil
	}
	if req.Metadata["purpose_version"] != "1" || len(req.Messages) < 2 {
		return "", true, errors.New("invalid learning mock contract version/messages")
	}
	if req.Messages[0].Role != "system" || !strings.HasPrefix(req.Messages[0].Content, "["+purpose+"]\n") {
		return "", true, errors.New("learning mock requires the exact versioned system marker")
	}
	var schema struct {
		Type                 string                     `json:"type"`
		AdditionalProperties *bool                      `json:"additionalProperties"`
		Properties           map[string]json.RawMessage `json:"properties"`
	}
	requiredProperty := "citations"
	if purpose == "learning_assessment_v1" {
		requiredProperty = "steps"
	}
	if len(req.ResponseJSONSchema) > 16384 || json.Unmarshal([]byte(req.ResponseJSONSchema), &schema) != nil ||
		schema.Type != "object" || schema.AdditionalProperties == nil || *schema.AdditionalProperties ||
		schema.Properties[requiredProperty] == nil {
		return "", true, errors.New("learning mock requires the structured response schema")
	}
	last := req.Messages[len(req.Messages)-1].Content
	if len(last) > 400000 {
		return "", true, errors.New("learning mock input too large")
	}
	if purpose == "learning_tutor_v1" {
		var data struct {
			Sources []struct {
				Kind       string `json:"kind"`
				ID         string `json:"id"`
				QuestionID string `json:"question_id,omitempty"`
				Text       string `json:"text"`
			} `json:"sources"`
		}
		if err := json.Unmarshal([]byte(last), &data); err != nil || len(data.Sources) == 0 || len(data.Sources) > 4 {
			return "", true, errors.New("learning mock requires selected sources")
		}
		citations := []map[string]string{}
		for _, source := range data.Sources {
			citation := map[string]string{"kind": source.Kind, "id": source.ID}
			if source.QuestionID != "" {
				citation["question_id"] = source.QuestionID
			}
			citations = append(citations, citation)
		}
		raw, err := json.Marshal(map[string]any{
			"kind":        "question",
			"text":        "【MOCK 演示，非真实模型辅导】你能先说说已知条件、目标，以及准备尝试的第一步吗？",
			"uncertainty": "这是确定性演示问题，没有进行知识判断、答案推理或专家核验。",
			"citations":   citations,
		})
		return string(raw), true, err
	}
	var data struct {
		Rubric []struct {
			ID string `json:"id"`
		} `json:"rubric"`
	}
	if err := json.Unmarshal([]byte(last), &data); err != nil || len(data.Rubric) < 1 || len(data.Rubric) > 30 {
		return "", true, errors.New("learning mock requires explicit rubric")
	}
	steps := []map[string]any{}
	for _, step := range data.Rubric {
		steps = append(steps, map[string]any{
			"id": step.ID, "points": nil, "evidence": "",
			"feedback":  "【MOCK 演示】未进行真实过程判分；请人工核对转写、证据和评分标准。本步骤暂不评分。",
			"uncertain": true, "unsupported": true,
		})
	}
	raw, err := json.Marshal(map[string]any{"steps": steps})
	return string(raw), true, err
}
