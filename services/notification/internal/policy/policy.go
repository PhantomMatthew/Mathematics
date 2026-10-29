// Package policy 通知偏好与免打扰策略（ARCHITECTURE.md §5.2.1）：
// 推送发送前按用户偏好决定「发送 / 延后 / 丢弃」。纯决策逻辑（Decide）与 DB 读写（Load/Save）分离，
// 决策函数只依赖入参 now，便于单测覆盖跨午夜、时区与过期。
package policy

import (
	"fmt"
	"regexp"
	"strings"
	"time"
	_ "time/tzdata" // 容器内可能无系统 tzdata，内嵌保证 IANA 时区可解析

	"github.com/phantommatthew/mathematics/pkg/eventbus"
)

// Category 推送类别。
type Category string

const (
	CategoryReview     Category = "review"     // 复习提醒
	CategoryAssignment Category = "assignment" // 作业（新作业 / 即将截止 / 截止汇总）
	CategorySystem     Category = "system"     // 系统（识别完成、练习卷就绪及未知类型）
)

// AllCategories 类别白名单（顺序即对外展示顺序）。
var AllCategories = []Category{CategoryReview, CategoryAssignment, CategorySystem}

// 校验错误码（经 gRPC InvalidArgument "CODE: 描述" 透传到 gateway 的 400 响应）。
const (
	ErrInvalidCategory      = "INVALID_NOTIFICATION_CATEGORY" // 类别不在白名单
	ErrInvalidQuietHours    = "INVALID_QUIET_HOURS"           // 结构不完整或起止相同
	ErrInvalidQuietTime     = "INVALID_QUIET_TIME"            // 非 HH:MM
	ErrInvalidQuietTimezone = "INVALID_TIMEZONE"              // 非 IANA 时区
)

// ValidationError 偏好校验失败。
type ValidationError struct {
	Code string
	Msg  string
}

func (e *ValidationError) Error() string { return e.Code + ": " + e.Msg }

// TypeReviewReminder 复习提醒（延迟队列 worker 产生，非 Kafka 事件）的推送类型。
const TypeReviewReminder = "review.reminder"

// CategoryOf 事件 / 推送类型 → 类别；未知类型归 system。
func CategoryOf(eventType string) Category {
	switch eventType {
	case TypeReviewReminder:
		return CategoryReview
	case eventbus.TopicAssignmentAssigned, eventbus.TopicAssignmentDueSoon, eventbus.TopicAssignmentDueSummary, eventbus.TopicAssignmentNudge:
		return CategoryAssignment
	default:
		return CategorySystem
	}
}

// QuietHours 免打扰时段（用户本地时间）。start > end 表示跨午夜；起止相同不允许。
type QuietHours struct {
	Start    string // HH:MM
	End      string // HH:MM
	Timezone string // IANA
	loc      *time.Location
	startMin int
	endMin   int
}

// Prefs 用户通知偏好；零值不可用，用 Default。
type Prefs struct {
	Enabled map[Category]bool
	Quiet   *QuietHours
}

// Default 默认全开、无免打扰。
func Default() Prefs {
	en := make(map[Category]bool, len(AllCategories))
	for _, c := range AllCategories {
		en[c] = true
	}
	return Prefs{Enabled: en}
}

var hhmmRe = regexp.MustCompile(`^([01][0-9]|2[0-3]):([0-5][0-9])$`)

func parseHHMM(s string) (int, bool) {
	m := hhmmRe.FindStringSubmatch(s)
	if m == nil {
		return 0, false
	}
	var h, mi int
	fmt.Sscanf(m[1]+" "+m[2], "%d %d", &h, &mi)
	return h*60 + mi, true
}

// NewQuietHours 严格校验并构造免打扰时段。
func NewQuietHours(start, end, tz string) (*QuietHours, error) {
	if start == "" || end == "" || tz == "" {
		return nil, &ValidationError{ErrInvalidQuietHours, "quiet_hours 需同时提供 start、end、timezone（取消免打扰请传 null）"}
	}
	s, ok := parseHHMM(start)
	if !ok {
		return nil, &ValidationError{ErrInvalidQuietTime, fmt.Sprintf("start %q 不是 HH:MM（00:00-23:59）", start)}
	}
	e, ok := parseHHMM(end)
	if !ok {
		return nil, &ValidationError{ErrInvalidQuietTime, fmt.Sprintf("end %q 不是 HH:MM（00:00-23:59）", end)}
	}
	if tz == "Local" || strings.TrimSpace(tz) != tz {
		return nil, &ValidationError{ErrInvalidQuietTimezone, fmt.Sprintf("timezone %q 不是合法 IANA 时区", tz)}
	}
	loc, err := time.LoadLocation(tz)
	if err != nil {
		return nil, &ValidationError{ErrInvalidQuietTimezone, fmt.Sprintf("timezone %q 不是合法 IANA 时区", tz)}
	}
	if s == e {
		return nil, &ValidationError{ErrInvalidQuietHours, "start 与 end 不能相同"}
	}
	return &QuietHours{Start: start, End: end, Timezone: tz, loc: loc, startMin: s, endMin: e}, nil
}

// NewPrefs 校验并构造整体替换的偏好。categories 缺失的类别按默认（开）处理；
// 出现白名单外的 key 报 INVALID_NOTIFICATION_CATEGORY。
func NewPrefs(categories map[string]bool, quiet *QuietHours) (Prefs, error) {
	p := Default()
	for k, v := range categories {
		c := Category(k)
		if _, ok := p.Enabled[c]; !ok {
			return Prefs{}, &ValidationError{ErrInvalidCategory,
				fmt.Sprintf("未知通知类别 %q，可选：review、assignment、system", k)}
		}
		p.Enabled[c] = v
	}
	p.Quiet = quiet
	return p, nil
}

// InQuiet 判断 now 是否处于免打扰；若是，返回该时段结束的绝对时刻（now 之后最近一次本地 End）。
func (q *QuietHours) InQuiet(now time.Time) (bool, time.Time) {
	if q == nil {
		return false, time.Time{}
	}
	local := now.In(q.loc)
	cur := local.Hour()*60 + local.Minute()
	var in bool
	if q.startMin < q.endMin {
		in = cur >= q.startMin && cur < q.endMin
	} else {
		in = cur >= q.startMin || cur < q.endMin
	}
	if !in {
		return false, time.Time{}
	}
	end := time.Date(local.Year(), local.Month(), local.Day(), q.endMin/60, q.endMin%60, 0, 0, q.loc)
	if !end.After(now) {
		end = time.Date(local.Year(), local.Month(), local.Day()+1, q.endMin/60, q.endMin%60, 0, 0, q.loc)
	}
	return true, end
}

// Action 决策动作。
type Action int

const (
	Send  Action = iota // 立即发送
	Defer               // 延后到 DeliverAt
	Drop                // 丢弃（不重试）
)

// 丢弃 / 延后原因（写日志，便于排查「为什么没收到推送」）。
const (
	ReasonCategoryDisabled = "category_disabled"
	ReasonAccountDeleted   = "account_deleted"     // 账号注销（冷静期内 / 已清除）：不向该用户推送任何内容
	ReasonQuietHours       = "quiet_hours"         // system 类免打扰期间丢弃
	ReasonQuietExpired     = "quiet_hours_expired" // 延后到免打扰结束时已过 expires_at
	ReasonQuietDeferred    = "quiet_hours_deferred"
)

// Decision 决策结果。
type Decision struct {
	Action    Action
	Reason    string
	DeliverAt time.Time // 仅 Defer
}

// Decide 推送前检查：
//  1. 类别关闭 → Drop；
//  2. 处于免打扰：system 类 Drop；review/assignment 类 Defer 到免打扰结束，
//     若结束时刻已不早于 expiresAt（非零时）则 Drop；
//  3. 否则 Send。
func (p Prefs) Decide(cat Category, now, expiresAt time.Time) Decision {
	if on, ok := p.Enabled[cat]; ok && !on {
		return Decision{Action: Drop, Reason: ReasonCategoryDisabled}
	}
	in, end := p.Quiet.InQuiet(now)
	if !in {
		return Decision{Action: Send}
	}
	if cat == CategorySystem {
		return Decision{Action: Drop, Reason: ReasonQuietHours}
	}
	if !expiresAt.IsZero() && !end.Before(expiresAt) {
		return Decision{Action: Drop, Reason: ReasonQuietExpired}
	}
	return Decision{Action: Defer, Reason: ReasonQuietDeferred, DeliverAt: end}
}
