// Package clients 跨服务 gRPC 客户端适配。
package clients

import (
	"context"
	"fmt"

	"github.com/google/uuid"
	"google.golang.org/grpc"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/services/ocr/internal/provider"
)

// OcrResultWriter 适配 mistake-svc：OCR 识别结果回写
// （mistake.recognized MQ 事件的补偿通道，ARCHITECTURE.md §5.2）。
type OcrResultWriter struct {
	cli  mistakev1.MistakeServiceClient
	auth *auth.Manager
}

func NewOcrResultWriter(addr string, authMgr *auth.Manager) (*OcrResultWriter, error) {
	conn, err := grpcx.Dial(addr)
	if err != nil {
		return nil, fmt.Errorf("dial mistake-svc: %w", err)
	}
	return &OcrResultWriter{cli: mistakev1.NewMistakeServiceClient(conn), auth: authMgr}, nil
}

// NewOcrResultWriterFromConn 测试用：注入已有连接（如 bufconn）；无 authMgr 时回退 x-user-id。
func NewOcrResultWriterFromConn(cc grpc.ClientConnInterface, authMgr *auth.Manager) *OcrResultWriter {
	return &OcrResultWriter{cli: mistakev1.NewMistakeServiceClient(cc), auth: authMgr}
}

// Apply 服务间调用以内部令牌代行任务属主用户身份。
func (w *OcrResultWriter) Apply(ctx context.Context, userID uuid.UUID, mistakeID string, r *mistakev1.ApplyOcrResultRequest) error {
	ctx = w.auth.AppendInternalCall(ctx, "ocr-svc", "mistake", userID)
	r.MistakeId = mistakeID
	_, err := w.cli.ApplyOcrResult(ctx, r)
	return err
}

// RecognizedContent 把 provider 结果组装为 ProblemContent（原图和可见错题标记一并保留）。
func RecognizedContent(imageURL string, result provider.Result) *commonv1.ProblemContent {
	content := &commonv1.ProblemContent{
		StemText:        result.Text,
		StemLatex:       result.Latex,
		Images:          []string{imageURL},
		Answer:          result.Answer,
		Analysis:        result.Analysis,
		MistakeMarks:    result.MistakeMarks,
		QuestionCount:   int32(result.QuestionCount),
		LlmIncorrect:    result.LLMIncorrect,
		IncorrectReason: result.IncorrectReason,
	}
	for _, question := range result.Questions {
		content.Questions = append(content.Questions, &commonv1.ProblemContent{
			StemText:        question.Text,
			StemLatex:       question.Latex,
			Images:          []string{imageURL},
			Answer:          question.Answer,
			Analysis:        question.Analysis,
			MistakeMarks:    question.MistakeMarks,
			QuestionCount:   1,
			LlmIncorrect:    question.LLMIncorrect,
			IncorrectReason: question.IncorrectReason,
		})
	}
	return content
}
