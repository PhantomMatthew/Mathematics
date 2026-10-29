package server

import (
	"encoding/json"
	"strings"
	"testing"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
)

// int64 字段（kp_id / total_lapses / kp_ids）必须以 JSON 数字输出，空列表为 [] 而非 null。
func TestOrgBodyInt64AsNumber(t *testing.T) {
	b, err := json.Marshal(orgBody(&orgv1.ClassStats{
		ClassId: "c", WeakKps: []*orgv1.ClassKpWeakness{{KpId: 42, TotalLapses: 7, KpName: "x"}},
	}))
	if err != nil {
		t.Fatal(err)
	}
	s := string(b)
	for _, want := range []string{`"kp_id":42`, `"total_lapses":7`, `"aggregate_only":false`} {
		if !strings.Contains(s, want) {
			t.Errorf("missing %s in %s", want, s)
		}
	}
	b, _ = json.Marshal(orgBody(&orgv1.ListMemberMistakesResponse{Items: []*orgv1.MemberMistake{{KpIds: []int64{1, 2}}}}))
	if !strings.Contains(string(b), `"kp_ids":[1,2]`) {
		t.Errorf("kp_ids not numeric: %s", b)
	}
	b, _ = json.Marshal(orgBody(&orgv1.ListMyOrgsResponse{}))
	if !strings.Contains(string(b), `"items":[]`) {
		t.Errorf("empty list should be []: %s", b)
	}
}
