// Package provider 抽象 OCR 供应商（ARCHITECTURE.md §2：Mathpix 公式 + 云厂商通用 OCR +
// 自托管 PaddleOCR sidecar 开源替代/私有化通道）。
package provider

import "context"

// Result 识别结果：纯文本 + LaTeX + AI 推荐知识点（写回 mistake_kps.confirmed=false）。
type Result struct {
	Text           string  `json:"text"`
	Latex          string  `json:"latex"`
	SuggestedKpIDs []int64 `json:"suggested_kp_ids"`
}

// OcrProvider 识别一张题目图片。
type OcrProvider interface {
	Recognize(ctx context.Context, imageURL string) (*Result, error)
	// Name 记录进 ocr_tasks.result 便于核对来源与效果对比。
	Name() string
}
