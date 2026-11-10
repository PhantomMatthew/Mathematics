package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/phantommatthew/mathematics/pkg/auth"
	notificationpolicy "github.com/phantommatthew/mathematics/services/notification/policy"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type learningSessionStart struct {
	ID               string `json:"id"`
	DeviceID         string `json:"device_id"`
	Goal             string `json:"goal"`
	WorkMinutes      int    `json:"work_minutes"`
	BreakMinutes     int    `json:"break_minutes"`
	RemindersEnabled *bool  `json:"reminders_enabled"`
	TimeZone         string `json:"time_zone"`
}

type learningSessionCommand struct {
	ID               string  `json:"id"`
	RequestID        string  `json:"request_id"`
	Action           string  `json:"action"`
	ExpectedRevision *int64  `json:"expected_revision"`
	DeviceID         string  `json:"device_id"`
	Reason           string  `json:"reason,omitempty"`
	Goal             *string `json:"goal,omitempty"`
	Minutes          *int    `json:"minutes,omitempty"`
	WorkMinutes      *int    `json:"work_minutes,omitempty"`
	BreakMinutes     *int    `json:"break_minutes,omitempty"`
	RemindersEnabled *bool   `json:"reminders_enabled,omitempty"`
	TimeZone         *string `json:"time_zone,omitempty"`
}

func learningSessionZone(zone string) bool {
	if zone == "" || zone == "Local" || len(zone) > 100 || zone != strings.TrimSpace(zone) {
		return false
	}
	_, err := time.LoadLocation(zone)
	return err == nil
}

func learningSessionDevice(ctx context.Context, uid uuid.UUID, raw string) error {
	id, err := notebookUUID(raw)
	if err != nil {
		return err
	}
	c, ok := auth.ClaimsFromContext(ctx)
	if !ok || c.Type != auth.TokenAccess || c.UserID != uid || c.DeviceID == uuid.Nil || c.DeviceID != id {
		return status.Error(codes.PermissionDenied, "authenticated matching device required")
	}
	return nil
}

func learningSessionFingerprint(v any) string {
	sum := sha256.Sum256(notebookValue(v))
	return hex.EncodeToString(sum[:])
}

func learningSessionLoad(ctx context.Context, tx pgx.Tx, uid uuid.UUID, id string) (*learningSessionState, error) {
	var raw []byte
	err := tx.QueryRow(ctx, `SELECT state FROM learning_sessions WHERE user_id=$1 AND id=$2 FOR UPDATE`, uid, id).Scan(&raw)
	if err != nil {
		return nil, err
	}
	var s learningSessionState
	if err := json.Unmarshal(raw, &s); err != nil {
		return nil, err
	}
	return &s, nil
}

func learningSessionSave(ctx context.Context, tx pgx.Tx, uid uuid.UUID, s *learningSessionState) error {
	_, err := tx.Exec(ctx, `UPDATE learning_sessions SET state=$3,continuable=$4,updated_at=$5 WHERE id=$1 AND user_id=$2`,
		s.View.ID, uid, notebookValue(s), s.View.Status != "ended", s.View.UpdatedAt)
	return err
}

func learningSessionResponse(ctx context.Context, tx pgx.Tx, uid uuid.UUID, s *learningSessionState, now time.Time) (json.RawMessage, error) {
	var view *learningSessionView
	var reminder *learningSessionReminder
	if s != nil {
		view = &s.View
		// Preferences are checked even for an already-delivered banner. Session
		// cadence is separate from the report producer's 24-hour frequency cap.
		if s.View.RemindersEnabled && s.DueKind != "" && s.View.Status != "ended" {
			allowed, _, _, err := notificationpolicy.InAppReview(ctx, tx, uid, now, now.AddDate(0, 0, 7))
			if err != nil {
				return nil, err
			}
			if allowed {
				var last *time.Time
				if err := tx.QueryRow(ctx, `SELECT last_alert_at FROM learning_session_owners WHERE user_id=$1 FOR UPDATE`, uid).Scan(&last); err != nil {
					return nil, err
				}
				if s.Delivered || last == nil || !now.Before(last.Add(30*time.Second)) {
					if !s.Delivered {
						if _, err := tx.Exec(ctx, `UPDATE learning_session_owners SET last_alert_at=$2 WHERE user_id=$1`, uid, now); err != nil {
							return nil, err
						}
						s.Delivered = true
						if err := learningSessionSave(ctx, tx, uid, s); err != nil {
							return nil, err
						}
					}
					reminder = &learningSessionReminder{ID: s.DueID, Kind: s.DueKind, Title: "可以休息或切换任务", Reason: "你主动设置的计时已到，可自行选择休息、切换任务或继续；这不是专注度或学习效果判断。"}
					if s.DueKind == "resume_ready" {
						reminder.Title, reminder.Reason = "休息时间到了", "准备好后请主动继续；会话不会自动开始计时。"
					}
				}
			}
		}
	}
	return notebookValue(struct {
		Session    *learningSessionView     `json:"session"`
		Reminder   *learningSessionReminder `json:"reminder"`
		ServerTime time.Time                `json:"server_time"`
		OwnerOnly  bool                     `json:"owner_only"`
	}{view, reminder, now, true}), nil
}

func learningSessionQuota(ctx context.Context, tx pgx.Tx, uid uuid.UUID, table string, limit int) error {
	var count int
	if err := tx.QueryRow(ctx, `SELECT count(*) FROM `+table+` WHERE user_id=$1`, uid).Scan(&count); err != nil {
		return err
	}
	if count >= limit {
		return status.Error(codes.ResourceExhausted, "seven-day session receipt quota reached")
	}
	return nil
}

func learningSessionOperation(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte, now time.Time) (json.RawMessage, error) {
	if err := coordinationOwner(ctx, uid); err != nil {
		return nil, err
	}
	if _, err := tx.Exec(ctx, `INSERT INTO learning_session_owners(user_id) VALUES($1) ON CONFLICT DO NOTHING`, uid); err != nil {
		return nil, err
	}
	switch op {
	case "learning.session.current", "learning.session.delete":
		if err := notebookDecode(payload, &struct{}{}); err != nil {
			return nil, err
		}
		if op == "learning.session.delete" {
			if _, err := tx.Exec(ctx, `UPDATE learning_session_ids SET expires_at=$2 WHERE user_id=$1
				AND id IN (SELECT id FROM learning_sessions WHERE user_id=$1)`, uid, now.AddDate(0, 0, 7)); err != nil {
				return nil, err
			}
			if _, err := tx.Exec(ctx, `DELETE FROM learning_sessions WHERE user_id=$1`, uid); err != nil {
				return nil, err
			}
			return learningSessionResponse(ctx, tx, uid, nil, now)
		}
		var id string
		err := tx.QueryRow(ctx, `SELECT id::text FROM learning_sessions WHERE user_id=$1
			ORDER BY continuable DESC,updated_at DESC,id LIMIT 1`, uid).Scan(&id)
		if errors.Is(err, pgx.ErrNoRows) {
			return learningSessionResponse(ctx, tx, uid, nil, now)
		}
		if err != nil {
			return nil, err
		}
		s, err := learningSessionLoad(ctx, tx, uid, id)
		if err != nil {
			return nil, err
		}
		s.normalize(now)
		if err := learningSessionSave(ctx, tx, uid, s); err != nil {
			return nil, err
		}
		return learningSessionResponse(ctx, tx, uid, s, now)
	case "learning.session.start":
		return learningSessionStartOperation(ctx, tx, uid, payload, now)
	case "learning.session.get":
		var req struct {
			ID string `json:"id"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if _, err := notebookUUID(req.ID); err != nil {
			return nil, err
		}
		s, err := learningSessionLoad(ctx, tx, uid, req.ID)
		if err != nil {
			return nil, err
		}
		s.normalize(now)
		if err := learningSessionSave(ctx, tx, uid, s); err != nil {
			return nil, err
		}
		return learningSessionResponse(ctx, tx, uid, s, now)
	case "learning.session.heartbeat":
		var req struct {
			ID               string `json:"id"`
			DeviceID         string `json:"device_id"`
			ExpectedRevision *int64 `json:"expected_revision"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if _, err := notebookUUID(req.ID); err != nil {
			return nil, err
		}
		if err := learningSessionDevice(ctx, uid, req.DeviceID); err != nil {
			return nil, err
		}
		req.DeviceID = uuid.MustParse(req.DeviceID).String()
		if req.ExpectedRevision == nil || *req.ExpectedRevision < 1 {
			return nil, notebookInvalid("positive expected_revision required")
		}
		s, err := learningSessionLoad(ctx, tx, uid, req.ID)
		if err != nil {
			return nil, err
		}
		if s.View.DeviceID != req.DeviceID || s.View.Revision != *req.ExpectedRevision {
			return nil, sessionConflict("device or revision changed")
		}
		if !s.normalize(now) {
			if s.View.Status != "working" {
				return nil, sessionConflict("explicit resume required")
			}
			s.confirm(now)
			s.touch(now)
		}
		if err := learningSessionSave(ctx, tx, uid, s); err != nil {
			return nil, err
		}
		return learningSessionResponse(ctx, tx, uid, s, now)
	case "learning.session.command":
		return learningSessionCommandOperation(ctx, tx, uid, payload, now)
	default:
		return nil, notebookInvalid("unsupported session operation")
	}
}

func learningSessionStartOperation(ctx context.Context, tx pgx.Tx, uid uuid.UUID, payload []byte, now time.Time) (json.RawMessage, error) {
	var req learningSessionStart
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	if _, err := notebookUUID(req.ID); err != nil {
		return nil, err
	}
	if err := learningSessionDevice(ctx, uid, req.DeviceID); err != nil {
		return nil, err
	}
	req.ID, req.DeviceID = uuid.MustParse(req.ID).String(), uuid.MustParse(req.DeviceID).String()
	if strings.TrimSpace(req.Goal) == "" || utf8.RuneCountInString(req.Goal) > 200 ||
		req.WorkMinutes < 5 || req.WorkMinutes > 120 || req.BreakMinutes < 1 || req.BreakMinutes > 30 ||
		req.RemindersEnabled == nil || !learningSessionZone(req.TimeZone) {
		return nil, notebookInvalid("goal (1..200), work_minutes (5..120), break_minutes (1..30), explicit reminders_enabled and IANA time_zone required")
	}
	fp := learningSessionFingerprint(req)
	var old string
	err := tx.QueryRow(ctx, `SELECT fingerprint FROM learning_session_ids WHERE id=$1 AND user_id=$2`, req.ID, uid).Scan(&old)
	if err == nil {
		if old != fp {
			return nil, sessionConflict("start payload differs")
		}
		s, err := learningSessionLoad(ctx, tx, uid, req.ID)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, sessionConflict("session erased; choose a fresh ID")
		}
		if err != nil {
			return nil, err
		}
		s.normalize(now)
		if err := learningSessionSave(ctx, tx, uid, s); err != nil {
			return nil, err
		}
		return learningSessionResponse(ctx, tx, uid, s, now)
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	if err := learningSessionQuota(ctx, tx, uid, "learning_session_ids", 200); err != nil {
		return nil, err
	}
	var exists bool
	if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM learning_sessions WHERE user_id=$1 AND continuable)`, uid).Scan(&exists); err != nil {
		return nil, err
	}
	if exists {
		return nil, sessionConflict("a continuable session already exists")
	}
	if _, err := tx.Exec(ctx, `INSERT INTO learning_session_ids(id,user_id,fingerprint,expires_at) VALUES($1,$2,$3,$4)`,
		req.ID, uid, fp, now.AddDate(0, 0, 7)); err != nil {
		return nil, err
	}
	until := now.Add(learningSessionLease)
	s := &learningSessionState{View: learningSessionView{ID: req.ID, Goal: req.Goal, Status: "working", DeviceID: req.DeviceID,
		WorkMinutes: req.WorkMinutes, BreakMinutes: req.BreakMinutes, RemindersEnabled: *req.RemindersEnabled, TimeZone: req.TimeZone,
		LeaseUntil: &until, CreatedAt: now}, ConfirmedAt: now}
	s.resetCycle()
	s.touch(now)
	if _, err := tx.Exec(ctx, `INSERT INTO learning_sessions(id,user_id,continuable,state,updated_at) VALUES($1,$2,true,$3,$4)`,
		req.ID, uid, notebookValue(s), now); err != nil {
		return nil, err
	}
	return learningSessionResponse(ctx, tx, uid, s, now)
}

func (req *learningSessionCommand) validate() error {
	if _, err := notebookUUID(req.ID); err != nil {
		return err
	}
	if _, err := notebookUUID(req.RequestID); err != nil {
		return err
	}
	if req.ExpectedRevision == nil || *req.ExpectedRevision < 1 {
		return notebookInvalid("positive expected_revision required")
	}
	switch req.Action {
	case "pause", "resume", "start_break", "skip_break", "snooze", "end", "configure", "switch_task":
	default:
		return notebookInvalid("unknown session action")
	}
	if req.Reason != "" && (req.Action != "pause" || req.Reason != "manual" && req.Reason != "background") {
		return notebookInvalid("reason is manual or background for pause only")
	}
	if req.Action == "switch_task" {
		if req.Goal == nil || strings.TrimSpace(*req.Goal) == "" || utf8.RuneCountInString(*req.Goal) > 200 {
			return notebookInvalid("switch_task requires a nonempty goal of at most 200 characters")
		}
		goal := strings.TrimSpace(*req.Goal)
		req.Goal = &goal
	} else if req.Goal != nil {
		return notebookInvalid("goal is switch_task-only")
	}
	if req.Action == "snooze" {
		if req.Minutes == nil || *req.Minutes < 1 || *req.Minutes > 30 {
			return notebookInvalid("snooze minutes 1..30 required")
		}
	} else if req.Minutes != nil {
		return notebookInvalid("minutes is snooze-only")
	}
	settings := req.WorkMinutes != nil || req.BreakMinutes != nil || req.RemindersEnabled != nil || req.TimeZone != nil
	if settings && req.Action != "configure" || !settings && req.Action == "configure" {
		return notebookInvalid("configure settings required and configure-only")
	}
	if req.WorkMinutes != nil && (*req.WorkMinutes < 5 || *req.WorkMinutes > 120) ||
		req.BreakMinutes != nil && (*req.BreakMinutes < 1 || *req.BreakMinutes > 30) ||
		req.TimeZone != nil && !learningSessionZone(*req.TimeZone) {
		return notebookInvalid("invalid session settings")
	}
	return nil
}

func learningSessionCommandOperation(ctx context.Context, tx pgx.Tx, uid uuid.UUID, payload []byte, now time.Time) (json.RawMessage, error) {
	var req learningSessionCommand
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	if err := req.validate(); err != nil {
		return nil, err
	}
	if err := learningSessionDevice(ctx, uid, req.DeviceID); err != nil {
		return nil, err
	}
	req.ID, req.RequestID, req.DeviceID = uuid.MustParse(req.ID).String(), uuid.MustParse(req.RequestID).String(), uuid.MustParse(req.DeviceID).String()
	fp := learningSessionFingerprint(req)
	var old string
	err := tx.QueryRow(ctx, `SELECT fingerprint FROM learning_session_commands WHERE request_id=$1 AND user_id=$2`, req.RequestID, uid).Scan(&old)
	replay := err == nil
	if replay && old != fp {
		return nil, sessionConflict("request_id payload differs")
	}
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	s, err := learningSessionLoad(ctx, tx, uid, req.ID)
	if err != nil {
		return nil, err
	}
	if !replay {
		if *req.ExpectedRevision != s.View.Revision {
			return nil, sessionConflict("revision changed")
		}
		if err := learningSessionQuota(ctx, tx, uid, "learning_session_commands", 1000); err != nil {
			return nil, err
		}
		s.normalize(now)
		if err := s.command(req, now); err != nil {
			return nil, err
		}
		if _, err := tx.Exec(ctx, `INSERT INTO learning_session_commands(request_id,session_id,user_id,fingerprint,created_at) VALUES($1,$2,$3,$4,$5)`,
			req.RequestID, req.ID, uid, fp, now); err != nil {
			return nil, err
		}
	} else {
		s.normalize(now)
	}
	if err := learningSessionSave(ctx, tx, uid, s); err != nil {
		return nil, err
	}
	return learningSessionResponse(ctx, tx, uid, s, now)
}
