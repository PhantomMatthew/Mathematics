package server

import (
	"encoding/json"
	"testing"

	"github.com/phantommatthew/mathematics/services/knowledge/internal/repo/sqlcdb"
)

func TestCurriculumMetadataRESTAndCatalogShape(t *testing.T) {
	c := sqlcdb.Curricula{
		ID: 3, Stage: "primary",
		Metadata: json.RawMessage(`{"version":"1-draft","grade_min":3,"grade_max":6,"course_scope":"core","review_status":"draft"}`),
	}
	proto := curriculumToProto(c)
	if proto.Metadata.GradeMin != 3 || proto.Metadata.ReviewStatus != "draft" {
		t.Fatalf("metadata lost in RPC: %+v", proto)
	}
	changes, err := assembleCatalogChanges(
		[]sqlcdb.CatalogChange{changeRow(1, "curriculum", "3", "upsert")},
		nil, nil, nil, catalogExtra{curricula: map[int64]sqlcdb.Curricula{3: c}},
	)
	if err != nil || len(changes) != 1 {
		t.Fatalf("catalog: %v %v", changes, err)
	}
	var decoded struct {
		Metadata struct {
			GradeMin     int    `json:"grade_min"`
			ReviewStatus string `json:"review_status"`
		} `json:"metadata"`
	}
	if err := json.Unmarshal(changes[0].Payload, &decoded); err != nil || decoded.Metadata.GradeMin != 3 || decoded.Metadata.ReviewStatus != "draft" {
		t.Fatalf("catalog metadata must be an object, not base64: %s (%v)", changes[0].Payload, err)
	}
}
