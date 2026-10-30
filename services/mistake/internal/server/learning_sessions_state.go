package server

import (
	"time"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

const learningSessionLease = 45 * time.Second

type learningSessionView struct {
	ID                   string     `json:"id"`
	Goal                 string     `json:"goal"`
	Status               string     `json:"status"`
	DeviceID             string     `json:"device_id"`
	Revision             int64      `json:"revision"`
	WorkMinutes          int        `json:"work_minutes"`
	BreakMinutes         int        `json:"break_minutes"`
	RemindersEnabled     bool       `json:"reminders_enabled"`
	TimeZone             string     `json:"time_zone"`
	WorkElapsedSeconds   int64      `json:"work_elapsed_seconds"`
	WorkRemainingSeconds int64      `json:"work_remaining_seconds"`
	BreakUntil           *time.Time `json:"break_until,omitempty"`
	LeaseUntil           *time.Time `json:"lease_until,omitempty"`
	PauseReason          string     `json:"pause_reason,omitempty"`
	CreatedAt            time.Time  `json:"created_at"`
	UpdatedAt            time.Time  `json:"updated_at"`
}

type learningSessionState struct {
	View           learningSessionView `json:"view"`
	ConfirmedAt    time.Time           `json:"confirmed_at"`
	WorkNanos      int64               `json:"work_nanos"`
	CycleNanos     int64               `json:"cycle_nanos"`
	ThresholdNanos int64               `json:"threshold_nanos"`
	Cycle          int64               `json:"cycle"`
	DueKind        string              `json:"due_kind"`
	DueID          string              `json:"due_id"`
	Delivered      bool                `json:"delivered"`
}

type learningSessionReminder struct {
	ID     string `json:"id"`
	Kind   string `json:"kind"`
	Title  string `json:"title"`
	Reason string `json:"reason"`
}

func (s *learningSessionState) touch(now time.Time) {
	s.View.Revision++
	s.View.UpdatedAt = now
	s.View.WorkElapsedSeconds = s.WorkNanos / int64(time.Second)
	remaining := s.ThresholdNanos - s.CycleNanos
	if remaining < 0 {
		remaining = 0
	}
	s.View.WorkRemainingSeconds = (remaining + int64(time.Second) - 1) / int64(time.Second)
}

func (s *learningSessionState) clearDue() {
	s.DueKind, s.DueID, s.Delivered = "", "", false
}

func (s *learningSessionState) due(kind string) {
	if s.DueKind == kind {
		return
	}
	s.DueKind = kind
	id, _ := uuid.Parse(s.View.ID)
	s.DueID = uuid.NewSHA1(id, []byte(kind+":"+time.Duration(s.Cycle).String())).String()
	s.Delivered = false
}

// Reads may expire a lease but never confirm or extend work. An unconfirmed
// interval longer than the lease is discarded in its entirety, not clamped.
func (s *learningSessionState) normalize(now time.Time) bool {
	if s.View.Status == "working" && (s.View.LeaseUntil == nil || now.After(*s.View.LeaseUntil)) {
		s.View.Status, s.View.PauseReason, s.View.LeaseUntil = "paused", "lease_expired", nil
		s.clearDue()
		s.touch(now)
		return true
	}
	if s.View.Status == "resting" && s.View.BreakUntil != nil && !now.Before(*s.View.BreakUntil) {
		s.View.Status, s.View.PauseReason, s.View.BreakUntil = "paused", "break_complete", nil
		s.due("resume_ready")
		s.touch(now)
		return true
	}
	return false
}

func (s *learningSessionState) confirm(now time.Time) {
	if s.View.Status != "working" || now.Before(s.ConfirmedAt) {
		return
	}
	if s.normalize(now) {
		return
	}
	delta := now.Sub(s.ConfirmedAt)
	s.WorkNanos += int64(delta)
	s.CycleNanos += int64(delta)
	s.ConfirmedAt = now
	until := now.Add(learningSessionLease)
	s.View.LeaseUntil = &until
	if s.CycleNanos >= s.ThresholdNanos {
		s.due("break_due")
	}
}

func (s *learningSessionState) resetCycle() {
	s.Cycle++
	s.CycleNanos = 0
	s.ThresholdNanos = int64(time.Duration(s.View.WorkMinutes) * time.Minute)
	s.clearDue()
}

func sessionConflict(message string) error {
	return status.Error(codes.Aborted, "SESSION_CONFLICT: "+message+"; reload current session")
}

func (s *learningSessionState) command(req learningSessionCommand, now time.Time) error {
	if s.View.Status == "ended" {
		return sessionConflict("session ended")
	}
	sameDevice := req.DeviceID == s.View.DeviceID
	// Only an authenticated heartbeat confirms time. Even manual commands do
	// not invent the interval since the last heartbeat.
	switch req.Action {
	case "pause":
		s.View.Status, s.View.LeaseUntil, s.View.BreakUntil = "paused", nil, nil
		s.View.PauseReason = req.Reason
		if s.View.PauseReason == "" {
			s.View.PauseReason = "manual"
		}
		s.clearDue()
	case "end":
		s.View.Status, s.View.LeaseUntil, s.View.BreakUntil = "ended", nil, nil
		s.View.PauseReason = ""
		s.clearDue()
	case "switch_task":
		if !sameDevice {
			return sessionConflict("resume on this device before switching task")
		}
		s.View.Goal = *req.Goal
		s.View.Status, s.View.PauseReason = "paused", "task_switch"
		s.View.LeaseUntil, s.View.BreakUntil = nil, nil
		s.resetCycle()
	case "resume":
		s.View.DeviceID, s.View.Status, s.View.PauseReason = req.DeviceID, "working", ""
		s.View.BreakUntil = nil
		s.ConfirmedAt = now
		until := now.Add(learningSessionLease)
		s.View.LeaseUntil = &until
		if s.DueKind == "resume_ready" {
			s.clearDue()
		}
	case "start_break":
		if !sameDevice {
			return sessionConflict("resume on this device before changing work")
		}
		until := now.Add(time.Duration(s.View.BreakMinutes) * time.Minute)
		s.View.Status, s.View.BreakUntil, s.View.LeaseUntil, s.View.PauseReason = "resting", &until, nil, ""
		s.resetCycle()
	case "skip_break":
		if !sameDevice {
			return sessionConflict("resume on this device before changing work")
		}
		s.resetCycle()
		if s.View.Status == "working" {
			s.ConfirmedAt = now
		}
		if s.View.Status == "resting" {
			s.View.Status, s.View.BreakUntil, s.View.PauseReason = "paused", nil, "break_skipped"
		}
	case "snooze":
		if !sameDevice || s.View.Status != "working" || s.DueKind != "break_due" {
			return sessionConflict("active work reminder on this device required")
		}
		s.Cycle++
		s.ThresholdNanos = s.CycleNanos + int64(time.Duration(*req.Minutes)*time.Minute)
		s.ConfirmedAt = now
		s.clearDue()
	case "configure":
		if !sameDevice {
			return sessionConflict("resume on this device before configuring")
		}
		timingChanged := req.WorkMinutes != nil && *req.WorkMinutes != s.View.WorkMinutes ||
			req.BreakMinutes != nil && *req.BreakMinutes != s.View.BreakMinutes
		if req.WorkMinutes != nil {
			s.View.WorkMinutes = *req.WorkMinutes
		}
		if req.BreakMinutes != nil {
			s.View.BreakMinutes = *req.BreakMinutes
		}
		if req.RemindersEnabled != nil {
			s.View.RemindersEnabled = *req.RemindersEnabled
		}
		if req.TimeZone != nil {
			s.View.TimeZone = *req.TimeZone
		}
		if timingChanged {
			s.resetCycle()
			if s.View.Status == "working" {
				s.ConfirmedAt = now
			}
			if s.View.Status == "resting" {
				until := now.Add(time.Duration(s.View.BreakMinutes) * time.Minute)
				s.View.BreakUntil = &until
			}
		}
	}
	s.touch(now)
	return nil
}
