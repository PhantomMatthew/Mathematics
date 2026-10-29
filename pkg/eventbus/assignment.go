package eventbus

import (
	"time"

	"github.com/google/uuid"
)

// AssignmentNotice 作业提醒事件载荷（assignment.assigned / assignment.due_soon / assignment.due_summary）。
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
	e.ID = AssignmentEventID(topic, n.AssignmentID, n.UserID)
	return e, nil
}
