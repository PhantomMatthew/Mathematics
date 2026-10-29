package server

import (
	"context"
	"encoding/json"
	"net/http"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// 本文件实现 /sync/push 与 /sync/pull（SYNC_PROTOCOL.md §4/§5）。
// 关键点：proto 里 Mutation.payload / MutationResult.server_version / Change.payload /
// CatalogPullResponse.payload 都是 bytes（JSON 编码），REST 侧是内嵌 JSON 对象
// （openapi: payload: {type: object}）——禁止 protojson 直出（会 base64），
// 全部经 json.RawMessage 直通转换。

// ---------- 请求/响应 DTO ----------

type restMutation struct {
	MutationID      string          `json:"mutation_id"`
	EntityType      string          `json:"entity_type"`
	EntityID        string          `json:"entity_id"`
	Op              string          `json:"op"`
	BaseSeq         int64           `json:"base_seq"`
	ClientUpdatedAt string          `json:"client_updated_at"`
	Payload         json.RawMessage `json:"payload"` // 内嵌 JSON 对象 ↔ proto bytes
}

type restMutationResult struct {
	MutationID    string          `json:"mutation_id"`
	Status        string          `json:"status"`
	EntityID      string          `json:"entity_id,omitempty"`
	EntityType    string          `json:"entity_type,omitempty"` // 回显自请求批次（Android applyConflict 按 scope+entityType 找表）
	SyncSeq       int64           `json:"sync_seq"`
	ServerVersion json.RawMessage `json:"server_version,omitempty"` // conflict 时：bytes → 内嵌对象
	Code          string          `json:"code,omitempty"`
	Message       string          `json:"message,omitempty"`
}

type restPushResponse struct {
	Scope      string               `json:"scope"`
	Results    []restMutationResult `json:"results"`
	ServerTime string               `json:"server_time,omitempty"`
}

type restChange struct {
	SyncSeq    int64           `json:"sync_seq"`
	EntityType string          `json:"entity_type"`
	EntityID   string          `json:"entity_id"`
	Op         string          `json:"op"`
	UpdatedAt  string          `json:"updated_at,omitempty"`
	Payload    json.RawMessage `json:"payload,omitempty"` // op=delete 时缺省
}

type restPullResponse struct {
	Scope      string       `json:"scope"`
	Changes    []restChange `json:"changes"`
	NextCursor int64        `json:"next_cursor"`
	HasMore    bool         `json:"has_more"`
	ServerTime string       `json:"server_time,omitempty"`
}

// ---------- POST /sync/push ----------

// 网关按 scope 路由到属主服务（SYNC_PROTOCOL.md §2）；catalog 仅下行，push 返回 400。
func (s *Server) handleSyncPush(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Scope     string         `json:"scope"`
		Mutations []restMutation `json:"mutations"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if len(body.Mutations) == 0 {
		writeError(w, r, http.StatusBadRequest, "MALFORMED_BATCH", "mutations 不能为空")
		return
	}
	ctx := upstream.Context(r)

	switch body.Scope {
	case "user_data":
		s.pushUserData(w, r, ctx, body.Mutations)
	case "review_data":
		s.pushReviewData(w, r, ctx, body.Mutations)
	case "practice_data":
		s.pushPracticeData(w, r, ctx, body.Mutations)
	case "catalog":
		writeError(w, r, http.StatusBadRequest, "CATALOG_READ_ONLY", "catalog 域仅下行（SYNC_PROTOCOL.md §2）")
	default:
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "未知 scope: "+body.Scope)
	}
}

// entityTypesByMutation 请求批次的 mutation_id → entity_type（结果回显用）。
func entityTypesByMutation(ms []restMutation) map[string]string {
	m := make(map[string]string, len(ms))
	for _, mu := range ms {
		m[mu.MutationID] = mu.EntityType
	}
	return m
}

func (s *Server) pushUserData(w http.ResponseWriter, r *http.Request, ctx context.Context, ms []restMutation) {
	req := &mistakev1.SyncPushRequest{}
	for _, mu := range ms {
		m := &mistakev1.Mutation{
			MutationId: mu.MutationID,
			EntityType: mu.EntityType,
			EntityId:   mu.EntityID,
			Op:         mu.Op,
			BaseSeq:    mu.BaseSeq,
			Payload:    mu.Payload, // json.RawMessage 即 []byte，内嵌对象原样转发
		}
		if mu.ClientUpdatedAt != "" {
			t, err := time.Parse(time.RFC3339Nano, mu.ClientUpdatedAt)
			if err != nil {
				writeError(w, r, http.StatusBadRequest, "MALFORMED_BATCH", "client_updated_at 必须是 RFC3339: "+mu.ClientUpdatedAt)
				return
			}
			m.ClientUpdatedAt = timestamppb.New(t)
		}
		req.Mutations = append(req.Mutations, m)
	}
	resp, err := s.up.Mistake.SyncPush(ctx, req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	types := entityTypesByMutation(ms)
	out := restPushResponse{Scope: "user_data", Results: []restMutationResult{}, ServerTime: rfc3339(resp.ServerTime)}
	for _, res := range resp.Results {
		out.Results = append(out.Results, restMutationResult{
			MutationID:    res.MutationId,
			Status:        res.Status,
			EntityID:      res.EntityId,
			EntityType:    types[res.MutationId],
			SyncSeq:       res.SyncSeq,
			ServerVersion: json.RawMessage(res.ServerVersion), // bytes → 内嵌对象
			Code:          res.Code,
			Message:       res.Message,
		})
	}
	writeJSON(w, http.StatusOK, out)
}

// review_data：payload 是 review_log 实体 JSON（{id, plan_id, mistake_id, grade,
// duration_ms, reviewed_at}，对齐 Android ReviewLog / iOS ReviewLog），
// protojson 反序列化为 SubmitReviewLogRequest。append-only，无冲突。
func (s *Server) pushReviewData(w http.ResponseWriter, r *http.Request, ctx context.Context, ms []restMutation) {
	req := &reviewv1.SyncPushRequest{}
	for _, mu := range ms {
		log := &reviewv1.SubmitReviewLogRequest{}
		if len(mu.Payload) > 0 {
			if err := pjUnmarshal(mu.Payload, log); err != nil {
				writeError(w, r, http.StatusBadRequest, "MALFORMED_BATCH", "review_log payload 解析失败: "+err.Error())
				return
			}
		}
		if log.Id == "" {
			log.Id = mu.EntityID // payload 未带 id 时以 entity_id 兜底
		}
		req.Mutations = append(req.Mutations, &reviewv1.ReviewLogMutation{MutationId: mu.MutationID, Log: log})
	}
	resp, err := s.up.Review.SyncPush(ctx, req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	types := entityTypesByMutation(ms)
	out := restPushResponse{Scope: "review_data", Results: []restMutationResult{}, ServerTime: rfc3339(resp.ServerTime)}
	for _, res := range resp.Results {
		out.Results = append(out.Results, restMutationResult{
			MutationID: res.MutationId,
			Status:     res.Status,
			EntityType: types[res.MutationId],
			SyncSeq:    res.SyncSeq,
			Code:       res.Code,
			Message:    res.Message,
		})
	}
	writeJSON(w, http.StatusOK, out)
}

// practice_data：payload 是 practice_attempt JSON（{item_id, problem_id, user_answer,
// duration_ms, attempted_at}）→ AttemptMutation。append-only。
func (s *Server) pushPracticeData(w http.ResponseWriter, r *http.Request, ctx context.Context, ms []restMutation) {
	req := &practicev1.SyncPushRequest{}
	for _, mu := range ms {
		att := &practicev1.AttemptMutation{}
		if len(mu.Payload) > 0 {
			if err := pjUnmarshal(mu.Payload, att); err != nil {
				writeError(w, r, http.StatusBadRequest, "MALFORMED_BATCH", "practice_attempt payload 解析失败: "+err.Error())
				return
			}
		}
		att.MutationId = mu.MutationID
		req.Mutations = append(req.Mutations, att)
	}
	resp, err := s.up.Practice.SyncPush(ctx, req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	types := entityTypesByMutation(ms)
	out := restPushResponse{Scope: "practice_data", Results: []restMutationResult{}, ServerTime: rfc3339(resp.ServerTime)}
	for _, res := range resp.Results {
		out.Results = append(out.Results, restMutationResult{
			MutationID: res.MutationId,
			Status:     res.Status,
			EntityType: types[res.MutationId],
			SyncSeq:    res.SyncSeq,
			Code:       res.Code,
			Message:    res.Message,
		})
	}
	writeJSON(w, http.StatusOK, out)
}

// ---------- GET /sync/pull ----------

// 非 catalog 域用 cursor 参数；catalog 域用 version 参数（§5.3，两端客户端均如此）。
func (s *Server) handleSyncPull(w http.ResponseWriter, r *http.Request) {
	scope := r.URL.Query().Get("scope")
	ctx := upstream.Context(r)

	if scope == "catalog" {
		s.pullCatalog(w, r, ctx)
		return
	}

	cursor, ok := queryInt64(w, r, "cursor", 0)
	if !ok {
		return
	}
	limit, ok := queryInt32(w, r, "limit", 500)
	if !ok {
		return
	}

	switch scope {
	case "user_data":
		resp, err := s.up.Mistake.SyncPull(ctx, &mistakev1.SyncPullRequest{Cursor: cursor, Limit: limit})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		changes := make([]restChange, 0, len(resp.Changes))
		for _, c := range resp.Changes {
			changes = append(changes, restChange{
				SyncSeq:    c.SyncSeq,
				EntityType: c.EntityType,
				EntityID:   c.EntityId,
				Op:         c.Op,
				UpdatedAt:  rfc3339(c.UpdatedAt),
				Payload:    json.RawMessage(c.Payload), // bytes → 内嵌对象；delete 时为空自动省略
			})
		}
		writeJSON(w, http.StatusOK, restPullResponse{
			Scope: scope, Changes: changes, NextCursor: resp.NextCursor,
			HasMore: resp.HasMore, ServerTime: rfc3339(resp.ServerTime),
		})
	case "review_data":
		resp, err := s.up.Review.SyncPull(ctx, &reviewv1.SyncPullRequest{Cursor: cursor, Limit: limit})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		changes := make([]restChange, 0, len(resp.Changes))
		for _, c := range resp.Changes {
			// review.v1.Change 无 updated_at 字段（proto 如此），省略
			changes = append(changes, restChange{
				SyncSeq: c.SyncSeq, EntityType: c.EntityType, EntityID: c.EntityId,
				Op: c.Op, Payload: json.RawMessage(c.Payload),
			})
		}
		writeJSON(w, http.StatusOK, restPullResponse{
			Scope: scope, Changes: changes, NextCursor: resp.NextCursor,
			HasMore: resp.HasMore, ServerTime: rfc3339(resp.ServerTime),
		})
	case "practice_data":
		resp, err := s.up.Practice.SyncPull(ctx, &practicev1.SyncPullRequest{Cursor: cursor, Limit: limit})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		changes := make([]restChange, 0, len(resp.Changes))
		for _, c := range resp.Changes {
			changes = append(changes, restChange{
				SyncSeq: c.SyncSeq, EntityType: c.EntityType, EntityID: c.EntityId,
				Op: c.Op, Payload: json.RawMessage(c.Payload),
			})
		}
		writeJSON(w, http.StatusOK, restPullResponse{
			Scope: scope, Changes: changes, NextCursor: resp.NextCursor,
			HasMore: resp.HasMore, ServerTime: rfc3339(resp.ServerTime),
		})
	default:
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "未知 scope: "+scope)
	}
}

// pullCatalog catalog 域特例（SYNC_PROTOCOL.md §5.3）：
//   - 游标参数是 version（全局版本号），→ knowledge.CatalogPull
//   - full_snapshot=true 时 payload 是 JSON 编码的
//     {subjects, curricula, knowledge_points, knowledge_edges, kp_mappings}
//     快照，**展开为 changes[]**：每个实体一条 upsert（entity_type=subject/curriculum/
//     knowledge_point/knowledge_edge/kp_mapping，entity_id=整数 id 的十进制字符串——Android PullChange.entityId 是 String，
//     iOS 宽松解码字符串/整数皆可），sync_seq=version
//   - full_snapshot=false 时 payload 是 {changes:[{entity_type,entity_id,op,payload?}]} 增量
//     diff（knowledge-svc 按 catalog_changes 日志组装），**逐条直通**为 changes[]——op=upsert
//     带实体 payload，op=delete 无 payload，与 user_data 域删除事件同语义，客户端零改动
//   - next_cursor=version、has_more=false；响应写 ETag 头；If-None-Match 命中 → 304
//   - payload 为空（版本未变）时返回空 changes + 相同 ETag
//
// 全量/增量由 knowledge-svc 决策：日志完整覆盖 (客户端版本, 当前版本] 才下发 diff，
// 否则（新设备 version=0、日志被裁剪或断层）回退全量快照，网关无需感知。
func (s *Server) pullCatalog(w http.ResponseWriter, r *http.Request, ctx context.Context) {
	version, ok := queryInt64(w, r, "version", 0)
	if !ok {
		return
	}
	resp, err := s.up.Knowledge.CatalogPull(ctx, &knowledgev1.CatalogPullRequest{Version: version})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	etag := resp.Etag
	if etag == "" {
		etag = catalogETag(resp.Version)
	}
	w.Header().Set("ETag", etag)
	if etagMatch(r.Header.Get("If-None-Match"), etag) {
		w.WriteHeader(http.StatusNotModified)
		return
	}

	changes := []restChange{}
	if len(resp.Payload) > 0 {
		if resp.FullSnapshot {
			var snap struct {
				Subjects        []json.RawMessage `json:"subjects"`
				KnowledgePoints []json.RawMessage `json:"knowledge_points"`
				KnowledgeEdges  []json.RawMessage `json:"knowledge_edges"`
				Curricula       []json.RawMessage `json:"curricula"`
				KpMappings      []json.RawMessage `json:"kp_mappings"`
			}
			if err := json.Unmarshal(resp.Payload, &snap); err != nil {
				writeError(w, r, http.StatusBadGateway, "BAD_UPSTREAM", "catalog payload 解析失败: "+err.Error())
				return
			}
			appendAll := func(entityType string, entities []json.RawMessage) {
				for _, raw := range entities {
					id, err := catalogEntityID(raw)
					if err != nil {
						continue // 无 id 的实体跳过（不阻断整包下发）
					}
					changes = append(changes, restChange{
						SyncSeq:    resp.Version,
						EntityType: entityType,
						EntityID:   id,
						Op:         "upsert",
						Payload:    raw,
					})
				}
			}
			appendAll("subject", snap.Subjects)
			appendAll("curriculum", snap.Curricula)
			appendAll("knowledge_point", snap.KnowledgePoints)
			appendAll("knowledge_edge", snap.KnowledgeEdges)
			appendAll("kp_mapping", snap.KpMappings)
		} else {
			var diff struct {
				Changes []struct {
					EntityType string          `json:"entity_type"`
					EntityID   string          `json:"entity_id"`
					Op         string          `json:"op"`
					Payload    json.RawMessage `json:"payload"`
				} `json:"changes"`
			}
			if err := json.Unmarshal(resp.Payload, &diff); err != nil {
				writeError(w, r, http.StatusBadGateway, "BAD_UPSTREAM", "catalog diff payload 解析失败: "+err.Error())
				return
			}
			for _, c := range diff.Changes {
				changes = append(changes, restChange{
					SyncSeq:    resp.Version,
					EntityType: c.EntityType,
					EntityID:   c.EntityID,
					Op:         c.Op,
					Payload:    c.Payload, // delete 时为空自动省略
				})
			}
		}
	}

	writeJSON(w, http.StatusOK, restPullResponse{
		Scope:      "catalog",
		Changes:    changes,
		NextCursor: resp.Version,
		HasMore:    false,
		ServerTime: time.Now().UTC().Format(time.RFC3339Nano),
	})
}

// catalogEntityID 提取实体的整数 id → 十进制字符串（catalog id 是 SMALLINT/BIGINT）。
func catalogEntityID(raw json.RawMessage) (string, error) {
	var v struct {
		ID json.Number `json:"id"`
	}
	if err := json.Unmarshal(raw, &v); err != nil {
		return "", err
	}
	return v.ID.String(), nil
}
