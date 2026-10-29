package consumer

import (
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
)

func TestAssignmentPushContract(t *testing.T) {
	aid, cid, set := uuid.NewString(), uuid.NewString(), uuid.NewString()
	due := time.Date(2025, 3, 1, 10, 0, 0, 0, time.UTC)
	n := eventbus.AssignmentNotice{AssignmentID: aid, ClassID: cid, ClassName: "初三(1)班", Title: "二次方程", PracticeSetID: set, DueAt: &due}

	title, body, data, ok := assignmentPush(eventbus.TopicAssignmentAssigned, n)
	if !ok || title != "新作业：二次方程" || !strings.Contains(body, "初三(1)班") {
		t.Fatalf("assigned: %v %q %q", ok, title, body)
	}
	for k, want := range map[string]string{
		"type": "assignment.assigned", "assignment_id": aid, "class_id": cid, "practice_set_id": set,
		"route": "/practice/sets/" + set, "due_at": "2025-03-01T10:00:00Z",
	} {
		if data[k] != want {
			t.Errorf("data[%s]=%q want %q", k, data[k], want)
		}
	}
	if _, _, d, ok := assignmentPush(eventbus.TopicAssignmentDueSoon, n); !ok || d["type"] != "assignment.due_soon" {
		t.Fatalf("due_soon: %v %v", ok, d)
	}
	n.OffsetHours = 72
	if _, body, _, _ := assignmentPush(eventbus.TopicAssignmentDueSoon, n); !strings.Contains(body, "72 小时") {
		t.Fatalf("due_soon offset body: %q", body)
	}
	_, _, d, ok := assignmentPush(eventbus.TopicAssignmentNudge, n)
	if !ok || d["type"] != "assignment.nudge" || d["route"] != "/practice/sets/"+set || d["assignment_id"] != aid || d["class_id"] != cid {
		t.Fatalf("nudge: %v %v", ok, d)
	}

	n.Finished, n.Total = 3, 10
	title, body, data, ok = assignmentPush(eventbus.TopicAssignmentDueSummary, n)
	if !ok || body != "3/10 人已完成" || data["finished"] != "3" || data["total"] != "10" ||
		data["route"] != "/classes/"+cid+"/assignments/"+aid {
		t.Fatalf("summary: %v %q %q %v", ok, title, body, data)
	}
	if _, has := data["practice_set_id"]; has {
		t.Fatal("teacher summary must not carry practice_set_id")
	}
}

func TestAssignmentPushRejectsBadPayload(t *testing.T) {
	good := uuid.NewString()
	for _, c := range []struct {
		topic string
		n     eventbus.AssignmentNotice
	}{
		{eventbus.TopicAssignmentAssigned, eventbus.AssignmentNotice{AssignmentID: "x", ClassID: good, PracticeSetID: good}},
		{eventbus.TopicAssignmentAssigned, eventbus.AssignmentNotice{AssignmentID: good, ClassID: good}},
		{eventbus.TopicAssignmentDueSummary, eventbus.AssignmentNotice{AssignmentID: good, ClassID: good, Finished: 5, Total: 3}},
		{"other.topic", eventbus.AssignmentNotice{AssignmentID: good, ClassID: good}},
	} {
		if _, _, _, ok := assignmentPush(c.topic, c.n); ok {
			t.Errorf("%s %+v should be rejected", c.topic, c.n)
		}
	}
}
