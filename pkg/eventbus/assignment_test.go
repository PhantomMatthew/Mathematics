package eventbus

import "testing"

func TestAssignmentEventIDDeterministic(t *testing.T) {
	a := AssignmentEventID(TopicAssignmentDueSoon, "a1", "u1")
	if a != AssignmentEventID(TopicAssignmentDueSoon, "a1", "u1") {
		t.Fatal("same inputs must give same id")
	}
	if a == AssignmentEventID(TopicAssignmentDueSoon, "a1", "u2") || a == AssignmentEventID(TopicAssignmentAssigned, "a1", "u1") {
		t.Fatal("different recipient/topic must differ")
	}
	e, err := NewAssignmentEvent(TopicAssignmentAssigned, AssignmentNotice{AssignmentID: "a1", UserID: "u1"})
	if err != nil || e.ID != AssignmentEventID(TopicAssignmentAssigned, "a1", "u1") || e.Type != TopicAssignmentAssigned {
		t.Fatalf("event: %+v %v", e, err)
	}
}

func TestAssignmentEventIDDistinguishesOffsetAndNudge(t *testing.T) {
	id := func(topic string, n AssignmentNotice) string {
		e, err := NewAssignmentEvent(topic, n)
		if err != nil {
			t.Fatal(err)
		}
		return e.ID
	}
	base := AssignmentNotice{AssignmentID: "a1", UserID: "u1"}
	o24, o72, n1, n2 := base, base, base, base
	o24.OffsetHours, o72.OffsetHours, n1.NudgeSeq, n2.NudgeSeq = 24, 72, 1, 2
	if id(TopicAssignmentDueSoon, o24) == id(TopicAssignmentDueSoon, o72) || id(TopicAssignmentNudge, n1) == id(TopicAssignmentNudge, n2) {
		t.Fatal("不同偏移 / 不同次催交的事件 ID 必须不同")
	}
	if id(TopicAssignmentDueSoon, o24) != id(TopicAssignmentDueSoon, o24) {
		t.Fatal("同一偏移的事件 ID 必须确定")
	}
}
