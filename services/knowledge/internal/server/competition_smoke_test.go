package server_test

// 冒烟测试：竞赛轨道 RPC 与 catalog 新实体（SMOKE_DATABASE_URL 启用，默认跳过；依赖迁移 000049）。
// 命名空间隔离：专用学科 id 32094（name competition-smoke），该 id 若被其他学科占用则拒绝清理；
// catalog 版本与变更日志经 catalogLock 与其他冒烟串行化。

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/competition"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/server"
)

// 学科 id 由 identity 序列分配，真实学科会占用 90 之后的小号，故用高位 id。
const (
	competitionSmokeSubjectID   = 32094
	competitionSmokeSubjectName = "competition-smoke"
)

type competitionSmokeFixture struct {
	trackID                    int32
	curriculumKp               int64
	chapter, section, kpJunior int64
	kpSenior, kpDeprecated     int64
	edgeExtends, edgePrereq    int64
	edgeDraft                  int64
	tagIDs                     map[string]int32
	junior, senior, noGrade    uuid.UUID
}

func cleanCompetitionSmoke(t *testing.T, ctx context.Context, pool *pgxpool.Pool, users []uuid.UUID) {
	t.Helper()
	var name string
	err := pool.QueryRow(ctx, `SELECT name FROM subjects WHERE id = $1`, competitionSmokeSubjectID).Scan(&name)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		t.Fatal(err)
	}
	if err == nil && name != competitionSmokeSubjectName {
		t.Fatalf("subject id %d belongs to %q; refusing to clean it", competitionSmokeSubjectID, name)
	}
	stmts := []string{
		`DELETE FROM catalog_changes
		 WHERE (entity_type IN ('knowledge_point','competition_node') AND entity_id IN (SELECT id::text FROM knowledge_points WHERE subject_id = $1))
		    OR (entity_type IN ('knowledge_edge','competition_edge') AND entity_id IN (SELECT e.id::text FROM knowledge_edges e
		        JOIN knowledge_points k ON k.id IN (e.from_kp, e.to_kp) WHERE k.subject_id = $1))
		    OR (entity_type = 'competition_track' AND entity_id IN (SELECT id::text FROM competition_tracks WHERE subject_id = $1))`,
		`DELETE FROM user_competition_tracks WHERE track_id IN (SELECT id FROM competition_tracks WHERE subject_id = $1)`,
		`DELETE FROM knowledge_edges WHERE from_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1)
		    OR to_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1)`,
		`DELETE FROM knowledge_points WHERE subject_id = $1`,
		`DELETE FROM competition_tags WHERE subject_id = $1`,
		`DELETE FROM competition_tracks WHERE subject_id = $1`,
		`DELETE FROM subjects WHERE id = $1`,
	}
	for _, stmt := range stmts {
		if _, err := pool.Exec(ctx, stmt, competitionSmokeSubjectID); err != nil {
			t.Fatalf("clean competition smoke: %v", err)
		}
	}
	if len(users) > 0 {
		if _, err := pool.Exec(ctx, `DELETE FROM users WHERE id = ANY($1::uuid[])`, users); err != nil {
			t.Fatalf("clean competition smoke users: %v", err)
		}
	}
}

func seedCompetitionSmoke(t *testing.T, ctx context.Context, pool *pgxpool.Pool) competitionSmokeFixture {
	t.Helper()
	f := competitionSmokeFixture{tagIDs: map[string]int32{}, junior: uuid.New(), senior: uuid.New(), noGrade: uuid.New()}
	exec := func(sql string, args ...any) {
		t.Helper()
		if _, err := pool.Exec(ctx, sql, args...); err != nil {
			t.Fatalf("seed %q: %v", sql, err)
		}
	}
	scan := func(dst any, sql string, args ...any) {
		t.Helper()
		if err := pool.QueryRow(ctx, sql, args...).Scan(dst); err != nil {
			t.Fatalf("seed %q: %v", sql, err)
		}
	}
	exec(`INSERT INTO subjects (id, name) VALUES ($1, $2)`, competitionSmokeSubjectID, competitionSmokeSubjectName)
	scan(&f.trackID, `INSERT INTO competition_tracks (subject_id, code, name, levels, metadata, sort_order)
		VALUES ($1, 'ksmoke-olympiad', '冒烟竞赛',
		'[{"code":"junior-a","name":"初中组","sort_order":1,"stages":["junior"]},{"code":"senior-a","name":"高中组","sort_order":2,"stages":["senior"]}]',
		'{"version":"0.1.0-draft","review_status":"draft"}', 10) RETURNING id::int`, competitionSmokeSubjectID)

	scan(&f.curriculumKp, `INSERT INTO knowledge_points (subject_id, name, level, sort_order, code)
		VALUES ($1, '课内整除', 3, 10, 'ksmoke.cp.1') RETURNING id`, competitionSmokeSubjectID)
	scan(&f.chapter, `INSERT INTO knowledge_points (subject_id, track_id, name, level, sort_order, code)
		VALUES ($1, $2, '数论', 1, 10, 'ksmoke.comp.1') RETURNING id`, competitionSmokeSubjectID, f.trackID)
	scan(&f.section, `INSERT INTO knowledge_points (subject_id, track_id, parent_id, name, level, sort_order, code)
		VALUES ($1, $2, $3, '同余', 2, 10, 'ksmoke.comp.1.1') RETURNING id`, competitionSmokeSubjectID, f.trackID, f.chapter)
	scan(&f.kpJunior, `INSERT INTO knowledge_points (subject_id, track_id, parent_id, name, level, sort_order, code,
		competition_level, summary, detail)
		VALUES ($1, $2, $3, '同余运算', 3, 10, 'ksmoke.comp.1.1.1', 'junior-a', '模运算保持加减乘',
		'{"formulas":["a\\equiv b \\pmod m"]}') RETURNING id`, competitionSmokeSubjectID, f.trackID, f.section)
	scan(&f.kpSenior, `INSERT INTO knowledge_points (subject_id, track_id, parent_id, name, level, sort_order, code, competition_level)
		VALUES ($1, $2, $3, '费马小定理', 3, 20, 'ksmoke.comp.1.1.2', 'senior-a') RETURNING id`, competitionSmokeSubjectID, f.trackID, f.section)
	scan(&f.kpDeprecated, `INSERT INTO knowledge_points (subject_id, track_id, parent_id, name, level, sort_order, code, competition_level, deprecated)
		VALUES ($1, $2, $3, '已下线节点', 3, 30, 'ksmoke.comp.1.1.3', 'senior-a', true) RETURNING id`, competitionSmokeSubjectID, f.trackID, f.section)

	scan(&f.edgeExtends, `INSERT INTO knowledge_edges (from_kp, to_kp, type, weight, reviewed)
		VALUES ($1, $2, 'EXTENDS', 0.8, true) RETURNING id`, f.curriculumKp, f.kpJunior)
	scan(&f.edgePrereq, `INSERT INTO knowledge_edges (from_kp, to_kp, type, weight, reviewed)
		VALUES ($1, $2, 'PREREQUISITE', 1.0, true) RETURNING id`, f.kpJunior, f.kpSenior)
	scan(&f.edgeDraft, `INSERT INTO knowledge_edges (from_kp, to_kp, type, weight, reviewed)
		VALUES ($1, $2, 'RELATED', 0.5, false) RETURNING id`, f.kpJunior, f.kpSenior)

	for _, tag := range []struct {
		code, facet, name, stages, visibility string
		sortOrder                             int
		deprecated                            bool
	}{
		{"contest.ksmoke.junior", "contest", "冒烟初中赛", "{junior}", "visible", 10, false},
		{"topic.ksmoke.hidden", "topic", "冒烟隐藏专题", "{junior,senior}", "hidden", 20, false},
		{"topic.ksmoke.disabled", "topic", "冒烟停用专题", "{junior}", "disabled", 30, false},
		{"topic.ksmoke.deprecated", "topic", "冒烟弃用专题", "{junior}", "visible", 40, true},
		{"contest.ksmoke.senior", "contest", "冒烟高中赛", "{senior}", "visible", 50, false},
	} {
		var id int32
		scan(&id, `INSERT INTO competition_tags (code, facet, subject_id, track_id, name, stages, visibility, origin, sort_order, deprecated)
			VALUES ($1, $2, $3, $4, $5, $6::text[], $7, 'seed', $8, $9) RETURNING id`,
			tag.code, tag.facet, competitionSmokeSubjectID, f.trackID, tag.name, tag.stages, tag.visibility, tag.sortOrder, tag.deprecated)
		f.tagIDs[tag.code] = id
	}

	exec(`INSERT INTO users (id, grade) VALUES ($1, 8), ($2, 11), ($3, NULL)`, f.junior, f.senior, f.noGrade)
	return f
}

func requireCompetitionSchema(t *testing.T, ctx context.Context, pool *pgxpool.Pool) {
	t.Helper()
	var reg *string
	if err := pool.QueryRow(ctx, `SELECT to_regclass('competition_tracks')::text`).Scan(&reg); err != nil {
		t.Fatalf("probe competition_tracks: %v", err)
	}
	if reg == nil {
		t.Skip("competition_tracks 不存在（迁移 000049 未应用），跳过竞赛冒烟")
	}
}

func TestCompetitionSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	t.Cleanup(pool.Close)
	catalogLock(t, ctx, pool)
	requireCatalogChanges(t, ctx, pool)
	requireCompetitionSchema(t, ctx, pool)

	cleanCompetitionSmoke(t, ctx, pool, nil)
	f := seedCompetitionSmoke(t, ctx, pool)
	t.Cleanup(func() { cleanCompetitionSmoke(t, ctx, pool, []uuid.UUID{f.junior, f.senior, f.noGrade}) })

	srv := server.NewKnowledgeServer(pool, fakeStats{})
	userCtx := func(uid uuid.UUID) context.Context {
		return auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid, Type: auth.TokenAccess})
	}
	juniorCtx, seniorCtx, noGradeCtx := userCtx(f.junior), userCtx(f.senior), userCtx(f.noGrade)

	t.Run("access gate", func(t *testing.T) {
		t.Setenv(competition.EnabledStagesEnv, "")
		resp, err := srv.ListCompetitionTracks(juniorCtx, &knowledgev1.ListCompetitionTracksRequest{SubjectId: competitionSmokeSubjectID})
		if err != nil || resp.Access.GetAllowed() || resp.Access.GetReason() != competition.ReasonDisabled || len(resp.Tracks) != 0 {
			t.Fatalf("disabled: resp=%+v err=%v", resp, err)
		}

		t.Setenv(competition.EnabledStagesEnv, "junior")
		resp, err = srv.ListCompetitionTracks(seniorCtx, &knowledgev1.ListCompetitionTracksRequest{SubjectId: competitionSmokeSubjectID})
		if err != nil || resp.Access.GetAllowed() || resp.Access.GetReason() != competition.ReasonStageDisabled || len(resp.Tracks) != 0 {
			t.Fatalf("senior with junior-only: resp=%+v err=%v", resp, err)
		}
		_, err = srv.GetCompetitionTree(seniorCtx, &knowledgev1.GetCompetitionTreeRequest{TrackId: f.trackID})
		if status.Code(err) != codes.PermissionDenied || status.Convert(err).Message() != competition.ReasonStageDisabled {
			t.Fatalf("senior GetCompetitionTree: %v", err)
		}
		for name, c := range map[string]context.Context{"junior": juniorCtx, "no grade": noGradeCtx} {
			resp, err := srv.ListCompetitionTracks(c, &knowledgev1.ListCompetitionTracksRequest{SubjectId: competitionSmokeSubjectID})
			if err != nil || !resp.Access.GetAllowed() || len(resp.Tracks) != 1 {
				t.Fatalf("%s: resp=%+v err=%v", name, resp, err)
			}
		}
	})

	t.Run("tracks and enrollment", func(t *testing.T) {
		t.Setenv(competition.EnabledStagesEnv, "junior")
		resp, err := srv.ListCompetitionTracks(juniorCtx, &knowledgev1.ListCompetitionTracksRequest{SubjectId: competitionSmokeSubjectID})
		if err != nil {
			t.Fatal(err)
		}
		track := resp.Tracks[0]
		if track.Id != f.trackID || track.Code != "ksmoke-olympiad" || track.Joined || track.ReviewStatus != "draft" ||
			len(track.Levels) != 2 || track.Levels[0].Code != "junior-a" || track.Levels[1].Stages[0] != "senior" {
			t.Fatalf("track = %+v", track)
		}
		set, err := srv.SetCompetitionEnrollment(juniorCtx, &knowledgev1.SetCompetitionEnrollmentRequest{TrackId: f.trackID, Joined: true})
		if err != nil || !set.Track.Joined {
			t.Fatalf("join: %+v %v", set, err)
		}
		if _, err := srv.SetCompetitionEnrollment(juniorCtx, &knowledgev1.SetCompetitionEnrollmentRequest{TrackId: f.trackID, Joined: true}); err != nil {
			t.Fatalf("join twice should be idempotent: %v", err)
		}
		resp, err = srv.ListCompetitionTracks(juniorCtx, &knowledgev1.ListCompetitionTracksRequest{SubjectId: competitionSmokeSubjectID})
		if err != nil || !resp.Tracks[0].Joined {
			t.Fatalf("joined flag after join: %+v %v", resp, err)
		}
		other, err := srv.ListCompetitionTracks(noGradeCtx, &knowledgev1.ListCompetitionTracksRequest{SubjectId: competitionSmokeSubjectID})
		if err != nil || other.Tracks[0].Joined {
			t.Fatalf("enrollment must be per user: %+v %v", other, err)
		}
		if set, err = srv.SetCompetitionEnrollment(juniorCtx, &knowledgev1.SetCompetitionEnrollmentRequest{TrackId: f.trackID}); err != nil || set.Track.Joined {
			t.Fatalf("leave: %+v %v", set, err)
		}
		if _, err := srv.SetCompetitionEnrollment(juniorCtx, &knowledgev1.SetCompetitionEnrollmentRequest{TrackId: 32000, Joined: true}); status.Code(err) != codes.NotFound {
			t.Fatalf("unknown track: %v", err)
		}
	})

	t.Run("competition tree and curriculum tree separation", func(t *testing.T) {
		t.Setenv(competition.EnabledStagesEnv, "junior")
		tree, err := srv.GetCompetitionTree(noGradeCtx, &knowledgev1.GetCompetitionTreeRequest{TrackId: f.trackID})
		if err != nil {
			t.Fatal(err)
		}
		wantNodes := []int64{f.chapter, f.section, f.kpJunior, f.kpSenior}
		if len(tree.Nodes) != len(wantNodes) {
			t.Fatalf("nodes = %+v", tree.Nodes)
		}
		for i, id := range wantNodes {
			if tree.Nodes[i].Id != id {
				t.Fatalf("nodes[%d] = %d, want %d", i, tree.Nodes[i].Id, id)
			}
		}
		if n := tree.Nodes[2]; n.CompetitionLevel != "junior-a" || n.ParentId == nil || *n.ParentId != f.section || n.Summary == "" || n.TrackId != f.trackID {
			t.Fatalf("level-3 node = %+v", n)
		}
		if len(tree.Edges) != 2 || tree.Edges[0].Id != f.edgeExtends || tree.Edges[1].Id != f.edgePrereq {
			t.Fatalf("edges = %+v", tree.Edges)
		}
		if e := tree.Edges[0]; !e.CrossesCurriculum || e.FromName != "课内整除" || e.Type != "EXTENDS" {
			t.Fatalf("cross edge = %+v", e)
		}
		if e := tree.Edges[1]; e.CrossesCurriculum || e.ToName != "费马小定理" {
			t.Fatalf("track edge = %+v", e)
		}

		curriculum, err := srv.GetTree(noGradeCtx, &knowledgev1.GetTreeRequest{SubjectId: competitionSmokeSubjectID})
		if err != nil {
			t.Fatal(err)
		}
		if len(curriculum.Nodes) != 1 || curriculum.Nodes[0].Kp.Id != f.curriculumKp {
			t.Fatalf("GetTree must exclude track nodes: %+v", curriculum.Nodes)
		}
	})

	t.Run("user tag vocabulary", func(t *testing.T) {
		t.Setenv(competition.EnabledStagesEnv, "junior")
		list := func(cursor string, limit int32) *knowledgev1.ListCompetitionTagsResponse {
			t.Helper()
			resp, err := srv.ListCompetitionTags(juniorCtx, &knowledgev1.ListCompetitionTagsRequest{
				SubjectId: competitionSmokeSubjectID, Cursor: cursor, Limit: limit,
			})
			if err != nil {
				t.Fatal(err)
			}
			return resp
		}
		page1 := list("", 1)
		if len(page1.Tags) != 1 || page1.Tags[0].Code != "contest.ksmoke.junior" || page1.NextCursor == "" {
			t.Fatalf("page1 = %+v", page1)
		}
		page2 := list(page1.NextCursor, 1)
		if len(page2.Tags) != 1 || page2.Tags[0].Code != "topic.ksmoke.hidden" || page2.NextCursor != "" {
			t.Fatalf("page2 = %+v", page2)
		}
		topics, err := srv.ListCompetitionTags(juniorCtx, &knowledgev1.ListCompetitionTagsRequest{SubjectId: competitionSmokeSubjectID, Facet: "topic"})
		if err != nil || len(topics.Tags) != 1 || topics.Tags[0].Visibility != "hidden" {
			t.Fatalf("topic facet = %+v %v", topics, err)
		}

		t.Setenv(competition.EnabledStagesEnv, "junior,senior")
		all := list("", 0)
		var got []string
		for _, tag := range all.Tags {
			got = append(got, tag.Code)
		}
		if fmt.Sprint(got) != "[contest.ksmoke.junior topic.ksmoke.hidden contest.ksmoke.senior]" {
			t.Fatalf("junior+senior tags = %v", got)
		}
	})

	t.Run("internal tag mirror", func(t *testing.T) {
		mirrorCtx := auth.ContextWithClaims(ctx, &auth.Claims{Type: auth.TokenInternal, Service: "mistake-svc"})
		seen := map[string]*knowledgev1.CompetitionTag{}
		req := &knowledgev1.MirrorCompetitionTagsRequest{Limit: 2}
		for page := 0; ; page++ {
			if page > 1000 {
				t.Fatal("mirror pagination does not terminate")
			}
			resp, err := srv.MirrorCompetitionTags(mirrorCtx, req)
			if err != nil {
				t.Fatal(err)
			}
			for _, tag := range resp.Tags {
				if _, dup := seen[tag.Code]; dup {
					t.Fatalf("tag %s returned twice", tag.Code)
				}
				seen[tag.Code] = tag
			}
			if !resp.HasMore {
				break
			}
			last := resp.Tags[len(resp.Tags)-1]
			req = &knowledgev1.MirrorCompetitionTagsRequest{
				AfterUpdatedAt: timestamppb.New(last.UpdatedAt.AsTime()), AfterId: last.Id, Limit: 2,
			}
		}
		for code, id := range f.tagIDs {
			tag, ok := seen[code]
			if !ok || tag.Id != id {
				t.Fatalf("mirror missing %s (got %+v)", code, tag)
			}
		}
		if !seen["topic.ksmoke.deprecated"].Deprecated || seen["topic.ksmoke.disabled"].Visibility != "disabled" {
			t.Fatal("mirror must include deprecated and disabled tags with their state")
		}
		if seen["contest.ksmoke.junior"].TrackId != f.trackID || seen["contest.ksmoke.junior"].Origin != "seed" {
			t.Fatalf("mirror tag fields = %+v", seen["contest.ksmoke.junior"])
		}
	})

	t.Run("catalog snapshot", func(t *testing.T) {
		resp, err := srv.CatalogPull(noGradeCtx, &knowledgev1.CatalogPullRequest{Version: 0})
		if err != nil || !resp.FullSnapshot {
			t.Fatalf("snapshot: %v", err)
		}
		var snap struct {
			KnowledgePoints  []map[string]any `json:"knowledge_points"`
			KnowledgeEdges   []map[string]any `json:"knowledge_edges"`
			CompetitionTrack []map[string]any `json:"competition_tracks"`
			CompetitionNodes []map[string]any `json:"competition_nodes"`
			CompetitionEdges []map[string]any `json:"competition_edges"`
		}
		if err := json.Unmarshal(resp.Payload, &snap); err != nil {
			t.Fatal(err)
		}
		ids := func(items []map[string]any) map[int64]map[string]any {
			out := map[int64]map[string]any{}
			for _, item := range items {
				out[int64(item["id"].(float64))] = item
			}
			return out
		}
		points, edges := ids(snap.KnowledgePoints), ids(snap.KnowledgeEdges)
		tracks, nodes, compEdges := ids(snap.CompetitionTrack), ids(snap.CompetitionNodes), ids(snap.CompetitionEdges)
		if points[f.curriculumKp] == nil || points[f.kpJunior] != nil || points[f.chapter] != nil {
			t.Fatal("knowledge_points must hold curriculum points only")
		}
		if edges[f.edgeExtends] != nil || edges[f.edgePrereq] != nil {
			t.Fatal("knowledge_edges must exclude edges touching track nodes")
		}
		track := tracks[int64(f.trackID)]
		if track == nil {
			t.Fatal("competition_tracks missing smoke track")
		}
		if levels, ok := track["levels"].([]any); !ok || len(levels) != 2 {
			t.Fatalf("track levels should be a JSON array: %v", track["levels"])
		}
		node := nodes[f.kpJunior]
		if node == nil || nodes[f.chapter] == nil || nodes[f.kpDeprecated] != nil || nodes[f.curriculumKp] != nil {
			t.Fatal("competition_nodes must hold non-deprecated track nodes only")
		}
		if _, has := node["grade_range"]; has {
			t.Fatal("competition node must not carry grade_range")
		}
		if detail, ok := node["detail"].(map[string]any); !ok || detail["formulas"] == nil {
			t.Fatalf("competition node detail should be a JSON object: %v", node["detail"])
		}
		if compEdges[f.edgeExtends] == nil || compEdges[f.edgePrereq] == nil || compEdges[f.edgeDraft] != nil {
			t.Fatal("competition_edges must hold reviewed edges touching track nodes")
		}
	})

	t.Run("catalog diff", func(t *testing.T) {
		var v0 int64
		if err := pool.QueryRow(ctx, `SELECT version FROM catalog_meta WHERE id = 1`).Scan(&v0); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `UPDATE catalog_meta SET version = $1 WHERE id = 1`, v0+1); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() {
			if _, err := pool.Exec(ctx, `UPDATE catalog_meta SET version = $1 WHERE id = 1`, v0); err != nil {
				t.Errorf("restore catalog version: %v", err)
			}
		})
		for _, c := range []struct {
			entityType string
			id         int64
		}{
			{"competition_edge", f.edgeDraft},
			{"competition_edge", f.edgeExtends},
			{"competition_node", f.kpJunior},
			{"competition_node", f.kpDeprecated},
			{"competition_track", int64(f.trackID)},
			{"knowledge_point", f.kpJunior},
		} {
			if _, err := pool.Exec(ctx, `INSERT INTO catalog_changes (version, entity_type, entity_id, op)
				VALUES ($1, $2, $3, 'upsert')`, v0+1, c.entityType, fmt.Sprint(c.id)); err != nil {
				t.Fatal(err)
			}
		}
		resp, err := srv.CatalogPull(noGradeCtx, &knowledgev1.CatalogPullRequest{Version: v0})
		if err != nil || resp.FullSnapshot {
			t.Fatalf("diff expected: full=%v err=%v", resp.GetFullSnapshot(), err)
		}
		var body struct {
			Changes []struct {
				EntityType string          `json:"entity_type"`
				EntityID   string          `json:"entity_id"`
				Op         string          `json:"op"`
				Payload    json.RawMessage `json:"payload"`
			} `json:"changes"`
		}
		if err := json.Unmarshal(resp.Payload, &body); err != nil {
			t.Fatal(err)
		}
		want := []string{
			fmt.Sprintf("knowledge_point/%d/delete", f.kpJunior),
			fmt.Sprintf("competition_track/%d/upsert", f.trackID),
			fmt.Sprintf("competition_node/%d/upsert", f.kpJunior),
			fmt.Sprintf("competition_node/%d/delete", f.kpDeprecated),
			fmt.Sprintf("competition_edge/%d/upsert", f.edgeExtends),
			fmt.Sprintf("competition_edge/%d/delete", f.edgeDraft),
		}
		var got []string
		for _, c := range body.Changes {
			got = append(got, c.EntityType+"/"+c.EntityID+"/"+c.Op)
		}
		if fmt.Sprint(got) != fmt.Sprint(want) {
			t.Fatalf("diff changes = %v\nwant %v", got, want)
		}
		var node map[string]any
		if err := json.Unmarshal(body.Changes[2].Payload, &node); err != nil || node["competition_level"] != "junior-a" {
			t.Fatalf("competition_node payload = %s", body.Changes[2].Payload)
		}
	})
}
