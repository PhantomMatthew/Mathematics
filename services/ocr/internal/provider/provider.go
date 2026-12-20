// Package provider 抽象 OCR 供应商（Mathpix、PaddleOCR、Kimi、Kimi Coding Plan、GLM）。
package provider

import "context"

// Result 识别结果：题干、LaTeX、答案/解析、错题标记、独立题目数 + AI 推荐知识点。
type Result struct {
	Text            string   `json:"text"`
	Latex           string   `json:"latex"`
	Answer          string   `json:"answer"`
	Analysis        string   `json:"analysis"`
	MistakeMarks    []string `json:"mistake_marks"`
	QuestionCount   int      `json:"question_count"`
	Questions       []Result `json:"questions,omitempty"`
	LLMIncorrect    *bool    `json:"llm_incorrect"`
	IncorrectReason string   `json:"incorrect_reason"`
	SuggestedKpIDs  []int64  `json:"suggested_kp_ids"`
}

// OcrProvider 识别一张题目图片。
type OcrProvider interface {
	Recognize(ctx context.Context, imageURL string) (*Result, error)
	// Name 记录进 ocr_tasks.result 便于核对来源与效果对比。
	Name() string
}
