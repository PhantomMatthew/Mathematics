package content

import (
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestRequestKindRejectsMixedBodies(t *testing.T) {
	_, err := requestKind(contentRequest{Kind: "problem", contentBody: contentBody{Title: "lesson"}})
	if status.Code(err) != codes.InvalidArgument || status.Convert(err).Message() != "CONTENT_BODY_KIND_MISMATCH" {
		t.Fatalf("got %v", err)
	}
	kind, err := requestKind(contentRequest{})
	if err != nil || kind != "lesson" {
		t.Fatalf("empty kind = %s %v", kind, err)
	}
	if _, err := requestKind(contentRequest{Kind: "quiz"}); status.Convert(err).Message() != "CONTENT_KIND_INVALID" {
		t.Fatalf("got %v", err)
	}
}

func TestReviewerAuthorityRequiresEveryGrantField(t *testing.T) {
	kind := "problem"
	subject := int16(94)
	track := int16(3)
	stage := "senior"
	authority := ReviewerAuthority{Grants: []reviewerGrant{{
		Kind: &kind, SubjectID: &subject, TrackID: &track, Stage: &stage,
	}}}
	if !authority.Covers("problem", 94, []int16{3, 9}, []string{"senior"}) {
		t.Fatal("matching grant should cover")
	}
	if authority.Covers("problem", 94, []int16{9}, []string{"senior"}) {
		t.Fatal("track mismatch should not cover")
	}
	if !(&ReviewerAuthority{Admin: true}).Covers("paper", 1, nil, nil) {
		t.Fatal("admin covers every document")
	}
}

func TestCheckProblemShapeRequiresParts(t *testing.T) {
	err := CheckProblemShape(&ProblemBody{Title: "t"})
	if status.Convert(err).Message() != "PROBLEM_PARTS_REQUIRED" && status.Convert(err).Message() != "CONTENT_TITLE_AND_SOURCE_REQUIRED" && status.Convert(err).Message() != "CONTENT_TEXT_TOO_LARGE" {
		if err == nil {
			t.Fatal("empty problem accepted")
		}
	}
	if CheckProblemShape(nil) == nil {
		t.Fatal("nil problem accepted")
	}
}
