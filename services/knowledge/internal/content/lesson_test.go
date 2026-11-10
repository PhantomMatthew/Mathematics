package content

import (
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestContentRejectsForgedReviewFieldsAndUnsafeSourceDeclarations(t *testing.T) {
	for _, raw := range []string{
		`{"id":"a","reviewer_id":"forged"}`, `{"id":"a","id":"b"}`, `null`, `{"title":null}`, `{} {}`,
	} {
		if err := contentDecode([]byte(raw), &contentRequest{}); status.Code(err) != codes.InvalidArgument {
			t.Fatalf("accepted forged/ambiguous payload %s: %v", raw, err)
		}
	}
	body := contentBody{Title: "Reference", SourceTitle: "Original source", SourceURL: "https://example.com/lesson",
		License: "reference_only"}
	if err := validateContentBody(body); err != nil {
		t.Fatal(err)
	}
	body.Explanation = "Copied material"
	if validateContentBody(body) == nil {
		t.Fatal("reference-only contribution accepted copied lesson text")
	}
	body.License, body.SourceURL = "original", "https://user:password@example.com"
	if validateContentBody(body) == nil {
		t.Fatal("source URL accepted embedded credentials")
	}
}
