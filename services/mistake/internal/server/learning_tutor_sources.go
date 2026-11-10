package server

import (
	"context"
	"encoding/json"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/phantommatthew/mathematics/services/mistake/internal/learningai"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type learningAISourceEvidence struct {
	Text          string
	Images        []string
	OCRText       string
	OCRApplied    bool
	OCRProvenance *learningAIOCRProvenance
}

type learningAIOCRProvenance struct {
	Source               string `json:"source"`
	Provider             string `json:"provider"`
	Mock                 *bool  `json:"mock"`
	Degraded             *bool  `json:"degraded"`
	HandwritingValidated bool   `json:"handwriting_validated"`
}

func learningAISource(ctx context.Context, tx pgx.Tx, uid uuid.UUID, source learningai.Source) (learningAISourceEvidence, error) {
	var out learningAISourceEvidence
	if _, err := priorityUUID(source.ID); err != nil {
		return out, err
	}
	if source.QuestionID != "" {
		if _, err := priorityUUID(source.QuestionID); err != nil {
			return out, err
		}
		if source.Kind != "paper" {
			return out, notebookInvalid("question_id is only valid for paper sources")
		}
	}
	switch source.Kind {
	case "mistake":
		var raw []byte
		if err := tx.QueryRow(ctx, `SELECT content,ocr_result_applied FROM mistakes
			WHERE id=$1 AND user_id=$2 AND deleted_at IS NULL FOR SHARE`, source.ID, uid).Scan(&raw, &out.OCRApplied); err != nil {
			return out, err
		}
		var content struct {
			StemText string   `json:"stem_text"`
			Material string   `json:"material"`
			Images   []string `json:"images"`
		}
		if err := json.Unmarshal(raw, &content); err != nil {
			return out, err
		}
		out.Text = content.StemText + "\n" + content.Material
		out.Images = content.Images
		if out.OCRApplied {
			// Only the existing pipeline's persisted result is an OCR original.
			// A user-editable content.stem_text/recognized field is not proof of OCR.
			var result []byte
			var image string
			err := tx.QueryRow(ctx, `SELECT result,image_url FROM ocr_tasks WHERE mistake_id=$1
				AND user_id=$2 AND status='DONE' AND result IS NOT NULL ORDER BY id DESC LIMIT 1`,
				source.ID, uid).Scan(&result, &image)
			if err != nil && err != pgx.ErrNoRows {
				return out, err
			}
			if err == nil {
				var task struct {
					Text     string `json:"text"`
					Provider string `json:"provider"`
				}
				matchingImage := false
				for _, current := range out.Images {
					if strings.TrimPrefix(current, "/uploads/dev/") == strings.TrimPrefix(image, "/uploads/dev/") {
						matchingImage = true
					}
				}
				if json.Unmarshal(result, &task) == nil && matchingImage &&
					learningai.Bounded(task.Text, 12000) && len(task.Provider) <= 200 {
					out.OCRText = task.Text
					var mock *bool
					switch strings.ToLower(task.Provider) {
					case "mock":
						value := true
						mock = &value
					case "mathpix", "paddleocr":
						value := false
						mock = &value
					}
					out.OCRProvenance = &learningAIOCRProvenance{
						Source: "existing_ocr_task", Provider: task.Provider,
						Mock: mock, Degraded: nil, HandwritingValidated: false,
					}
				}
			}
		}
	case "work", "paper":
		d, err := priorityRead(ctx, tx, uid, source.Kind, source.ID)
		if err != nil {
			return out, err
		}
		if source.Kind == "work" {
			var work priorityWork
			if err := json.Unmarshal(d.Payload, &work); err != nil {
				return out, err
			}
			// A surviving work record is not a grant to a deleted/reassigned source.
			if work.MistakeID != "" {
				var live bool
				if err := tx.QueryRow(ctx, `SELECT true FROM mistakes WHERE id=$1 AND user_id=$2 AND deleted_at IS NULL FOR SHARE`,
					work.MistakeID, uid).Scan(&live); err != nil {
					return out, err
				}
			}
			if work.PaperID != "" {
				if _, err := priorityRead(ctx, tx, uid, "paper", work.PaperID); err != nil {
					return out, err
				}
			}
			// Only a learner's explicitly selected response/process, never reference answers.
			out.Text = work.Answer
			for _, step := range work.Steps {
				out.Text += "\n" + step.Text
				out.Images = append(out.Images, step.Images...)
			}
		} else {
			var paper priorityPaper
			if err := json.Unmarshal(d.Payload, &paper); err != nil {
				return out, err
			}
			out.Text, out.Images = paper.Materials, append([]string{}, paper.Images...)
			found := source.QuestionID == ""
			for _, q := range paper.Questions {
				if source.QuestionID == "" || q.ID == source.QuestionID {
					found = true
					out.Text += "\n" + q.StemText + "\n" + q.Material
					out.Images = append(out.Images, q.Images...)
				}
			}
			if !found {
				return out, status.Error(codes.NotFound, "current paper question not found")
			}
		}
	case "lesson":
		var raw []byte
		if err := tx.QueryRow(ctx, `SELECT r.payload FROM knowledge_content_documents d
			JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=d.published_revision
			JOIN users a ON a.id=d.author_id AND a.deleted_at IS NULL
			WHERE d.id=$1 AND d.kind='lesson' AND r.status='published' AND r.reviewer_id IS NOT NULL AND r.reviewed_at IS NOT NULL
			FOR SHARE OF d,r,a`, source.ID).Scan(&raw); err != nil {
			return out, err
		}
		var content struct {
			Title          string `json:"title"`
			Explanation    string `json:"explanation"`
			PracticePrompt string `json:"practice_prompt"`
		}
		if err := json.Unmarshal(raw, &content); err != nil {
			return out, err
		}
		// Worked examples and practice answers are not auto-exposed to the provider.
		out.Text = content.Title + "\n" + content.Explanation + "\n" + content.PracticePrompt
	default:
		return out, notebookInvalid("source kind must be mistake, work, paper or published reviewed lesson")
	}
	if strings.TrimSpace(source.Text) == "" || !learningai.Bounded(source.Text, 4000) || !strings.Contains(out.Text, source.Text) {
		return out, notebookInvalid("selected text must be a nonempty excerpt of the current authorized source, at most 4000 characters")
	}
	return out, nil
}

func learningAISources(ctx context.Context, tx pgx.Tx, uid uuid.UUID, sources []learningai.Source) error {
	if len(sources) == 0 || len(sources) > 4 {
		return notebookInvalid("explicitly select 1 to 4 sources")
	}
	seen := map[learningai.Citation]bool{}
	text := ""
	for _, source := range sources {
		if seen[source.Citation] {
			return notebookInvalid("duplicate selected source")
		}
		seen[source.Citation] = true
		text += source.Text
		if _, err := learningAISource(ctx, tx, uid, source); err != nil {
			return err
		}
	}
	if !learningai.Bounded(text, 8000) {
		return notebookInvalid("selected source text exceeds 8000 characters")
	}
	return nil
}

func learningAIMarkAssistance(ctx context.Context, tx pgx.Tx, uid uuid.UUID, sources []learningai.Source) error {
	for _, source := range sources {
		relatedQuestions := map[string]*uuid.UUID{source.QuestionID: nil}
		switch source.Kind {
		case "mistake":
			id, _ := uuid.Parse(source.ID)
			relatedQuestions[source.QuestionID] = &id
		case "work":
			d, err := priorityRead(ctx, tx, uid, "work", source.ID)
			if err != nil {
				return err
			}
			var work priorityWork
			if err := json.Unmarshal(d.Payload, &work); err != nil {
				return err
			}
			if work.MistakeID != "" {
				id, err := notebookUUID(work.MistakeID)
				if err != nil {
					return err
				}
				relatedQuestions[source.QuestionID] = &id
			}
		case "paper":
			d, err := priorityRead(ctx, tx, uid, "paper", source.ID)
			if err != nil {
				return err
			}
			var paper priorityPaper
			if err := json.Unmarshal(d.Payload, &paper); err != nil {
				return err
			}
			for _, q := range paper.Questions {
				if (source.QuestionID == "" || q.ID == source.QuestionID) && q.MistakeID != "" {
					var id uuid.UUID
					err := tx.QueryRow(ctx, `SELECT id FROM mistakes WHERE id=$1 AND user_id=$2 AND deleted_at IS NULL`, q.MistakeID, uid).Scan(&id)
					if err == nil {
						relatedQuestions[q.ID] = &id
					} else if err != pgx.ErrNoRows {
						return err
					}
				}
			}
		}
		for question, related := range relatedQuestions {
			if _, err := tx.Exec(ctx, `INSERT INTO learning_ai_assistance(user_id,source_kind,source_id,question_id,related_mistake_id)
				VALUES($1,$2,$3,$4,$5) ON CONFLICT(user_id,source_kind,source_id,question_id)
				DO UPDATE SET related_mistake_id=EXCLUDED.related_mistake_id,last_assisted_at=clock_timestamp(),
				expires_at=clock_timestamp()+INTERVAL '90 days'`, uid, source.Kind, source.ID, question, related); err != nil {
				return err
			}
		}
	}
	return nil
}
