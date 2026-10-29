// Package events export-svc 内部事件定义（topic 常量按约束定义在服务内，不动 pkg/eventbus）。
package events

// TopicExportRequested 导出任务创建事件：export-svc 自产自消（server 发，worker 收）。
const TopicExportRequested = "export.requested"

// ConsumerGroup worker 消费组名（按服务名约定）。
const ConsumerGroup = "export-svc"

// RequestedPayload export.requested 事件载荷。worker 收到后仅作触发信号
// （立即认领一轮队列），不依赖载荷内容，故重复投递天然幂等。
type RequestedPayload struct {
	ExportID string `json:"export_id"`
	UserID   string `json:"user_id"`
	Type     string `json:"type"`
}
