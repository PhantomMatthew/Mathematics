package server

import (
	"testing"
	"time"

	"github.com/google/uuid"
)

func sessionStateFixture() (learningSessionState, time.Time) {
	now := time.Date(2026, 10, 30, 12, 0, 0, 0, time.UTC)
	until := now.Add(learningSessionLease)
	s := learningSessionState{View: learningSessionView{ID: uuid.NewString(), DeviceID: uuid.NewString(), Goal: "自主复习",
		Status: "working", WorkMinutes: 25, BreakMinutes: 5, RemindersEnabled: true, TimeZone: "UTC", CreatedAt: now, LeaseUntil: &until},
		ConfirmedAt: now}
	s.resetCycle()
	s.touch(now)
	return s, now
}

func stateCommand(s *learningSessionState, action string) learningSessionCommand {
	return learningSessionCommand{Action: action, DeviceID: s.View.DeviceID}
}

func TestLearningSessionTaskSwitchKeepsConfirmedTimeAndRequiresResume(t *testing.T) {
	s, now := sessionStateFixture()
	s.confirm(now.Add(15 * time.Second))
	s.touch(now.Add(15 * time.Second))
	goal := "Next task"
	cmd := stateCommand(&s, "switch_task")
	cmd.Goal = &goal
	wrongDevice := cmd
	wrongDevice.DeviceID = uuid.NewString()
	if err := s.command(wrongDevice, now.Add(20*time.Second)); err == nil {
		t.Fatal("non-controlling device switched task")
	}
	if err := s.command(cmd, now.Add(20*time.Second)); err != nil {
		t.Fatal(err)
	}
	if s.View.Goal != goal || s.View.Status != "paused" || s.View.PauseReason != "task_switch" ||
		s.View.WorkElapsedSeconds != 15 || s.View.WorkRemainingSeconds != 1500 ||
		s.View.LeaseUntil != nil || s.View.BreakUntil != nil || s.DueKind != "" {
		t.Fatalf("switch invented work, lost time or auto-started: %+v", s)
	}
	s.confirm(now.Add(time.Hour))
	if s.View.Status != "paused" || s.WorkNanos != int64(15*time.Second) {
		t.Fatal("switched task resumed without user action")
	}
}

func TestLearningSessionConfirmed25Work5Break(t *testing.T) {
	s, now := sessionStateFixture()
	for i := 1; i <= 100; i++ {
		at := now.Add(time.Duration(i) * 15 * time.Second)
		if s.normalize(at) {
			t.Fatal("live heartbeats expired")
		}
		s.confirm(at)
		s.touch(at)
	}
	if s.View.WorkElapsedSeconds != 1500 || s.View.WorkRemainingSeconds != 0 || s.DueKind != "break_due" || s.View.Status != "working" {
		t.Fatalf("confirmed 25-minute work: %+v", s)
	}
	id := s.DueID
	s.confirm(now.Add(1500 * time.Second))
	if s.DueID != id || s.WorkNanos != int64(25*time.Minute) {
		t.Fatal("duplicate timestamp counted or changed due id")
	}
	at := now.Add(1500 * time.Second)
	if err := s.command(stateCommand(&s, "start_break"), at); err != nil {
		t.Fatal(err)
	}
	if s.View.Status != "resting" || s.View.LeaseUntil != nil || s.DueKind != "" {
		t.Fatal("break accumulated work or reminder")
	}
	s.confirm(at.Add(time.Minute))
	s.normalize(at.Add(5 * time.Minute))
	if s.View.Status != "paused" || s.View.PauseReason != "break_complete" || s.DueKind != "resume_ready" ||
		s.View.WorkElapsedSeconds != 1500 || s.View.WorkRemainingSeconds != 1500 {
		t.Fatalf("break auto-resumed: %+v", s)
	}
	s.normalize(at.Add(20 * time.Minute))
	if s.View.Status != "paused" {
		t.Fatal("poll auto resumed")
	}
	if err := s.command(stateCommand(&s, "resume"), at.Add(20*time.Minute)); err != nil {
		t.Fatal(err)
	}
	if s.View.Status != "working" || s.DueKind != "" || !s.ConfirmedAt.Equal(at.Add(20*time.Minute)) {
		t.Fatal("explicit resume failed")
	}
}

func TestLearningSessionLeaseGapReadAndPauseNeverInventTime(t *testing.T) {
	for _, gap := range []time.Duration{45*time.Second + time.Nanosecond, time.Minute, 24 * time.Hour} {
		s, now := sessionStateFixture()
		s.confirm(now.Add(15 * time.Second))
		s.touch(now.Add(15 * time.Second))
		lease := *s.View.LeaseUntil
		s.normalize(now.Add(30 * time.Second))
		if !s.View.LeaseUntil.Equal(lease) || s.View.WorkElapsedSeconds != 15 {
			t.Fatal("read confirmed or extended work")
		}
		if !s.normalize(now.Add(15*time.Second+gap)) || s.View.Status != "paused" || s.View.WorkElapsedSeconds != 15 {
			t.Fatalf("invented gap time: %+v", s)
		}
		cmd := stateCommand(&s, "resume")
		cmd.DeviceID = uuid.NewString()
		at := now.Add(15*time.Second + gap)
		if err := s.command(cmd, at); err != nil {
			t.Fatal(err)
		}
		s.confirm(at.Add(15 * time.Second))
		s.touch(at.Add(15 * time.Second))
		if s.View.WorkElapsedSeconds != 30 {
			t.Fatal("takeover invented gap")
		}
		pause := stateCommand(&s, "pause")
		pause.Reason = "background"
		if err := s.command(pause, at.Add(20*time.Second)); err != nil {
			t.Fatal(err)
		}
		s.normalize(at.Add(time.Hour))
		if s.View.WorkElapsedSeconds != 30 || s.View.Status != "paused" || s.View.PauseReason != "background" {
			t.Fatal("background pause changed confirmed time")
		}
	}
}

func TestLearningSessionSameDeviceWorkingResumeDiscardsUnconfirmedBackground(t *testing.T) {
	s, now := sessionStateFixture()
	s.confirm(now.Add(15 * time.Second))
	s.touch(now.Add(15 * time.Second))
	oldLease := *s.View.LeaseUntil
	s.normalize(now.Add(25 * time.Second))
	if !s.View.LeaseUntil.Equal(oldLease) || !s.ConfirmedAt.Equal(now.Add(15*time.Second)) {
		t.Fatal("foreground GET renewed lease or anchor")
	}
	if err := s.command(stateCommand(&s, "resume"), now.Add(30*time.Second)); err != nil {
		t.Fatal(err)
	}
	if !s.ConfirmedAt.Equal(now.Add(30*time.Second)) || s.View.WorkElapsedSeconds != 15 {
		t.Fatal("same-device resume credited unconfirmed background time")
	}
	s.confirm(now.Add(45 * time.Second))
	s.touch(now.Add(45 * time.Second))
	if s.View.WorkElapsedSeconds != 30 {
		t.Fatal("next heartbeat counted the discarded background gap")
	}
}

func TestLearningSessionSnoozeSkipAndConfigureReset(t *testing.T) {
	s, now := sessionStateFixture()
	s.CycleNanos = s.ThresholdNanos
	s.confirm(now)
	s.touch(now)
	oldID := s.DueID
	minutes := 2
	cmd := stateCommand(&s, "snooze")
	cmd.Minutes = &minutes
	if err := s.command(cmd, now); err != nil {
		t.Fatal(err)
	}
	if s.View.WorkRemainingSeconds != 120 || s.DueKind != "" {
		t.Fatal("snooze failed")
	}
	for i := 1; i <= 8; i++ {
		s.confirm(now.Add(time.Duration(i) * 15 * time.Second))
		s.touch(now.Add(time.Duration(i) * 15 * time.Second))
	}
	if s.DueKind != "break_due" || s.DueID == oldID {
		t.Fatal("snooze did not create distinct next due")
	}
	if err := s.command(stateCommand(&s, "skip_break"), now.Add(2*time.Minute)); err != nil {
		t.Fatal(err)
	}
	if s.View.WorkRemainingSeconds != 1500 || s.DueKind != "" {
		t.Fatal("skip did not reset next interval")
	}
	work, rest, off := 10, 3, false
	cmd = stateCommand(&s, "configure")
	cmd.WorkMinutes = &work
	cmd.BreakMinutes = &rest
	cmd.RemindersEnabled = &off
	at := now.Add(2 * time.Minute)
	if err := s.command(cmd, at); err != nil {
		t.Fatal(err)
	}
	if s.View.WorkRemainingSeconds != 600 || s.View.RemindersEnabled {
		t.Fatal("configuration did not reset")
	}
	if err := s.command(stateCommand(&s, "start_break"), at); err != nil {
		t.Fatal(err)
	}
	if !s.View.BreakUntil.Equal(at.Add(3 * time.Minute)) {
		t.Fatal("configured break ignored")
	}
	if err := s.command(stateCommand(&s, "skip_break"), at); err != nil {
		t.Fatal(err)
	}
	if s.View.Status != "paused" || s.View.PauseReason != "break_skipped" || s.View.BreakUntil != nil {
		t.Fatal("skipping break auto-resumed")
	}
	if err := s.command(stateCommand(&s, "end"), at); err != nil {
		t.Fatal(err)
	}
	if err := s.command(stateCommand(&s, "resume"), at); err == nil {
		t.Fatal("ended session resumed")
	}
}
