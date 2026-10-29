package eventbus

import (
	"strconv"
	"time"

	"github.com/google/uuid"
)

// AssignmentNotice 作业提醒事件载荷（assignment.assigned / due_soon / due_summary / nudge）。
// 一条事件只服务一个收件人（UserID）；学生类事件只含该学生自己的作业/练习集信息，
// 教师汇总事件只含聚合计数（Finished/Total），不含任何其他学生的标识或成绩。
type AssignmentNotice struct {
	AssignmentID  string `json:"assignment_id"`
	ClassID       string `json:"class_id"`
	ClassName     string `json:"class_name,omitempty"`
	Title         string `json:"title"`
	UserID        string `json:"user_id"` // 推送目标
	PracticeSetID string `json:"practice_set_id,omitempty"`
	// DueAt 截止时间；ExpiresAt 之后消费方应丢弃该事件（防事件积压/重投后给已不适用的对象推送）。
	DueAt     *time.Time `json:"due_at,omitempty"`
	ExpiresAt time.Time  `json:"expires_at"`
	// 仅 assignment.due_summary：已完成 / 总人数（总人数 = 在册且未被匿名化/挂起的被布置学生）。
	Finished int `json:"finished,omitempty"`
	Total    int `json:"total,omitempty"`
	// 仅 assignment.due_soon：本次提醒对应「截止前 N 小时」偏移（用于文案与事件去重，每个偏移一条事件）。
	OffsetHours int `json:"offset_hours,omitempty"`
	// 仅 assignment.nudge：该作业第几次催交（用于事件去重，不同次催交各自一条事件）。
	NudgeSeq int `json:"nudge_seq,omitempty"`
}

// assignmentEventNS 作业提醒事件 ID 命名空间（UUIDv5）。
var assignmentEventNS = uuid.MustParse("6f1d8c52-3b0e-4f0a-9a57-0a5d7c1b2e90")

// AssignmentEventID 由 (topic, assignment, recipient) 派生的确定性 event_id：
// 同一提醒重复产生（worker 重投 / 扫描补偿 / 并发）只会写出同一 event_id，
// outbox 以 event_id 去重、notification-svc 以 processed_events 去重，端到端恰好一次。
func AssignmentEventID(topic, assignmentID, userID string) string {
	return uuid.NewSHA1(assignmentEventNS, []byte(topic+"|"+assignmentID+"|"+userID)).String()
}

// NewAssignmentEvent 构造作业提醒事件（event_id 确定性，见 AssignmentEventID）。
func NewAssignmentEvent(topic string, n AssignmentNotice) (Event, error) {
	e, err := NewEvent(topic, n)
	if err != nil {
		return Event{}, err
	}
	e.ID = AssignmentEventID(topic, n.AssignmentID, n.UserID+assignmentEventSuffix(n))
	return e, nil
}

// assignmentEventSuffix 同一 (作业, 收件人) 允许多条事件时的区分后缀：due_soon 按偏移、nudge 按催交序号。
// 无偏移 / 序号（assigned、due_summary，以及旧版 due_soon）后缀为空，event_id 与历史一致。
func assignmentEventSuffix(n AssignmentNotice) string {
	switch {
	case n.OffsetHours > 0:
		return "|o" + strconv.Itoa(n.OffsetHours)
	case n.NudgeSeq > 0:
		return "|n" + strconv.Itoa(n.NudgeSeq)
	}
	return ""
}
