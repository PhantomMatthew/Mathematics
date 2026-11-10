package server

// 竞赛轨道单测（无 DB）：catalog 新实体组装、标签游标、快照请求校验，
// 以及在访问数据库之前生效的准入与调用方校验。

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/competition"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/repo/sqlcdb"
)

func TestAssembleCatalogChangesCompetitionEntities(t *testing.T) {
	trackID := pgtype.Int2{Int16: 4, Valid: true}
	node := sqlcdb.KnowledgePoint{
		ID: 201, SubjectID: 1, Name: "数论初步", Level: 3, TrackID: trackID,
		CompetitionLevel: pgtype.Text{String: "junior-league", Valid: true},
		Code:             pgtype.Text{String: "math.comp.matholympiad.1.1.1", Valid: true},
		ParentID:         pgtype.Int8{Int64: 200, Valid: true},
		Detail:           []byte(`{"formulas":["a\\mid b"]}`),
	}
	deprecatedNode := sqlcdb.KnowledgePoint{ID: 202, SubjectID: 1, Name: "已下线", Level: 3, TrackID: trackID, Deprecated: true}
	curriculumPoint := sqlcdb.KnowledgePoint{ID: 101, SubjectID: 1, Name: "整除"}
	edgeOK := sqlcdb.KnowledgeEdge{ID: 31, FromKp: 101, ToKp: 201, Type: sqlcdb.KpEdgeTypeEXTENDS, Weight: 0.8, Reviewed: true}
	edgeDraft := sqlcdb.KnowledgeEdge{ID: 32, FromKp: 201, ToKp: 202, Type: sqlcdb.KpEdgeTypeRELATED}
	track := sqlcdb.CompetitionTrack{
		ID: 4, SubjectID: 1, Code: "math-olympiad", Name: "数学竞赛",
		Levels:   []byte(`[{"code":"junior-league","name":"初中联赛","sort_order":1,"stages":["junior"]}]`),
		Metadata: []byte(`{"version":"0.1.0-draft","review_status":"draft"}`),
	}

	rows := []sqlcdb.CatalogChange{
		changeRow(1, "competition_edge", "31", "upsert"),  // 已审核 → upsert
		changeRow(2, "competition_edge", "32", "upsert"),  // 未审核 → delete
		changeRow(3, "competition_node", "201", "upsert"), // 轨道节点 → upsert
		changeRow(4, "competition_node", "202", "upsert"), // 已弃用 → delete
		changeRow(5, "competition_node", "101", "upsert"), // 课内知识点不能以轨道节点下发 → delete
		changeRow(6, "competition_track", "4", "upsert"),  // 轨道 upsert
		changeRow(7, "competition_track", "5", "upsert"),  // 轨道不存在 → delete
		changeRow(8, "knowledge_point", "201", "upsert"),  // 轨道节点不能混入课内知识点 → delete
		changeRow(9, "knowledge_point", "101", "upsert"),  // 课内知识点照常 upsert
		changeRow(10, "kp_mapping", "9", "delete"),        // 既有类型排在竞赛类型之前
	}
	changes, err := assembleCatalogChanges(rows, nil,
		map[int64]sqlcdb.KnowledgePoint{101: curriculumPoint, 201: node, 202: deprecatedNode},
		map[int64]sqlcdb.KnowledgeEdge{31: edgeOK, 32: edgeDraft},
		catalogExtra{tracks: map[int64]sqlcdb.CompetitionTrack{4: track}},
	)
	if err != nil {
		t.Fatalf("assemble: %v", err)
	}
	type want struct{ entityType, entityID, op string }
	wants := []want{
		{"knowledge_point", "101", "upsert"},
		{"knowledge_point", "201", "delete"},
		{"kp_mapping", "9", "delete"},
		{"competition_track", "4", "upsert"},
		{"competition_track", "5", "delete"},
		{"competition_node", "101", "delete"},
		{"competition_node", "201", "upsert"},
		{"competition_node", "202", "delete"},
		{"competition_edge", "31", "upsert"},
		{"competition_edge", "32", "delete"},
	}
	if len(changes) != len(wants) {
		t.Fatalf("changes = %+v, want %d", changes, len(wants))
	}
	for i, w := range wants {
		c := changes[i]
		if c.EntityType != w.entityType || c.EntityID != w.entityID || c.Op != w.op {
			t.Errorf("changes[%d] = %+v, want %+v", i, c, w)
		}
		if (w.op == "upsert") != (len(c.Payload) != 0) {
			t.Errorf("changes[%d] payload presence mismatch: %s", i, c.Payload)
		}
	}

	var trackPayload map[string]any
	if err := json.Unmarshal(changes[3].Payload, &trackPayload); err != nil {
		t.Fatalf("track payload: %v", err)
	}
	levels, ok := trackPayload["levels"].([]any)
	if !ok || len(levels) != 1 || levels[0].(map[string]any)["code"] != "junior-league" {
		t.Fatalf("track levels should be a JSON array: %s", changes[3].Payload)
	}
	if meta, ok := trackPayload["metadata"].(map[string]any); !ok || meta["review_status"] != "draft" {
		t.Fatalf("track metadata should be a JSON object: %s", changes[3].Payload)
	}

	var nodePayload map[string]any
	if err := json.Unmarshal(changes[6].Payload, &nodePayload); err != nil {
		t.Fatalf("node payload: %v", err)
	}
	if _, has := nodePayload["grade_range"]; has {
		t.Errorf("competition node payload must not carry grade_range: %s", changes[6].Payload)
	}
	if _, has := nodePayload["curriculum_id"]; has {
		t.Errorf("competition node payload must not carry curriculum_id: %s", changes[6].Payload)
	}
	detail, ok := nodePayload["detail"].(map[string]any)
	if !ok || detail["formulas"] == nil {
		t.Errorf("competition node detail should be a JSON object: %s", changes[6].Payload)
	}
	if nodePayload["track_id"].(float64) != 4 || nodePayload["competition_level"] != "junior-league" || nodePayload["parent_id"].(float64) != 200 {
		t.Errorf("competition node payload fields: %s", changes[6].Payload)
	}

	var edgePayload map[string]any
	if err := json.Unmarshal(changes[8].Payload, &edgePayload); err != nil {
		t.Fatalf("edge payload: %v", err)
	}
	if edgePayload["type"] != "EXTENDS" || edgePayload["from_kp"].(float64) != 101 || edgePayload["to_kp"].(float64) != 201 {
		t.Errorf("competition edge payload: %s", changes[8].Payload)
	}
}

func TestCatalogCompetitionNodeEmptyDetail(t *testing.T) {
	for _, raw := range [][]byte{nil, []byte("null"), []byte(`["x"]`)} {
		node := toCatalogCompetitionNode(sqlcdb.KnowledgePoint{ID: 1, Detail: raw})
		if string(node.Detail) != "{}" {
			t.Errorf("detail %q should fall back to {}, got %s", raw, node.Detail)
		}
	}
	track := toCatalogTrack(sqlcdb.CompetitionTrack{ID: 1, Levels: []byte(`{}`), Metadata: nil})
	if string(track.Levels) != "[]" || string(track.Metadata) != "{}" {
		t.Errorf("track fallbacks: levels=%s metadata=%s", track.Levels, track.Metadata)
	}
}

func TestCompetitionTagCursor(t *testing.T) {
	for _, c := range []struct {
		sortOrder int16
		id        int32
	}{{0, 1}, {-32768, 7}, {32767, 2147483647}} {
		s, id, err := decodeTagCursor(encodeTagCursor(c.sortOrder, c.id))
		if err != nil || s != c.sortOrder || id != c.id {
			t.Errorf("round trip (%d,%d) = (%d,%d,%v)", c.sortOrder, c.id, s, id, err)
		}
	}
	for _, raw := range []string{"10", "x|1", "1|-1", "40000|1", "1|x"} {
		if _, _, err := decodeTagCursor(base64.RawURLEncoding.EncodeToString([]byte(raw))); err == nil {
			t.Errorf("cursor %q should be rejected", raw)
		}
	}
	if _, _, err := decodeTagCursor("%%%"); err == nil {
		t.Error("non-base64 cursor should be rejected")
	}
}

func TestValidateSnapshotRequest(t *testing.T) {
	id1, id2 := uuid.NewString(), uuid.NewString()
	ok := []*knowledgev1.GetContentSnapshotRequest{
		{PaperId: id1, PaperRevision: 2},
		{PaperId: id1, PaperRevision: 1, MetadataOnly: true},
		{Problems: []*knowledgev1.ContentItemRef{{ContentId: id1, Revision: 1}, {ContentId: id2, Revision: 3}}},
	}
	for i, req := range ok {
		if err := validateSnapshotRequest(req); err != nil {
			t.Errorf("valid request %d rejected: %v", i, err)
		}
	}
	tooMany := make([]*knowledgev1.ContentItemRef, maxSnapshotProblems+1)
	for i := range tooMany {
		tooMany[i] = &knowledgev1.ContentItemRef{ContentId: uuid.NewString(), Revision: 1}
	}
	bad := map[string]*knowledgev1.GetContentSnapshotRequest{
		"empty":            {},
		"both":             {PaperId: id1, PaperRevision: 1, Problems: []*knowledgev1.ContentItemRef{{ContentId: id2, Revision: 1}}},
		"paper not uuid":   {PaperId: "paper-1", PaperRevision: 1},
		"paper revision 0": {PaperId: id1},
		"stray revision":   {PaperRevision: 1, Problems: []*knowledgev1.ContentItemRef{{ContentId: id2, Revision: 1}}},
		"problem not uuid": {Problems: []*knowledgev1.ContentItemRef{{ContentId: "p", Revision: 1}}},
		"problem rev 0":    {Problems: []*knowledgev1.ContentItemRef{{ContentId: id1}}},
		"duplicate":        {Problems: []*knowledgev1.ContentItemRef{{ContentId: id1, Revision: 1}, {ContentId: id1, Revision: 2}}},
		"too many":         {Problems: tooMany},
	}
	for name, req := range bad {
		if err := validateSnapshotRequest(req); status.Code(err) != codes.InvalidArgument {
			t.Errorf("%s: want InvalidArgument, got %v", name, err)
		}
	}
}

// 部署开关关闭时，面向用户的竞赛接口不碰数据库即拒绝（pool 为 nil 也不会 panic）。
func TestCompetitionAccessDisabledBeforeDatabase(t *testing.T) {
	t.Setenv(competition.EnabledStagesEnv, "")
	srv := NewKnowledgeServer(nil, nil)
	ctx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uuid.New(), Type: auth.TokenAccess})

	if _, err := srv.ListCompetitionTracks(context.Background(), &knowledgev1.ListCompetitionTracksRequest{}); status.Code(err) != codes.Unauthenticated {
		t.Errorf("anonymous ListCompetitionTracks: want Unauthenticated, got %v", err)
	}
	if _, err := srv.ListCompetitionTracks(ctx, &knowledgev1.ListCompetitionTracksRequest{SubjectId: -1}); status.Code(err) != codes.InvalidArgument {
		t.Errorf("negative subject: want InvalidArgument, got %v", err)
	}
	resp, err := srv.ListCompetitionTracks(ctx, &knowledgev1.ListCompetitionTracksRequest{SubjectId: 1})
	if err != nil {
		t.Fatalf("ListCompetitionTracks: %v", err)
	}
	if resp.Access.GetAllowed() || resp.Access.GetReason() != competition.ReasonDisabled || len(resp.Tracks) != 0 {
		t.Fatalf("disabled deployment should report access, got %+v", resp)
	}

	denied := map[string]error{}
	_, denied["SetCompetitionEnrollment"] = srv.SetCompetitionEnrollment(ctx, &knowledgev1.SetCompetitionEnrollmentRequest{TrackId: 1, Joined: true})
	_, denied["GetCompetitionTree"] = srv.GetCompetitionTree(ctx, &knowledgev1.GetCompetitionTreeRequest{TrackId: 1})
	_, denied["ListCompetitionTags"] = srv.ListCompetitionTags(ctx, &knowledgev1.ListCompetitionTagsRequest{SubjectId: 1})
	for name, err := range denied {
		if status.Code(err) != codes.PermissionDenied || status.Convert(err).Message() != competition.ReasonDisabled {
			t.Errorf("%s: want PermissionDenied %s, got %v", name, competition.ReasonDisabled, err)
		}
	}

	if _, err := srv.ListCompetitionTags(ctx, &knowledgev1.ListCompetitionTagsRequest{Facet: "school"}); status.Code(err) != codes.InvalidArgument {
		t.Errorf("bad facet: want InvalidArgument, got %v", err)
	}
	if _, err := srv.ListCompetitionTags(ctx, &knowledgev1.ListCompetitionTagsRequest{Cursor: "%%%"}); status.Code(err) != codes.InvalidArgument {
		t.Errorf("bad cursor: want InvalidArgument, got %v", err)
	}
	if _, err := srv.ListCompetitionTags(ctx, &knowledgev1.ListCompetitionTagsRequest{Limit: -1}); status.Code(err) != codes.InvalidArgument {
		t.Errorf("negative limit: want InvalidArgument, got %v", err)
	}
}

func TestCompetitionInternalCallerChecks(t *testing.T) {
	srv := NewKnowledgeServer(nil, nil)
	user := uuid.New()
	claimsCtx := func(c *auth.Claims) context.Context {
		return auth.ContextWithClaims(context.Background(), c)
	}
	access := claimsCtx(&auth.Claims{UserID: user, Type: auth.TokenAccess})
	fromMistake := claimsCtx(&auth.Claims{UserID: user, Type: auth.TokenInternal, Service: mirrorCallerService})
	fromPractice := claimsCtx(&auth.Claims{UserID: user, Type: auth.TokenInternal, Service: snapshotCallerService})
	practiceNoUser := claimsCtx(&auth.Claims{Type: auth.TokenInternal, Service: snapshotCallerService})
	devFallback := claimsCtx(&auth.Claims{UserID: user})

	for name, ctx := range map[string]context.Context{"access": access, "practice": fromPractice, "dev": devFallback} {
		if _, err := srv.MirrorCompetitionTags(ctx, &knowledgev1.MirrorCompetitionTagsRequest{}); status.Code(err) != codes.PermissionDenied {
			t.Errorf("MirrorCompetitionTags from %s: want PermissionDenied, got %v", name, err)
		}
	}
	if _, err := srv.MirrorCompetitionTags(fromMistake, &knowledgev1.MirrorCompetitionTagsRequest{Limit: -1}); status.Code(err) != codes.InvalidArgument {
		t.Errorf("mirror negative limit: want InvalidArgument, got %v", err)
	}

	valid := &knowledgev1.GetContentSnapshotRequest{PaperId: uuid.NewString(), PaperRevision: 1}
	for name, ctx := range map[string]context.Context{"access": access, "mistake": fromMistake, "dev": devFallback} {
		if _, err := srv.GetContentSnapshot(ctx, valid); status.Code(err) != codes.PermissionDenied {
			t.Errorf("GetContentSnapshot from %s: want PermissionDenied, got %v", name, err)
		}
	}
	if _, err := srv.GetContentSnapshot(fromPractice, &knowledgev1.GetContentSnapshotRequest{}); status.Code(err) != codes.InvalidArgument {
		t.Errorf("empty snapshot request: want InvalidArgument, got %v", err)
	}
	if _, err := srv.GetContentSnapshot(practiceNoUser, valid); status.Code(err) != codes.Unauthenticated {
		t.Errorf("snapshot without acting user: want Unauthenticated, got %v", err)
	}
	if _, err := srv.GetContentSnapshot(fromPractice, valid); status.Code(err) != codes.Unavailable {
		t.Errorf("valid snapshot should pass the caller check, got %v", err)
	}
}
