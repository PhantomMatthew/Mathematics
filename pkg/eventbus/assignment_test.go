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
