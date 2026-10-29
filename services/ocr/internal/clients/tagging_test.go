package clients

import (
	"context"
	"errors"
	"reflect"
	"strings"
	"testing"

	"github.com/google/uuid"
	"google.golang.org/grpc"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	llmv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
)

type taggingKnowledge struct {
	knowledgev1.KnowledgeServiceClient
	profile *knowledgev1.SubjectProfile
	nodes   []*knowledgev1.KnowledgeNode
	err     error
}

func (k taggingKnowledge) GetSubjectProfile(_ context.Context, req *knowledgev1.GetSubjectProfileRequest, _ ...grpc.CallOption) (*knowledgev1.SubjectProfile, error) {
	if k.err != nil {
		return nil, k.err
	}
	return k.profile, nil
}

func (k taggingKnowledge) GetTree(_ context.Context, req *knowledgev1.GetTreeRequest, _ ...grpc.CallOption) (*knowledgev1.GetTreeResponse, error) {
	return &knowledgev1.GetTreeResponse{SubjectId: req.SubjectId, Nodes: k.nodes}, nil
}

type taggingMistake struct {
	mistakev1.MistakeServiceClient
	subjectID int32
}

func (m taggingMistake) GetMistake(_ context.Context, req *mistakev1.GetMistakeRequest, _ ...grpc.CallOption) (*mistakev1.Mistake, error) {
	return &mistakev1.Mistake{Id: req.Id, SubjectId: m.subjectID}, nil
}

type taggingLLM struct {
	llmv1.LLMGatewayServiceClient
	req *llmv1.ChatRequest
}

func (l *taggingLLM) Chat(_ context.Context, req *llmv1.ChatRequest, _ ...grpc.CallOption) (*llmv1.ChatResponse, error) {
	l.req = req
	return &llmv1.ChatResponse{Content: `{"kp_ids":[101,202,999,101,-1]}`}, nil
}

func TestTagKpUsesActualSubjectAndCatalog(t *testing.T) {
	for _, name := range []string{"语文", "英语", "物理", "化学"} {
		t.Run(name, func(t *testing.T) {
			llm := &taggingLLM{}
			c := &LLMClient{cli: llm, mistakes: taggingMistake{subjectID: 73},
				knowledge: taggingKnowledge{
					profile: &knowledgev1.SubjectProfile{SubjectId: 73, Name: name},
					nodes: []*knowledgev1.KnowledgeNode{
						{Kp: &knowledgev1.KnowledgePoint{Id: 101, SubjectId: 73, Name: "实际知识点"}},
						{Kp: &knowledgev1.KnowledgePoint{Id: 202, SubjectId: 1, Name: "其他学科知识点"}},
					},
				}}
			ids, err := c.TagKp(context.Background(), uuid.New(), uuid.New(), "识别题干")
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(ids, []int64{101}) {
				t.Fatalf("invented, duplicate, or wrong-subject IDs escaped filtering: %v", ids)
			}
			if llm.req == nil || llm.req.TaskType != llmv1.TaskType_TAG_KP ||
				!strings.Contains(llm.req.Messages[0].Content, name) {
				t.Fatal("tagging lost subject-specific role")
			}
			user := llm.req.Messages[1].Content
			if !strings.Contains(user, "实际知识点") || strings.Contains(user, "其他学科知识点") {
				t.Fatalf("invalid candidate prompt: %s", user)
			}
		})
	}
}

func TestTagKpMissingCatalogDoesNotInventIDs(t *testing.T) {
	for _, err := range []error{nil, errors.New("knowledge unavailable")} {
		llm := &taggingLLM{}
		c := &LLMClient{cli: llm, mistakes: taggingMistake{subjectID: 51},
			knowledge: taggingKnowledge{profile: &knowledgev1.SubjectProfile{SubjectId: 51, Name: "英语"}, err: err}}
		ids, gotErr := c.TagKp(context.Background(), uuid.New(), uuid.New(), "识别题干")
		if len(ids) != 0 || llm.req != nil || (gotErr != nil) != (err != nil) {
			t.Fatalf("missing catalog must skip model tagging: ids=%v err=%v called=%v", ids, gotErr, llm.req != nil)
		}
	}
}
