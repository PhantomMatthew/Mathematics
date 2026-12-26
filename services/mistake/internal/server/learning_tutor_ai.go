package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"log"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	llmgatewayv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/learningai"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type learningAIProvenance struct {
	Provider string `json:"provider"`
	Model    string `json:"model"`
	Mock     bool   `json:"mock"`
	Degraded bool   `json:"degraded"`
}

type learningAICompletion struct {
	Output     json.RawMessage      `json:"output"`
	Provenance learningAIProvenance `json:"provenance"`
}

func learningAIHash(v any) string {
	raw, _ := json.Marshal(v)
	hash := sha256.Sum256(raw)
	return hex.EncodeToString(hash[:])
}

func learningAIPreviewToken(messages []learningai.Message, routeID string) string {
	return learningAIHash(struct {
		Messages []learningai.Message
		RouteID  string
	}{messages, routeID})
}

func learningAIPreview(messages []learningai.Message) json.RawMessage {
	return learningAIPreviewRoute(messages, "", nil)
}

func learningAIPreviewRoute(messages []learningai.Message, routeID string, model *learningTutorModel) json.RawMessage {
	preview := map[string]any{
		"preview_token": learningAIPreviewToken(messages, routeID), "messages": messages,
		"disclosure":  "Only the displayed text will be sent to the configured LLM gateway/provider. The gateway may use a configured external or fallback provider. Remove personal/sensitive information before consenting; no images or object URLs are sent. Provider identity and mock/degraded status are reported after generation.",
		"images_sent": false, "requires_external_consent": true,
		"software_ready": true, "expert_accuracy_validated": false,
		"deletion_notice": "Deleting AI content removes transcripts and saved model text. Content-free request/quota and assistance markers remain for at most 90 days to prevent duplicate charges and independent-evidence mislabeling; account deletion removes them.",
	}
	if model != nil {
		preview["route_id"] = routeID
		preview["model_label"] = model.Label
		preview["provider"] = model.Provider
		preview["model"] = model.Model
	}
	return notebookValue(preview)
}

func learningAIContext(messages []learningai.Message) error {
	bytes, characters := 0, 0
	for _, message := range messages {
		bytes += len(message.Content)
		characters += utf8.RuneCountInString(message.Content)
	}
	if bytes > 131072 || characters > 24000 {
		return status.Error(codes.ResourceExhausted, "AI context exceeds 24,000 characters or 128 KiB; shorten selected excerpts, transcription or rubric")
	}
	return nil
}

// learningAIOperation runs inside Notebook's per-owner transaction/advisory lock.
// The external call holds that lock for at most 90 seconds. The independent
// request ledger intentionally survives an outer transaction rollback.
func (s *MistakeServer) learningAIOperation(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte, llm llmgatewayv1.LLMGatewayServiceClient) (json.RawMessage, error) {
	if err := coordinationOwner(ctx, uid); err != nil {
		return nil, err
	}
	var active bool
	if err := tx.QueryRow(ctx, `SELECT true FROM users WHERE id=$1 AND deleted_at IS NULL FOR SHARE`, uid).Scan(&active); err != nil {
		return nil, status.Error(codes.Unauthenticated, "active owner required")
	}
	if strings.HasPrefix(op, "learning.tutor.") {
		return s.learningTutor(ctx, tx, uid, strings.TrimPrefix(op, "learning.tutor."), payload, llm)
	}
	if strings.HasPrefix(op, "learning.assessment.") {
		return s.learningAssessment(ctx, tx, uid, strings.TrimPrefix(op, "learning.assessment."), payload, llm)
	}
	if strings.HasPrefix(op, "learning.mnemonic.") {
		return s.learningMnemonic(ctx, tx, uid, strings.TrimPrefix(op, "learning.mnemonic."), payload, llm)
	}
	return nil, notebookInvalid("unknown assisted learning operation")
}

// A reserved request is never automatically retried after an unknown provider
// outcome. Successful provider output is durably cached before Notebook writes;
// retrying the same ID after a Notebook rollback reuses it without a second call.
func (s *MistakeServer) learningAIComplete(ctx context.Context, uid uuid.UUID, entityID, requestID, purpose, routeID, previewToken string, consent bool, messages []learningai.Message, llm llmgatewayv1.LLMGatewayServiceClient, validate func([]byte) error) (learningAICompletion, error) {
	var out learningAICompletion
	if _, err := priorityUUID(requestID); err != nil {
		return out, err
	}
	if err := learningAIContext(messages); err != nil {
		return out, err
	}
	if !consent || previewToken == "" || previewToken != learningAIPreviewToken(messages, routeID) {
		return out, status.Error(codes.FailedPrecondition, "preview the exact current text and explicitly consent before sending")
	}
	if llm == nil {
		return out, status.Error(codes.Unavailable, "learning AI is not configured; no model result generated")
	}
	inputHash := learningAIHash(struct {
		Purpose  string
		EntityID string
		RouteID  string
		Messages []learningai.Message
	}{purpose, entityID, routeID, messages})
	cached, err := learningAIReserve(ctx, s.pool, uid, entityID, requestID, purpose, inputHash)
	if err != nil {
		return out, err
	}
	if cached != nil {
		if err := json.Unmarshal(cached, &out); err != nil {
			return out, status.Error(codes.Internal, "invalid saved model result")
		}
		if err := validate(out.Output); err != nil {
			return out, status.Error(codes.FailedPrecondition, "saved model result no longer matches current context")
		}
		return out, nil
	}
	task, schema := llmgatewayv1.TaskType_LEARNING_TUTOR, learningai.TutorSchema
	temperature := float32(0.2)
	switch purpose {
	case learningai.AssessmentPurpose:
		task, schema = llmgatewayv1.TaskType_GRADE_ANSWER, learningai.AssessmentSchema
	case learningai.MnemonicPurpose:
		task, schema = llmgatewayv1.TaskType_GENERATE_MNEMONIC, learningai.MnemonicSchema
		temperature = 0.6
	}
	protoMessages := make([]*llmgatewayv1.ChatMessage, 0, len(messages))
	for _, m := range messages {
		protoMessages = append(protoMessages, &llmgatewayv1.ChatMessage{Role: m.Role, Content: m.Content})
	}
	callCtx, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	resp, callErr := llm.Chat(callCtx, &llmgatewayv1.ChatRequest{
		TaskType: task, Messages: protoMessages, Temperature: temperature, MaxTokens: 4096,
		ResponseJsonSchema: schema, RouteId: routeID,
		Metadata: map[string]string{
			"user_id": uid.String(), "task_id": requestID, "request_id": requestID,
			"purpose": purpose, "purpose_version": learningai.Version,
		},
	})
	valid := callErr == nil && resp != nil && strings.TrimSpace(resp.Provider) != "" && strings.TrimSpace(resp.Model) != "" &&
		len(resp.Provider) <= 200 && len(resp.Model) <= 200
	var validationErr error
	if valid {
		validationErr = validate([]byte(resp.Content))
		valid = validationErr == nil
	}
	if !valid {
		log.Printf("learning AI request rejected purpose=%s callErr=%v validationErr=%v", purpose, callErr, validationErr)
		// A canceled caller must not leave the ledger's outcome dependent on its
		// context. A crash may still leave pending, which also refuses re-send.
		saveCtx, saveCancel := context.WithTimeout(context.WithoutCancel(ctx), 3*time.Second)
		defer saveCancel()
		if _, err := s.pool.Exec(saveCtx, `UPDATE learning_ai_requests SET state='failed' WHERE user_id=$1 AND request_id=$2 AND state='pending'`, uid, requestID); err != nil {
			return out, status.Error(codes.Unavailable, "model outcome uncertain; stable request ID will not be resent")
		}
		if callErr != nil {
			log.Printf("learning AI provider call failed purpose=%s: %v", purpose, callErr)
			return out, status.Error(codes.Unavailable, "model unavailable; no tutoring/assessment result saved; request ID will not be resent")
		}
		if validationErr != nil {
			log.Printf("learning AI output rejected purpose=%s: %v", purpose, validationErr)
		}
		return out, status.Error(codes.FailedPrecondition, "model output rejected: invalid structure, evidence or provenance; no model success saved")
	}
	out = learningAICompletion{
		Output: json.RawMessage(resp.Content),
		Provenance: learningAIProvenance{
			Provider: resp.Provider, Model: resp.Model, Degraded: resp.Degraded,
			Mock: strings.Contains(strings.ToLower(resp.Model), "mock") || strings.Contains(strings.ToLower(resp.Provider), "mock"),
		},
	}
	saveCtx, saveCancel := context.WithTimeout(context.WithoutCancel(ctx), 3*time.Second)
	defer saveCancel()
	tag, err := s.pool.Exec(saveCtx, `UPDATE learning_ai_requests SET state='complete',response=$3
		WHERE user_id=$1 AND request_id=$2 AND state='pending'`, uid, requestID, notebookValue(out))
	if err != nil || tag.RowsAffected() != 1 {
		return learningAICompletion{}, status.Error(codes.Unavailable, "model output persistence uncertain; request ID will not be resent")
	}
	return out, nil
}

func learningAIReserve(ctx context.Context, pool *pgxpool.Pool, uid uuid.UUID, entityID, requestID, purpose, hash string) (json.RawMessage, error) {
	reserveCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	tx, err := pool.Begin(reserveCtx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(reserveCtx)
	// A separate lock namespace avoids waiting on the caller's notebook lock.
	if _, err := tx.Exec(reserveCtx, `SELECT pg_advisory_xact_lock(hashtextextended($1,72))`, uid.String()); err != nil {
		return nil, err
	}
	var oldHash, state string
	var response []byte
	err = tx.QueryRow(reserveCtx, `SELECT input_hash,state,response FROM learning_ai_requests WHERE user_id=$1 AND request_id=$2`,
		uid, requestID).Scan(&oldHash, &state, &response)
	if err == nil {
		if oldHash != hash {
			return nil, status.Error(codes.AlreadyExists, "request ID was used with different text/context")
		}
		if state != "complete" {
			return nil, status.Error(codes.FailedPrecondition, "request already reserved or failed; no automatic resend (provider outcome may be unknown)")
		}
		return json.RawMessage(response), nil
	}
	if err != pgx.ErrNoRows {
		return nil, err
	}
	var count int
	if err := tx.QueryRow(reserveCtx, `SELECT count(*) FROM learning_ai_requests WHERE user_id=$1
		AND created_at >= date_trunc('day',clock_timestamp() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC'`, uid).Scan(&count); err != nil {
		return nil, err
	}
	if count >= 40 {
		return nil, status.Error(codes.ResourceExhausted, "daily assisted-learning request limit reached (40, including failed/unknown requests)")
	}
	if _, err := tx.Exec(reserveCtx, `INSERT INTO learning_ai_requests(user_id,request_id,entity_id,purpose,input_hash,state)
		VALUES($1,$2,$3,$4,$5,'pending')`, uid, requestID, entityID, purpose, hash); err != nil {
		return nil, err
	}
	return nil, tx.Commit(reserveCtx)
}

// RunLearningAIMaintenance is safe to call from the existing periodic retention
// loop even when AI is disabled. Read paths independently exclude expired data.
func RunLearningAIMaintenance(ctx context.Context, pool *pgxpool.Pool, now time.Time) error {
	for _, table := range []string{"learning_tutor_sessions", "learning_assessments", "learning_ai_requests", "learning_ai_assistance"} {
		_, err := pool.Exec(ctx, `DELETE FROM `+table+` WHERE ctid IN
			(SELECT ctid FROM `+table+` WHERE expires_at<=$1 ORDER BY expires_at LIMIT 500)`, now)
		if err != nil {
			return err
		}
	}
	return nil
}
