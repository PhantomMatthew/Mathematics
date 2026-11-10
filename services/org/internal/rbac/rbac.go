// Package rbac 班级/教师端的成员关系 RBAC 决策（纯函数，角色来自 DB 而非 JWT）。
//
// 两级角色：
//   - 组织级 org_members.role：ORG_ADMIN / TEACHER / STUDENT
//   - 班级级 class_members.role：TEACHER / STUDENT
//
// ORG_ADMIN 可管理本组织全部班级（无需是班级成员）；组织级 TEACHER 只能管理自己
// 所在班级；学生只能看自己的班与作业，永远看不到其他学生的任何数据。
package rbac

const (
	OrgAdmin = "ORG_ADMIN"
	Teacher  = "TEACHER"
	Student  = "STUDENT"
)

// Actor 调用者相对某资源的角色快照；空串 = 非成员。
// OrgRole 为资源所属组织内的角色，ClassRole 为目标班级内的角色（组织级资源忽略）。
type Actor struct {
	OrgRole   string
	ClassRole string
}

type Action int

const (
	OrgView       Action = iota // 查看组织
	OrgManage                   // 改名 / 成员列表 / 改角色 / 移除成员 / 组织级邀请
	ClassCreate                 // 在组织内建班
	ClassView                   // 查看班级基本信息
	ClassManage                 // 改班级设置 / 归档 / 邀请码 / 移除学生
	ClassMembers                // 班级成员列表
	ClassStats                  // 班级聚合统计
	AssignManage                // 布置作业 / 查看全班作业进度 / 重新派发
	AnswerReview                // 查看已分享的作答并评分
	AssignViewOwn               // 查看自己的作业
	MistakeDetail               // 查看某学生错题内容（还需班级开关 + 学生同意，由调用方另校验）
	ClassLeave                  // 自己退班
)

// Allowed 返回 actor 是否可执行 act。
func Allowed(a Actor, act Action) bool {
	admin := a.OrgRole == OrgAdmin
	classTeacher := a.ClassRole == Teacher
	classMember := a.ClassRole == Teacher || a.ClassRole == Student
	switch act {
	case OrgView:
		return a.OrgRole != ""
	case OrgManage:
		return admin
	case ClassCreate:
		return admin || a.OrgRole == Teacher
	case ClassView:
		return admin || classMember
	case ClassManage, ClassMembers, ClassStats, AssignManage, AnswerReview, MistakeDetail:
		return admin || classTeacher
	case AssignViewOwn, ClassLeave:
		return classMember
	}
	return false
}

// CanIssueInvite 邀请码发放：TEACHER 角色的邀请（含全部组织级邀请）只有 ORG_ADMIN 能发，
// 班级老师只能发 STUDENT 邀请，防止老师自行扩充教师团队。
// classScoped=false 表示组织级邀请。
func CanIssueInvite(a Actor, classScoped bool, role string) bool {
	switch {
	case !classScoped:
		return role == Teacher && a.OrgRole == OrgAdmin
	case role == Teacher:
		return a.OrgRole == OrgAdmin
	case role == Student:
		return Allowed(a, ClassManage)
	}
	return false
}

// CanRemoveClassMember 移除班级成员：自己退班任何成员可；移除他人需 ClassManage，
// 且移除班级教师只有 ORG_ADMIN 能做。
func CanRemoveClassMember(a Actor, self bool, targetRole string) bool {
	if self {
		return Allowed(a, ClassLeave)
	}
	if !Allowed(a, ClassManage) {
		return false
	}
	if targetRole == Teacher {
		return a.OrgRole == OrgAdmin
	}
	return true
}

// ValidOrgManagedRole 组织成员可被设置的角色（STUDENT 只能经入班获得）。
func ValidOrgManagedRole(role string) bool {
	return role == OrgAdmin || role == Teacher
}
