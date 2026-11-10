package rbac

import "testing"

func TestAllowedMatrix(t *testing.T) {
	admin := Actor{OrgRole: OrgAdmin}
	orgTeacher := Actor{OrgRole: Teacher}                       // 组织教师，不在该班
	classTeacher := Actor{OrgRole: Teacher, ClassRole: Teacher} // 本班教师
	student := Actor{OrgRole: Student, ClassRole: Student}
	outsider := Actor{}
	adminTeacher := Actor{OrgRole: OrgAdmin, ClassRole: Teacher}

	cases := []struct {
		name string
		a    Actor
		want map[Action]bool
	}{
		{"org admin", admin, map[Action]bool{
			OrgView: true, OrgManage: true, ClassCreate: true, ClassView: true, ClassManage: true,
			ClassMembers: true, ClassStats: true, AssignManage: true, AnswerReview: true, AssignViewOwn: false, MistakeDetail: true, ClassLeave: false}},
		{"org teacher not in class", orgTeacher, map[Action]bool{
			OrgView: true, OrgManage: false, ClassCreate: true, ClassView: false, ClassManage: false,
			ClassMembers: false, ClassStats: false, AssignManage: false, AnswerReview: false, AssignViewOwn: false, MistakeDetail: false, ClassLeave: false}},
		{"class teacher", classTeacher, map[Action]bool{
			OrgView: true, OrgManage: false, ClassCreate: true, ClassView: true, ClassManage: true,
			ClassMembers: true, ClassStats: true, AssignManage: true, AnswerReview: true, AssignViewOwn: true, MistakeDetail: true, ClassLeave: true}},
		{"student", student, map[Action]bool{
			OrgView: true, OrgManage: false, ClassCreate: false, ClassView: true, ClassManage: false,
			ClassMembers: false, ClassStats: false, AssignManage: false, AnswerReview: false, AssignViewOwn: true, MistakeDetail: false, ClassLeave: true}},
		{"outsider", outsider, map[Action]bool{}},
		{"admin and class teacher", adminTeacher, map[Action]bool{
			OrgView: true, OrgManage: true, ClassCreate: true, ClassView: true, ClassManage: true,
			ClassMembers: true, ClassStats: true, AssignManage: true, AnswerReview: true, AssignViewOwn: true, MistakeDetail: true, ClassLeave: true}},
	}
	all := []Action{OrgView, OrgManage, ClassCreate, ClassView, ClassManage, ClassMembers, ClassStats,
		AssignManage, AnswerReview, AssignViewOwn, MistakeDetail, ClassLeave}
	for _, c := range cases {
		for _, act := range all {
			if got := Allowed(c.a, act); got != c.want[act] {
				t.Errorf("%s: Allowed(%d) = %v, want %v", c.name, act, got, c.want[act])
			}
		}
	}
}

func TestStudentNeverGetsTeacherActions(t *testing.T) {
	s := Actor{OrgRole: Student, ClassRole: Student}
	for _, act := range []Action{OrgManage, ClassManage, ClassMembers, ClassStats, AssignManage, AnswerReview, MistakeDetail} {
		if Allowed(s, act) {
			t.Errorf("student must not be allowed action %d", act)
		}
	}
}

func TestCanIssueInvite(t *testing.T) {
	admin := Actor{OrgRole: OrgAdmin}
	classTeacher := Actor{OrgRole: Teacher, ClassRole: Teacher}
	student := Actor{OrgRole: Student, ClassRole: Student}
	cases := []struct {
		name        string
		a           Actor
		classScoped bool
		role        string
		want        bool
	}{
		{"admin org-level teacher", admin, false, Teacher, true},
		{"admin org-level student invalid", admin, false, Student, false},
		{"teacher org-level", classTeacher, false, Teacher, false},
		{"admin class student", admin, true, Student, true},
		{"admin class teacher", admin, true, Teacher, true},
		{"class teacher student invite", classTeacher, true, Student, true},
		{"class teacher cannot add teachers", classTeacher, true, Teacher, false},
		{"student cannot invite", student, true, Student, false},
		{"unknown role", admin, true, "X", false},
	}
	for _, c := range cases {
		if got := CanIssueInvite(c.a, c.classScoped, c.role); got != c.want {
			t.Errorf("%s: got %v want %v", c.name, got, c.want)
		}
	}
}

func TestCanRemoveClassMember(t *testing.T) {
	admin := Actor{OrgRole: OrgAdmin}
	teacher := Actor{OrgRole: Teacher, ClassRole: Teacher}
	student := Actor{OrgRole: Student, ClassRole: Student}
	if !CanRemoveClassMember(student, true, Student) {
		t.Error("student can leave")
	}
	if CanRemoveClassMember(student, false, Student) {
		t.Error("student cannot remove others")
	}
	if !CanRemoveClassMember(teacher, false, Student) {
		t.Error("teacher can remove student")
	}
	if CanRemoveClassMember(teacher, false, Teacher) {
		t.Error("teacher cannot remove teacher")
	}
	if !CanRemoveClassMember(admin, false, Teacher) {
		t.Error("admin can remove teacher")
	}
	if CanRemoveClassMember(Actor{}, true, Student) {
		t.Error("non-member cannot leave")
	}
}

func TestValidOrgManagedRole(t *testing.T) {
	if !ValidOrgManagedRole(OrgAdmin) || !ValidOrgManagedRole(Teacher) || ValidOrgManagedRole(Student) || ValidOrgManagedRole("") {
		t.Error("only ORG_ADMIN/TEACHER are assignable")
	}
}
