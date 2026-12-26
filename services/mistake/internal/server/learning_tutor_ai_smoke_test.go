package server

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	llmgatewayv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type learningAISmokeClient struct {
	llmgatewayv1.LLMGatewayServiceClient
	content  string
	err      error
	requests []*llmgatewayv1.ChatRequest
	timeout  time.Duration
}

func (c *learningAISmokeClient) Chat(ctx context.Context, req *llmgatewayv1.ChatRequest, _ ...grpc.CallOption) (*llmgatewayv1.ChatResponse, error) {
	c.requests = append(c.requests, req)
	if deadline, ok := ctx.Deadline(); ok {
		c.timeout = time.Until(deadline)
	}
	if c.err != nil {
		return nil, c.err
	}
	return &llmgatewayv1.ChatResponse{
		Content: c.content, Provider: "service-smoke-mock", Model: "mock-learning/service-smoke",
		Degraded: true, PromptTokens: 10, OutputTokens: 20,
	}, nil
}

func (c *learningAISmokeClient) ListRoutes(context.Context, *llmgatewayv1.ListRoutesRequest, ...grpc.CallOption) (*llmgatewayv1.ListRoutesResponse, error) {
	return &llmgatewayv1.ListRoutesResponse{Routes: []*llmgatewayv1.RouteInfo{{
		TaskType: "learning_tutor", Primary: "service-smoke-mock/mock-tutor",
		Alternatives: []*llmgatewayv1.RouteOption{{
			RouteId: "alternate", Label: "备用导师", Primary: "alternate-mock/mock-tutor",
		}},
	}, {
		TaskType: "generate_mnemonic", Primary: "service-smoke-mock/mock-mnemonic",
		Alternatives: []*llmgatewayv1.RouteOption{{
			RouteId: "alternate", Label: "备用助记", Primary: "alternate-mock/mock-mnemonic",
		}},
	}}}, nil
}

func learningAISmokeSource(f *coordinationFixture) map[string]any {
	return map[string]any{"kind": "mistake", "id": f.mistake.String(), "text": "private"}
}

func learningAISmokeTutorClient(f *coordinationFixture) *learningAISmokeClient {
	client := &learningAISmokeClient{content: string(notebookValue(map[string]any{
		"kind": "question", "text": "What is your first step?", "uncertainty": "The selected excerpt is insufficient to verify a solution.",
		"citations": []any{map[string]any{"kind": "mistake", "id": f.mistake.String()}},
	}))}
	f.s.WithLearningAI(client)
	return client
}

func learningAISmokeSend(t *testing.T, f *coordinationFixture, ctx context.Context, id string) map[string]any {
	t.Helper()
	f.must(ctx, "learning.tutor.create", map[string]any{
		"id": id, "sources": []any{learningAISmokeSource(f)}, "opt_in": true,
	})
	preview := f.must(ctx, "learning.tutor.preview", map[string]any{"id": id, "message": "Give me a hint", "reveal_answer": false})
	return f.must(ctx, "learning.tutor.send", map[string]any{
		"id": id, "request_id": uuid.NewString(), "message": "Give me a hint", "reveal_answer": false,
		"preview_token": preview["preview_token"], "external_consent": true,
	})
}

func TestLearningAITutorConsentPreviewAndStableRequestSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := sessionTestContext(f.owner, uuid.New())
	client := learningAISmokeTutorClient(f)
	id := uuid.NewString()
	create := map[string]any{"id": id, "sources": []any{learningAISmokeSource(f)}, "opt_in": false}
	if _, err := f.call(ctx, "learning.tutor.create", create); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("missing personal opt-in: %v", err)
	}
	create["opt_in"] = true
	f.must(ctx, "learning.tutor.create", create)
	preview := f.must(ctx, "learning.tutor.preview", map[string]any{"id": id, "message": "Help me start", "reveal_answer": false})
	text := string(notebookValue(preview["messages"]))
	if !strings.Contains(text, "private") || strings.Contains(text, "PRIVATE_ANSWER") || preview["images_sent"] != false {
		t.Fatalf("unsafe preview: %+v", preview)
	}
	req := map[string]any{"id": id, "request_id": uuid.NewString(), "message": "Help me start",
		"reveal_answer": false, "preview_token": preview["preview_token"], "external_consent": false}
	if _, err := f.call(ctx, "learning.tutor.send", req); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("missing send consent: %v", err)
	}
	req["external_consent"], req["preview_token"] = true, "stale-token"
	if _, err := f.call(ctx, "learning.tutor.send", req); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("unpreviewed text accepted: %v", err)
	}
	if len(client.requests) != 0 {
		t.Fatal("opt-in, preview or rejected consent invoked the model")
	}
	req["preview_token"] = preview["preview_token"]
	sent := f.must(ctx, "learning.tutor.send", req)
	messages := sent["messages"].([]any)
	if len(messages) != 2 {
		t.Fatalf("generated turn was not persisted as one user/assistant pair: %+v", sent)
	}
	assistant := messages[1].(map[string]any)
	provenance := assistant["provenance"].(map[string]any)
	if assistant["text"] != "What is your first step?" ||
		sent["assisted"] != true || sent["mastery_eligible"] != false ||
		provenance["mock"] != true || provenance["degraded"] != true {
		t.Fatalf("missing persisted guided result/provenance: %+v", sent)
	}
	replayed := f.must(ctx, "learning.tutor.send", req)
	if len(client.requests) != 1 || string(notebookValue(replayed)) != string(notebookValue(sent)) {
		t.Fatal("stable request regenerated, duplicated a turn or changed the receipt")
	}
	call := client.requests[0]
	if call.TaskType != llmgatewayv1.TaskType_LEARNING_TUTOR ||
		call.Metadata["purpose"] != "learning_tutor_v1" || call.Metadata["purpose_version"] != "1" ||
		call.Metadata["user_id"] != f.owner.String() || call.Metadata["request_id"] != req["request_id"] ||
		call.ResponseJsonSchema == "" || client.timeout <= 0 || client.timeout > 90*time.Second {
		t.Fatalf("invalid actual model call contract: %+v, timeout=%v", call, client.timeout)
	}
	previewMessages := preview["messages"].([]any)
	if len(call.Messages) != len(previewMessages) {
		t.Fatal("model call added unpreviewed context")
	}
	for i, message := range call.Messages {
		expected := previewMessages[i].(map[string]any)
		if message.Role != expected["role"] || message.Content != expected["content"] {
			t.Fatal("actual model text differs from the consented preview")
		}
	}
	var count int
	if err := f.pool.QueryRow(ctx, `SELECT count(*) FROM learning_ai_requests
		WHERE user_id=$1 AND request_id=$2 AND state='complete'`, f.owner, req["request_id"]).Scan(&count); err != nil || count != 1 {
		t.Fatalf("durable generation receipt count=%d: %v", count, err)
	}
	req["message"] = "different text with reused request ID"
	if _, err := f.call(ctx, "learning.tutor.send", req); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("changed duplicate accepted: %v", err)
	}
	preview = f.must(ctx, "learning.tutor.preview", map[string]any{"id": id, "message": "Another hint"})
	client.content = `{"kind":"hint","text":"unsupported claim","uncertainty":"uncertain","citations":[{"kind":"mistake","id":"` + uuid.NewString() + `"}]}`
	if _, err := f.call(ctx, "learning.tutor.send", map[string]any{
		"id": id, "request_id": uuid.NewString(), "message": "Another hint",
		"preview_token": preview["preview_token"], "external_consent": true,
	}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("fabricated model citation accepted: %v", err)
	}
	saved := f.must(ctx, "learning.tutor.get", map[string]any{"id": id})
	if len(saved["messages"].([]any)) != 2 || len(client.requests) != 2 {
		t.Fatal("rejected structured generation was persisted as a tutoring success")
	}
}

func TestLearningAITutorModelSelectionBindsPreviewAndSessionSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := sessionTestContext(f.owner, uuid.New())
	client := learningAISmokeTutorClient(f)
	models := f.must(ctx, "learning.tutor.models", map[string]any{})
	if len(models["items"].([]any)) != 2 {
		t.Fatalf("missing default and named tutor models: %+v", models)
	}
	id := uuid.NewString()
	created := f.must(ctx, "learning.tutor.create", map[string]any{
		"id": id, "sources": []any{learningAISmokeSource(f)}, "opt_in": true, "route_id": "alternate",
	})
	if created["route_id"] != "alternate" {
		t.Fatalf("route was not saved on creation: %+v", created)
	}
	preview := f.must(ctx, "learning.tutor.preview", map[string]any{"id": id, "message": "First hint"})
	if preview["route_id"] != "alternate" || preview["model_label"] != "备用导师" {
		t.Fatalf("preview does not disclose selected route: %+v", preview)
	}
	f.must(ctx, "learning.tutor.send", map[string]any{
		"id": id, "request_id": uuid.NewString(), "message": "First hint",
		"preview_token": preview["preview_token"], "external_consent": true,
	})
	if len(client.requests) != 1 || client.requests[0].RouteId != "alternate" {
		t.Fatalf("selected route was not sent to llm-gateway: %+v", client.requests)
	}

	stale := f.must(ctx, "learning.tutor.preview", map[string]any{"id": id, "message": "Second hint"})
	updated := f.must(ctx, "learning.tutor.select-model", map[string]any{"id": id, "route_id": ""})
	if updated["route_id"] != nil && updated["route_id"] != "" {
		t.Fatalf("default route was not saved: %+v", updated)
	}
	if _, err := f.call(ctx, "learning.tutor.send", map[string]any{
		"id": id, "request_id": uuid.NewString(), "message": "Second hint",
		"preview_token": stale["preview_token"], "external_consent": true,
	}); status.Code(err) != codes.FailedPrecondition || len(client.requests) != 1 {
		t.Fatalf("preview survived a route change: err=%v calls=%d", err, len(client.requests))
	}
	if _, err := f.call(ctx, "learning.tutor.select-model", map[string]any{"id": id, "route_id": "provider/model"}); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("non-whitelisted route accepted: %v", err)
	}
	fresh := f.must(ctx, "learning.tutor.preview", map[string]any{"id": id, "message": "Second hint"})
	f.must(ctx, "learning.tutor.send", map[string]any{
		"id": id, "request_id": uuid.NewString(), "message": "Second hint",
		"preview_token": fresh["preview_token"], "external_consent": true,
	})
	if len(client.requests) != 2 || client.requests[1].RouteId != "" || client.requests[1].TaskType != llmgatewayv1.TaskType_LEARNING_TUTOR {
		t.Fatalf("default route did not use independent tutor task: %+v", client.requests[1])
	}
}

func TestLearningAISourceAuthorizationAndHiddenAnswerSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := sessionTestContext(f.owner, uuid.New())
	client := learningAISmokeTutorClient(f)
	foreign, hidden := uuid.NewString(), uuid.NewString()
	f.exec(`INSERT INTO mistakes(id,user_id,subject_id,content) VALUES($1,$2,$3,'{"stem_text":"FOREIGN_PRIVATE"}')`,
		foreign, f.stranger, f.subject)
	f.exec(`INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'check',$3)`,
		hidden, f.owner, notebookValue(map[string]any{"id": hidden, "mistake_id": f.mistake,
			"expected_answer": "HIDDEN_CHECK_EXPECTED", "analysis": "HIDDEN_CHECK_ANALYSIS"}))
	for _, invalid := range []struct {
		source map[string]any
		code   codes.Code
	}{
		{map[string]any{"kind": "mistake", "id": foreign, "text": "FOREIGN_PRIVATE"}, codes.NotFound},
		{map[string]any{"kind": "mistake", "id": f.mistake, "text": "PRIVATE_ANSWER"}, codes.InvalidArgument},
		{map[string]any{"kind": "check", "id": hidden, "text": "HIDDEN_CHECK_EXPECTED"}, codes.InvalidArgument},
		{map[string]any{"kind": "work", "id": hidden, "text": "HIDDEN_CHECK_EXPECTED"}, codes.NotFound},
	} {
		if _, err := f.call(ctx, "learning.tutor.create", map[string]any{
			"id": uuid.NewString(), "sources": []any{invalid.source}, "opt_in": true,
		}); status.Code(err) != invalid.code {
			t.Fatalf("invalid source accepted %+v: %v", invalid.source, err)
		}
	}
	id := uuid.NewString()
	f.must(ctx, "learning.tutor.create", map[string]any{"id": id, "sources": []any{learningAISmokeSource(f)}, "opt_in": true})
	for _, op := range []string{"list", "get", "preview", "send"} {
		if _, err := f.call(f.delegate("read_progress"), "learning.tutor."+op, map[string]any{"id": id}); status.Code(err) != codes.PermissionDenied {
			t.Fatalf("delegated %s accepted: %v", op, err)
		}
	}
	if _, err := f.call(f.ctx(f.stranger), "learning.tutor.get", map[string]any{"id": id}); status.Code(err) != codes.NotFound {
		t.Fatalf("foreign session read: %v", err)
	}
	preview := f.must(ctx, "learning.tutor.preview", map[string]any{"id": id, "message": "Help"})
	if raw := string(notebookValue(preview)); strings.Contains(raw, "HIDDEN_CHECK_") || strings.Contains(raw, "PRIVATE_ANSWER") || strings.Contains(raw, "FOREIGN_PRIVATE") {
		t.Fatalf("private/hidden answer leaked into preview: %s", raw)
	}
	f.exec(`UPDATE mistakes SET deleted_at=clock_timestamp() WHERE id=$1`, f.mistake)
	if _, err := f.call(ctx, "learning.tutor.get", map[string]any{"id": id}); status.Code(err) != codes.NotFound {
		t.Fatalf("deleted source remained readable: %v", err)
	}
	for _, op := range []string{"preview", "send"} {
		if _, err := f.call(ctx, "learning.tutor."+op, map[string]any{
			"id": id, "message": "Help", "request_id": uuid.NewString(),
			"preview_token": preview["preview_token"], "external_consent": true,
		}); status.Code(err) != codes.NotFound {
			t.Fatalf("source authorization not rechecked for %s: %v", op, err)
		}
	}
	if len(client.requests) != 0 {
		t.Fatal("unauthorized/hidden/delegated source caused a model call")
	}
	f.must(ctx, "learning.tutor.delete", map[string]any{"id": id})
}

func TestLearningAIAssessmentTranscriptRubricGradeAndManualDecisionSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := sessionTestContext(f.owner, uuid.New())
	image := f.owner.String() + "/2026-10/worksheet.jpg"
	f.exec(`UPDATE mistakes SET content=content || $2::jsonb WHERE id=$1`, f.mistake,
		notebookValue(map[string]any{"images": []string{image}}))
	client := &learningAISmokeClient{content: `{"steps":[{"id":"reason","points":1,"feedback":"The stated operation is visible; provisional only.","evidence":"I subtracted one","uncertain":false,"unsupported":false}]}`}
	f.s.WithLearningAI(client)
	id := uuid.NewString()
	created := f.must(ctx, "learning.assessment.create", map[string]any{"id": id, "source": learningAISmokeSource(f), "mode": "handwritten"})
	if created["status"] != "needs_transcription" || created["original_transcript"] != "" || created["ocr_provenance"] != nil {
		t.Fatalf("manual input presented as actual OCR: %+v", created)
	}
	if _, err := f.call(ctx, "learning.assessment.grade", map[string]any{"id": id}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("unconfirmed grading accepted: %v", err)
	}
	rubric := []any{map[string]any{"id": "reason", "criterion": "Explain the operation used", "max_points": 2}}
	f.must(ctx, "learning.assessment.rubric", map[string]any{"id": id, "steps": rubric, "declaration": "user_declared"})
	if _, err := f.call(ctx, "learning.assessment.preview", map[string]any{"id": id}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("rubric bypassed transcription review: %v", err)
	}
	transcript := "I subtracted one. Then x = 2."
	if _, err := f.call(ctx, "learning.assessment.transcription", map[string]any{"id": id, "text": transcript, "confirmed": false}); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("unconfirmed transcript accepted: %v", err)
	}
	reviewed := f.must(ctx, "learning.assessment.transcription", map[string]any{"id": id, "text": transcript, "confirmed": true})
	if reviewed["transcription_provenance"] != "manual_owner_confirmed_not_ocr" ||
		reviewed["original_transcript"] != transcript || reviewed["rubric_expert_reviewed"] != false {
		t.Fatalf("false OCR/expert provenance: %+v", reviewed)
	}
	preview := f.must(ctx, "learning.assessment.preview", map[string]any{"id": id})
	if raw := string(notebookValue(preview["messages"])); strings.Contains(raw, image) || strings.Contains(raw, "PRIVATE_ANSWER") || !strings.Contains(raw, transcript) {
		t.Fatalf("unsafe grading prompt: %s", raw)
	}
	req := map[string]any{"id": id, "request_id": uuid.NewString(), "preview_token": preview["preview_token"], "external_consent": true}
	graded := f.must(ctx, "learning.assessment.grade", req)
	grade := graded["grade"].(map[string]any)
	if grade["total"] != float64(1) || grade["max_points"] != float64(2) || grade["provisional"] != true ||
		graded["final_decision"] != nil || graded["mastery_eligible"] != false {
		t.Fatalf("provisional score promoted to a manual/certified result: %+v", graded)
	}
	f.must(ctx, "learning.assessment.grade", req)
	if len(client.requests) != 1 || client.requests[0].TaskType != llmgatewayv1.TaskType_GRADE_ANSWER ||
		client.requests[0].Metadata["purpose"] != "learning_assessment_v1" {
		t.Fatal("grade retry regenerated or used the wrong model task")
	}
	finalized := f.must(ctx, "learning.assessment.finalize", map[string]any{
		"id": id, "decision": "revised", "note": "Owner reviewed the limited evidence.",
		"steps": []any{map[string]any{"id": "reason", "points": 0.5, "evidence": "I subtracted one"}},
	})
	decision := finalized["final_decision"].(map[string]any)
	if decision["total"] != 0.5 || decision["certified"] != false || decision["expert_verified"] != false ||
		decision["actor_id"] != f.owner.String() || finalized["grade"].(map[string]any)["total"] != float64(1) {
		t.Fatalf("manual decision overwrote model history or claimed certification: %+v", finalized)
	}
	req["request_id"] = uuid.NewString()
	if _, err := f.call(ctx, "learning.assessment.grade", req); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("model replaced manual decision: %v", err)
	}
	for _, mode := range []string{"oral", "lab", "practical"} {
		manualID := uuid.NewString()
		f.must(ctx, "learning.assessment.create", map[string]any{"id": manualID, "source": learningAISmokeSource(f), "mode": mode})
		f.must(ctx, "learning.assessment.transcription", map[string]any{"id": manualID, "text": transcript, "confirmed": true})
		f.must(ctx, "learning.assessment.rubric", map[string]any{"id": manualID, "steps": rubric, "declaration": "user_declared"})
		for _, op := range []string{"preview", "grade"} {
			if _, err := f.call(ctx, "learning.assessment."+op, map[string]any{"id": manualID}); status.Code(err) != codes.FailedPrecondition {
				t.Fatalf("%s automated %s accepted: %v", mode, op, err)
			}
		}
		manual := f.must(ctx, "learning.assessment.finalize", map[string]any{
			"id": manualID, "decision": "rejected", "note": "Performance cannot be established from text.",
			"steps": []any{map[string]any{"id": "reason", "points": nil, "evidence": "Not observed; requires an appropriate human evaluator."}},
		})
		if manual["automated_supported"] != false || manual["final_decision"].(map[string]any)["certified"] != false {
			t.Fatalf("%s manual checklist claimed automated certification: %+v", mode, manual)
		}
	}
	if len(client.requests) != 1 {
		t.Fatal("unsupported mode or final manual decision caused another model call")
	}
}

func TestLearningAIPaperAssistanceCoversLinkedMistakesSmoke(t *testing.T) {
	for _, wholePaper := range []bool{true, false} {
		name := "selected question"
		if wholePaper {
			name = "whole paper"
		}
		t.Run(name, func(t *testing.T) {
			f := newCoordinationFixture(t)
			ctx := sessionTestContext(f.owner, uuid.New())
			second, foreign, deleted := uuid.NewString(), uuid.NewString(), uuid.NewString()
			for _, row := range []struct {
				id    string
				owner uuid.UUID
			}{{second, f.owner}, {foreign, f.stranger}, {deleted, f.owner}} {
				f.exec(`INSERT INTO mistakes(id,user_id,subject_id,content) VALUES($1,$2,$3,'{"stem_text":"paper question"}')`,
					row.id, row.owner, f.subject)
			}
			f.exec(`UPDATE mistakes SET deleted_at=clock_timestamp() WHERE id=$1`, deleted)
			paper, question := uuid.NewString(), uuid.NewString()
			f.exec(`INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'paper',$3)`,
				paper, f.owner, notebookValue(map[string]any{
					"id": paper, "questions": []any{
						map[string]any{"id": question, "stem_text": "paper question", "mistake_id": f.mistake},
						map[string]any{"id": uuid.NewString(), "stem_text": "second question", "mistake_id": second},
						map[string]any{"id": uuid.NewString(), "stem_text": "old reference", "mistake_id": foreign},
						map[string]any{"id": uuid.NewString(), "stem_text": "deleted reference", "mistake_id": deleted},
					},
				}))
			citation := map[string]any{"kind": "paper", "id": paper}
			source := map[string]any{"kind": "paper", "id": paper, "text": "paper question"}
			if !wholePaper {
				citation["question_id"], source["question_id"] = question, question
			}
			f.s.WithLearningAI(&learningAISmokeClient{content: string(notebookValue(map[string]any{
				"kind": "hint", "text": "Start with the given condition.", "uncertainty": "Provisional guidance.",
				"citations": []any{citation},
			}))})
			session := uuid.NewString()
			f.must(ctx, "learning.tutor.create", map[string]any{"id": session, "sources": []any{source}, "opt_in": true})
			preview := f.must(ctx, "learning.tutor.preview", map[string]any{"id": session, "message": "Help me start"})
			f.must(ctx, "learning.tutor.send", map[string]any{
				"id": session, "message": "Help me start", "request_id": uuid.NewString(),
				"preview_token": preview["preview_token"], "external_consent": true,
			})
			f.must(ctx, "learning.tutor.delete", map[string]any{"id": session})
			for _, id := range []string{f.mistake.String(), second} {
				redo := map[string]any{"id": id, "attempt_id": uuid.NewString(), "kind": "redo",
					"answer": "New response", "independent": true, "hints_used": false}
				_, err := f.call(ctx, "attempt.create", redo)
				if wholePaper || id == f.mistake.String() {
					if status.Code(err) != codes.InvalidArgument {
						t.Fatalf("linked assisted redo claimed independence: %v", err)
					}
					redo["independent"], redo["hints_used"] = false, true
					f.must(ctx, "attempt.create", redo)
				} else if err != nil {
					t.Fatalf("unselected question was marked assisted: %v", err)
				}
			}
			var invalidMarkers int
			err := f.pool.QueryRow(ctx, `SELECT count(*) FROM learning_ai_assistance
					WHERE user_id=$1 AND related_mistake_id IN ($2,$3)`, f.owner, foreign, deleted).Scan(&invalidMarkers)
			if err != nil || invalidMarkers != 0 {
				t.Fatalf("foreign or deleted mistake was marked assisted: count=%d err=%v", invalidMarkers, err)
			}
		})
	}
}
func TestLearningAIAssistanceGuardPreservesFreshIndependentCheckSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := sessionTestContext(f.owner, uuid.New())
	learningAISmokeTutorClient(f)
	var masteryBefore string
	if err := f.pool.QueryRow(ctx, `SELECT mastery::text FROM mistakes WHERE id=$1`, f.mistake).Scan(&masteryBefore); err != nil {
		t.Fatal(err)
	}
	before := map[string]any{"id": f.mistake.String(), "attempt_id": uuid.NewString(), "kind": "redo",
		"answer": "Prior unaided attempt", "independent": true, "hints_used": false, "is_correct": true}
	f.must(ctx, "attempt.create", before)
	learningAISmokeSend(t, f, ctx, uuid.NewString())
	f.must(ctx, "attempt.create", before)
	redo := map[string]any{"id": f.mistake.String(), "attempt_id": uuid.NewString(), "kind": "redo",
		"answer": "After tutoring", "independent": true, "hints_used": false, "is_correct": true}
	if _, err := f.call(ctx, "attempt.create", redo); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("assisted source certified as independent redo: %v", err)
	}
	redo["independent"], redo["hints_used"] = false, true
	f.must(ctx, "attempt.create", redo)
	work := map[string]any{"id": uuid.NewString(), "mistake_id": f.mistake.String(),
		"answer": "After tutoring", "status": "answered", "independent": true, "hints_used": false}
	if _, err := f.call(ctx, "work.create", work); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("assisted source certified as independent work: %v", err)
	}
	work["independent"], work["hints_used"] = false, true
	f.must(ctx, "work.create", work)

	task, problem, check := uuid.NewString(), uuid.NewString(), uuid.NewString()
	f.exec(`INSERT INTO generation_tasks(id,user_id,mistake_id,gen_type) VALUES($1,$2,$3,'VARIANT')`, task, f.owner, f.mistake)
	f.exec(`INSERT INTO generated_problems(id,task_id,user_id,mistake_id,content,status,verify_method)
		VALUES($1,$2,$3,$4,'{"stem_text":"Fresh unseen transfer: solve y + 3 = 5","answer":"2","analysis":"Subtract three."}','ACTIVE','CROSS_MODEL')`,
		problem, task, f.owner, f.mistake)
	fresh := f.must(ctx, "evidence.check.create", map[string]any{"id": check, "mistake_id": f.mistake.String(), "kind": "transfer"})
	if fresh["problem_id"] != problem || strings.Contains(string(notebookValue(fresh)), "Subtract three.") {
		t.Fatalf("fresh verified check unavailable or leaked: %+v", fresh)
	}
	submitted := f.must(ctx, "evidence.check.submit", map[string]any{
		"id": check, "submission_id": uuid.NewString(), "answer": "2", "independent": true, "hints_used": false,
	})
	submission := submitted["submission"].(map[string]any)
	if submission["eligible"] != true || submission["is_correct"] != true {
		t.Fatalf("source assistance blanket-disabled a distinct fresh independent check: %+v", submitted)
	}
	var masteryAfter string
	if err := f.pool.QueryRow(ctx, `SELECT mastery::text FROM mistakes WHERE id=$1`, f.mistake).Scan(&masteryAfter); err != nil {
		t.Fatal(err)
	}
	if masteryAfter != masteryBefore {
		t.Fatal("tutoring/provisional evidence automatically changed certified mastery")
	}
}
