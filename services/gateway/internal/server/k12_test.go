package server_test

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
)

func TestK12StageQueryValidation(t *testing.T) {
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{version: 12})
	for _, path := range []string{
		"/knowledge/tree?subject_id=1&stage=college",
		"/knowledge/curricula?stage=PRIMARY",
	} {
		rec := doReq(t, h, "GET", path, nil, syncHeaders)
		if rec.Code != http.StatusBadRequest || !strings.Contains(rec.Body.String(), "INVALID_STAGE") {
			t.Fatalf("%s = %d %s", path, rec.Code, rec.Body)
		}
	}
	etags := make(map[string]bool)
	for _, stage := range []string{"primary", "junior", "senior"} {
		list := doReq(t, h, "GET", "/knowledge/curricula?subject_id=1&stage="+stage, nil, syncHeaders)
		if list.Code != http.StatusOK || !strings.Contains(list.Body.String(), `"stage":"`+stage+`"`) ||
			!strings.Contains(list.Body.String(), `"selections":[{"subject_id":1,"curriculum_id":3}]`) {
			t.Fatalf("stage filter/selection forwarding failed: %d %s", list.Code, list.Body)
		}
		rec := doReq(t, h, "GET", "/knowledge/tree?subject_id=1&stage="+stage, nil, syncHeaders)
		if rec.Code != http.StatusOK {
			t.Fatalf("%s tree = %d %s", stage, rec.Code, rec.Body)
		}
		etag := rec.Header().Get("ETag")
		if etag == "" || etags[etag] {
			t.Fatalf("stage trees need distinct cache validators: %s", etag)
		}
		etags[etag] = true
	}
}

func TestK12PublicationMetadataREST(t *testing.T) {
	for _, metadata := range []*knowledgev1.CurriculumMetadata{
		nil,
		{Version: "1-draft", GradeMin: 3, GradeMax: 6, CourseScope: "mixed", ReviewStatus: "draft"},
	} {
		h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{metadata: metadata})
		rec := doReq(t, h, "GET", "/knowledge/curricula?stage=primary", nil, syncHeaders)
		var body struct {
			Curricula []struct {
				Metadata struct {
					Version      string `json:"version"`
					GradeMin     int    `json:"grade_min"`
					GradeMax     int    `json:"grade_max"`
					ReviewStatus string `json:"review_status"`
				} `json:"metadata"`
			} `json:"curricula"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil || rec.Code != http.StatusOK || len(body.Curricula) != 1 {
			t.Fatalf("REST metadata: %s (%v)", rec.Body, err)
		}
		m := body.Curricula[0].Metadata
		if metadata == nil {
			if m.GradeMin != 1 || m.GradeMax != 6 || m.ReviewStatus != "unreviewed" {
				t.Fatalf("legacy data cannot imply approval: %+v", m)
			}
		} else if m.Version != "1-draft" || m.GradeMin != 3 || m.ReviewStatus != "draft" {
			t.Fatalf("metadata lost in gateway: %+v", m)
		}
	}
}
