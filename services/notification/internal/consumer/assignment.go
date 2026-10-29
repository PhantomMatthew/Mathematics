package consumer

import (
	"context"
	"fmt"
	"strconv"
	"time"

	"github.com/google/uuid"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/notification/internal/policy"
)

// 作业提醒事件（org-svc 产生）→ 推送。org-svc 已完成资格判断（成员状态/归档/撤回/完成与否），
// 这里只负责过期丢弃、幂等（processed_events）与按设备投递（含无设备时的既有语义）。
// 推送数据契约见 ARCHITECTURE.md §5.2「作业提醒推送载荷」。

var nowFn = time.Now

// assignmentPush 把作业事件转换成推送文案与深链数据；ok=false 表示载荷不合法。
func assignmentPush(topic string, n eventbus.AssignmentNotice) (title, body string, data map[string]string, ok bool) {
	if _, err := uuid.Parse(n.AssignmentID); err != nil {
		return "", "", nil, false
	}
	if _, err := uuid.Parse(n.ClassID); err != nil {
		return "", "", nil, false
	}
	data = map[string]string{
		"type":          topic,
		"assignment_id": n.AssignmentID,
		"class_id":      n.ClassID,
	}
	if n.DueAt != nil {
		data["due_at"] = n.DueAt.UTC().Format(time.RFC3339)
	}
	switch topic {
	case eventbus.TopicAssignmentAssigned, eventbus.TopicAssignmentDueSoon, eventbus.TopicAssignmentNudge:
		if _, err := uuid.Parse(n.PracticeSetID); err != nil {
			return "", "", nil, false
		}
		data["practice_set_id"] = n.PracticeSetID
		data["route"] = "/practice/sets/" + n.PracticeSetID
		switch topic {
		case eventbus.TopicAssignmentAssigned:
			title = "新作业：" + n.Title
			body = "老师在「" + n.ClassName + "」布置了新作业，点击开始练习"
		case eventbus.TopicAssignmentNudge:
			title = "老师提醒你完成作业：" + n.Title
			body = "「" + n.ClassName + "」的作业还没有完成，点击继续练习"
		default:
			hours := n.OffsetHours
			if hours <= 0 {
				hours = 24 // 旧版事件无偏移字段
			}
			title = "作业即将截止：" + n.Title
			body = fmt.Sprintf("距截止不足 %d 小时，你还没有完成，点击继续练习", hours)
		}
	case eventbus.TopicAssignmentDueSummary:
		if n.Total <= 0 || n.Finished < 0 || n.Finished > n.Total {
			return "", "", nil, false
		}
		data["route"] = "/classes/" + n.ClassID + "/assignments/" + n.AssignmentID
		data["finished"] = strconv.Itoa(n.Finished)
		data["total"] = strconv.Itoa(n.Total)
		title = "作业已截止：" + n.Title
		body = fmt.Sprintf("%d/%d 人已完成", n.Finished, n.Total)
	default:
		return "", "", nil, false
	}
	return title, body, data, true
}

func (c *Consumer) handleAssignment(ctx context.Context, e eventbus.Event) error {
	var n eventbus.AssignmentNotice
	if err := e.DecodePayload(&n); err != nil {
		return fmt.Errorf("decode %s payload: %w", e.Type, err)
	}
	uid, err := payloadUserID(e, n.UserID)
	if err != nil {
		return err
	}
	title, body, data, ok := assignmentPush(e.Type, n)
	if !ok {
		return fmt.Errorf("%s id=%s: invalid payload", e.Type, e.ID)
	}
	if !n.ExpiresAt.IsZero() && !nowFn().Before(n.ExpiresAt) {
		return nil // 已不适用（积压 / 重投）：丢弃，不推送
	}
	return c.deliver(ctx, e, uid, policy.CategoryOf(e.Type), n.ExpiresAt, title, body, data)
}

// HandleAssignmentAssigned 新作业 → 被布置的学生。
func (c *Consumer) HandleAssignmentAssigned(ctx context.Context, e eventbus.Event) error {
	return c.handleAssignment(ctx, e)
}

// HandleAssignmentDueSoon 截止前 24h 仍未完成 → 学生。
func (c *Consumer) HandleAssignmentDueSoon(ctx context.Context, e eventbus.Event) error {
	return c.handleAssignment(ctx, e)
}

// HandleAssignmentDueSummary 截止后完成情况汇总（仅聚合计数）→ 布置教师。
func (c *Consumer) HandleAssignmentDueSummary(ctx context.Context, e eventbus.Event) error {
	return c.handleAssignment(ctx, e)
}

// HandleAssignmentNudge 教师一键催交 → 未完成的学生（assignment 类别，受用户偏好 / 免打扰约束）。
func (c *Consumer) HandleAssignmentNudge(ctx context.Context, e eventbus.Event) error {
	return c.handleAssignment(ctx, e)
}
