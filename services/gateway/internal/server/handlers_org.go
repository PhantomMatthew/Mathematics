package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"time"

	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// ---------- org-svc（班级/教师端，V4 toB） ----------
// 授权全部在 org-svc 内按成员关系 RBAC 判定，网关只做透传 + 协议转换。
// PurgeUserMemberships 是纯内部 RPC，不暴露。

var orgJSON = protojson.MarshalOptions{UseProtoNames: true, EmitUnpopulated: true}

// int64 字段 protojson 会输出为字符串，REST 契约里是数字。
var orgInt64Keys = map[string]bool{"kp_id": true, "total_lapses": true}

func fixInt64(v any) any {
	switch t := v.(type) {
	case map[string]any:
		for k, x := range t {
			if str, ok := x.(string); ok && orgInt64Keys[k] {
				t[k] = json.Number(str)
				continue
			}
			if k == "kp_ids" {
				if arr, ok := x.([]any); ok {
					for i, e := range arr {
						if str, ok := e.(string); ok {
							arr[i] = json.Number(str)
						}
					}
				}
				continue
			}
			t[k] = fixInt64(x)
		}
	case []any:
		for i, x := range t {
			t[i] = fixInt64(x)
		}
	}
	return v
}

func orgBody(m proto.Message) any {
	raw, err := orgJSON.Marshal(m)
	if err != nil {
		return map[string]any{}
	}
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var v any
	if err := dec.Decode(&v); err != nil {
		return map[string]any{}
	}
	return fixInt64(v)
}

// orgDo 调用 org-svc 并按 okStatus 输出（okStatus=204 时无响应体）。
func (s *Server) orgDo(w http.ResponseWriter, r *http.Request, okStatus int, call func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error)) {
	if s.up.Org == nil {
		writeError(w, r, http.StatusServiceUnavailable, "UNAVAILABLE", "班级服务未启用")
		return
	}
	resp, err := call(upstream.Context(r), s.up.Org)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	if okStatus == http.StatusNoContent {
		w.WriteHeader(okStatus)
		return
	}
	writeJSON(w, okStatus, orgBody(resp))
}

func (s *Server) handleCreateOrg(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Name    string `json:"name"`
		OrgType string `json:"org_type"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusCreated, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.CreateOrg(ctx, &orgv1.CreateOrgRequest{Name: b.Name, OrgType: b.OrgType})
	})
}

func (s *Server) handleListMyOrgs(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListMyOrgs(ctx, &orgv1.ListMyOrgsRequest{})
	})
}

func (s *Server) handleGetOrg(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.GetOrg(ctx, &orgv1.GetOrgRequest{OrgId: r.PathValue("id")})
	})
}

func (s *Server) handleUpdateOrg(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Name string `json:"name"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.UpdateOrg(ctx, &orgv1.UpdateOrgRequest{OrgId: r.PathValue("id"), Name: b.Name})
	})
}

func (s *Server) handleListOrgMembers(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListOrgMembers(ctx, &orgv1.ListOrgMembersRequest{OrgId: r.PathValue("id")})
	})
}

func (s *Server) handleUpdateOrgMemberRole(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Role string `json:"role"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.UpdateOrgMemberRole(ctx, &orgv1.UpdateOrgMemberRoleRequest{OrgId: r.PathValue("id"), UserId: r.PathValue("user_id"), Role: b.Role})
	})
}

func (s *Server) handleRemoveOrgMember(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusNoContent, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.RemoveOrgMember(ctx, &orgv1.RemoveOrgMemberRequest{OrgId: r.PathValue("id"), UserId: r.PathValue("user_id")})
	})
}

// ----- 班级 -----

func (s *Server) handleCreateClass(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Name      string `json:"name"`
		Grade     int32  `json:"grade"`
		SubjectID int32  `json:"subject_id"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusCreated, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.CreateClass(ctx, &orgv1.CreateClassRequest{OrgId: r.PathValue("org_id"), Name: b.Name, Grade: b.Grade, SubjectId: b.SubjectID})
	})
}

func (s *Server) handleListOrgClasses(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListOrgClasses(ctx, &orgv1.ListOrgClassesRequest{OrgId: r.PathValue("org_id"), IncludeArchived: r.URL.Query().Get("include_archived") == "true"})
	})
}

func (s *Server) handleListMyClasses(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListMyClasses(ctx, &orgv1.ListMyClassesRequest{})
	})
}

func (s *Server) handleGetClass(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.GetClass(ctx, &orgv1.GetClassRequest{ClassId: r.PathValue("id")})
	})
}

func (s *Server) handleUpdateClass(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Name               *string `json:"name"`
		Grade              *int32  `json:"grade"`
		AllowMistakeDetail *bool   `json:"allow_mistake_detail"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.UpdateClass(ctx, &orgv1.UpdateClassRequest{ClassId: r.PathValue("id"), Name: b.Name, Grade: b.Grade, AllowMistakeDetail: b.AllowMistakeDetail})
	})
}

func (s *Server) handleArchiveClass(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ArchiveClass(ctx, &orgv1.ArchiveClassRequest{ClassId: r.PathValue("id")})
	})
}

func (s *Server) handleListClassMembers(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListClassMembers(ctx, &orgv1.ListClassMembersRequest{ClassId: r.PathValue("id"), Role: r.URL.Query().Get("role")})
	})
}

func (s *Server) handleRemoveClassMember(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusNoContent, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.RemoveClassMember(ctx, &orgv1.RemoveClassMemberRequest{ClassId: r.PathValue("id"), UserId: r.PathValue("user_id")})
	})
}

func (s *Server) handleLeaveClass(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusNoContent, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.LeaveClass(ctx, &orgv1.LeaveClassRequest{ClassId: r.PathValue("id")})
	})
}

func (s *Server) handleSetMyDetailConsent(w http.ResponseWriter, r *http.Request) {
	var b struct {
		ShareMistakeDetail bool `json:"share_mistake_detail"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.SetMyDetailConsent(ctx, &orgv1.SetMyDetailConsentRequest{ClassId: r.PathValue("id"), ShareMistakeDetail: b.ShareMistakeDetail})
	})
}

// ----- 邀请码 -----

type createInviteBody struct {
	Role           string `json:"role"`
	MaxUses        int32  `json:"max_uses"`
	ExpiresInHours int32  `json:"expires_in_hours"`
}

func (s *Server) handleCreateClassInvite(w http.ResponseWriter, r *http.Request) {
	var b createInviteBody
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusCreated, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.CreateInvite(ctx, &orgv1.CreateInviteRequest{ClassId: r.PathValue("id"), Role: b.Role, MaxUses: b.MaxUses, ExpiresInHours: b.ExpiresInHours})
	})
}

func (s *Server) handleCreateOrgInvite(w http.ResponseWriter, r *http.Request) {
	var b createInviteBody
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusCreated, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.CreateInvite(ctx, &orgv1.CreateInviteRequest{OrgId: r.PathValue("id"), Role: b.Role, MaxUses: b.MaxUses, ExpiresInHours: b.ExpiresInHours})
	})
}

func (s *Server) handleListClassInvites(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListInvites(ctx, &orgv1.ListInvitesRequest{ClassId: r.PathValue("id")})
	})
}

func (s *Server) handleListOrgInvites(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListInvites(ctx, &orgv1.ListInvitesRequest{OrgId: r.PathValue("id")})
	})
}

func (s *Server) handleRevokeInvite(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.RevokeInvite(ctx, &orgv1.RevokeInviteRequest{InviteId: r.PathValue("id")})
	})
}

func (s *Server) handlePreviewInvite(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.PreviewInvite(ctx, &orgv1.PreviewInviteRequest{Code: r.PathValue("code")})
	})
}

func (s *Server) handleJoinByInvite(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Code    string `json:"code"`
		Consent bool   `json:"consent"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.JoinByInvite(ctx, &orgv1.JoinByInviteRequest{Code: b.Code, Consent: b.Consent})
	})
}

// ----- 统计 -----

func (s *Server) handleClassStats(w http.ResponseWriter, r *http.Request) {
	days, ok := queryInt32(w, r, "days", 0)
	if !ok {
		return
	}
	subject, ok := queryInt32(w, r, "subject_id", 0)
	if !ok {
		return
	}
	top, ok := queryInt32(w, r, "top", 0)
	if !ok {
		return
	}
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.GetClassStats(ctx, &orgv1.GetClassStatsRequest{ClassId: r.PathValue("id"), Days: days, SubjectId: subject, Top: top})
	})
}

func (s *Server) handleListMemberMistakes(w http.ResponseWriter, r *http.Request) {
	limit, ok := queryInt32(w, r, "limit", 0)
	if !ok {
		return
	}
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListMemberMistakes(ctx, &orgv1.ListMemberMistakesRequest{
			ClassId: r.PathValue("id"), UserId: r.PathValue("user_id"), Cursor: r.URL.Query().Get("cursor"), Limit: limit})
	})
}

// ----- 作业 -----

func (s *Server) handleCreateAssignment(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Title                string   `json:"title"`
		KpID                 int64    `json:"kp_id"`
		PerMistake           int32    `json:"per_mistake"`
		TimeLimitS           int32    `json:"time_limit_s"`
		DueAt                string   `json:"due_at"`
		StudentIDs           []string `json:"student_ids"`
		ReminderOffsetsHours *[]int32 `json:"reminder_offsets_hours"`
		Kind                 string   `json:"kind"`
		BankPaperID          string   `json:"bank_paper_id"`
		BankPaperRevision    int32    `json:"bank_paper_revision"`
		AnswerReviewEnabled  bool     `json:"answer_review_enabled"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	req := &orgv1.CreateAssignmentRequest{
		ClassId: r.PathValue("id"), Title: b.Title, KpId: b.KpID, PerMistake: b.PerMistake,
		TimeLimitS: b.TimeLimitS, StudentIds: b.StudentIDs,
		Kind: b.Kind, BankPaperId: b.BankPaperID, BankPaperRevision: b.BankPaperRevision,
		AnswerReviewEnabled: b.AnswerReviewEnabled,
	}
	if b.ReminderOffsetsHours != nil {
		req.SetReminderOffsets, req.ReminderOffsetsHours = true, *b.ReminderOffsetsHours
	}
	if b.DueAt != "" {
		t, err := time.Parse(time.RFC3339, b.DueAt)
		if err != nil {
			writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "due_at 必须是 RFC3339 时间")
			return
		}
		req.DueAt = timestamppb.New(t)
	}
	s.orgDo(w, r, http.StatusCreated, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.CreateAssignment(ctx, req)
	})
}

// handleUpdateAssignment PATCH /assignments/{id}：due_at（RFC3339，null = 清除）与 reminder_offsets_hours
// 只改请求体里出现的键；用 RawMessage 区分「缺省」与「null / 空数组」。
func (s *Server) handleUpdateAssignment(w http.ResponseWriter, r *http.Request) {
	var b struct {
		DueAt                json.RawMessage `json:"due_at"`
		ReminderOffsetsHours *[]int32        `json:"reminder_offsets_hours"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	req := &orgv1.UpdateAssignmentRequest{AssignmentId: r.PathValue("id")}
	if len(b.DueAt) > 0 {
		req.SetDueAt = true
		if string(bytes.TrimSpace(b.DueAt)) != "null" {
			var raw string
			t, err := time.Time{}, json.Unmarshal(b.DueAt, &raw)
			if err == nil {
				t, err = time.Parse(time.RFC3339, raw)
			}
			if err != nil {
				writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "due_at 必须是 RFC3339 时间或 null")
				return
			}
			req.DueAt = timestamppb.New(t)
		}
	}
	if b.ReminderOffsetsHours != nil {
		req.SetReminderOffsets, req.ReminderOffsetsHours = true, *b.ReminderOffsetsHours
	}
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.UpdateAssignment(ctx, req)
	})
}

func (s *Server) handleNudgeAssignment(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.NudgeAssignment(ctx, &orgv1.NudgeAssignmentRequest{AssignmentId: r.PathValue("id")})
	})
}

func (s *Server) handleListAssignments(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListAssignments(ctx, &orgv1.ListAssignmentsRequest{ClassId: r.PathValue("id")})
	})
}

func (s *Server) handleGetAssignment(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.GetAssignment(ctx, &orgv1.GetAssignmentRequest{AssignmentId: r.PathValue("id")})
	})
}

func (s *Server) handleRedispatchAssignment(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.RedispatchAssignment(ctx, &orgv1.RedispatchAssignmentRequest{AssignmentId: r.PathValue("id")})
	})
}

func (s *Server) handleWithdrawAssignment(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.WithdrawAssignment(ctx, &orgv1.WithdrawAssignmentRequest{AssignmentId: r.PathValue("id")})
	})
}

func (s *Server) handleListMyAssignments(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListMyAssignments(ctx, &orgv1.ListMyAssignmentsRequest{})
	})
}

func (s *Server) handleSetAnswerShare(w http.ResponseWriter, r *http.Request) {
	var b struct {
		Shared bool `json:"shared"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.SetAssignmentAnswerShare(ctx, &orgv1.SetAssignmentAnswerShareRequest{AssignmentId: r.PathValue("id"), Shared: b.Shared})
	})
}

func (s *Server) handleListAssignmentAnswers(w http.ResponseWriter, r *http.Request) {
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ListAssignmentAnswers(ctx, &orgv1.ListAssignmentAnswersRequest{
			AssignmentId: r.PathValue("id"), StudentId: r.PathValue("student_id"),
		})
	})
}

func (s *Server) handleReviewAssignmentAnswer(w http.ResponseWriter, r *http.Request) {
	var b struct {
		ScoreRatio      float64 `json:"score_ratio"`
		Comment         string  `json:"comment"`
		ExpectedVersion int32   `json:"expected_version"`
	}
	if !decodeJSON(w, r, &b) {
		return
	}
	s.orgDo(w, r, http.StatusOK, func(ctx context.Context, c orgv1.OrgServiceClient) (proto.Message, error) {
		return c.ReviewAssignmentAnswer(ctx, &orgv1.ReviewAssignmentAnswerRequest{
			AssignmentId: r.PathValue("id"), StudentId: r.PathValue("student_id"), AttemptId: r.PathValue("attempt_id"),
			ScoreRatio: b.ScoreRatio, Comment: b.Comment, ExpectedVersion: b.ExpectedVersion,
		})
	})
}
