package server

import (
	"context"
	"encoding/json"
	"reflect"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

func (f *priorityFeedbackInput) validate(w priorityWork) error {
	if _, err := priorityUUID(f.FeedbackID); err != nil {
		return err
	}
	if _, err := priorityUUID(f.StepID); err != nil {
		return err
	}
	if !priorityBounded(10000, f.Comment) {
		return notebookInvalid("feedback comment exceeds 10000 characters")
	}
	if f.Source == "" {
		f.Source = "self_reported"
	}
	if f.Source != "self_reported" && f.Source != "imported_feedback" {
		return notebookInvalid("source must be self_reported or imported_feedback; neither is verified teacher feedback")
	}
	if f.MaxScore == nil && f.EarnedScore != nil {
		return notebookInvalid("earned_score requires max_score")
	}
	if f.MaxScore != nil {
		if err := priorityScores(f.EarnedScore, *f.MaxScore); err != nil {
			return err
		}
	}
	for _, step := range w.Steps {
		if step.ID == f.StepID {
			return nil
		}
	}
	return notebookInvalid("step_id must identify a step of this work")
}

func (r *priorityReviewInput) validate(w priorityWork) error {
	if _, err := priorityUUID(r.RequestID); err != nil {
		return err
	}
	if r.Action == "" {
		r.Action = "request"
	}
	if r.Action != "request" && r.Action != "resolve" {
		return notebookInvalid("action must be request or resolve")
	}
	if !priorityBounded(10000, r.Reason, r.Resolution) ||
		(r.Action == "request" && (strings.TrimSpace(r.Reason) == "" || r.Resolution != "")) ||
		(r.Action == "resolve" && strings.TrimSpace(r.Resolution) == "") {
		return notebookInvalid("review requests need a reason; resolutions need explicit resolution text")
	}
	if r.FeedbackID != "" {
		if _, err := priorityUUID(r.FeedbackID); err != nil {
			return err
		}
		found := false
		for _, f := range w.Feedback {
			if f.FeedbackID == r.FeedbackID {
				found = true
			}
		}
		if !found {
			return notebookInvalid("feedback_id must identify feedback on this work")
		}
	}
	return nil
}

func priorityWorkHistory(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte) (json.RawMessage, error) {
	var feedback priorityFeedbackInput
	var review priorityReviewInput
	var id string
	if op == "work.feedback" {
		if err := notebookDecode(payload, &feedback); err != nil {
			return nil, err
		}
		id = feedback.ID
	} else {
		if err := notebookDecode(payload, &review); err != nil {
			return nil, err
		}
		id = review.ID
	}
	if _, err := priorityUUID(id); err != nil {
		return nil, err
	}
	d, err := priorityRead(ctx, tx, uid, "work", id)
	if err != nil {
		return nil, err
	}
	var w priorityWork
	if err := json.Unmarshal(d.Payload, &w); err != nil {
		return nil, err
	}
	if op == "work.feedback" {
		if err := feedback.validate(w); err != nil {
			return nil, err
		}
		for _, old := range w.Feedback {
			if old.FeedbackID == feedback.FeedbackID {
				if !reflect.DeepEqual(old.priorityFeedbackInput, feedback) {
					return nil, priorityConflict()
				}
				return priorityView(d), nil
			}
		}
		if len(w.Feedback) >= 500 {
			return nil, notebookInvalid("at most 500 feedback entries per work")
		}
		w.Feedback = append(w.Feedback, priorityFeedback{priorityFeedbackInput: feedback, ActorID: uid.String(), Verified: false, CreatedAt: time.Now().UTC()})
	} else {
		if err := review.validate(w); err != nil {
			return nil, err
		}
		open := false
		var requested *priorityReview
		for i := range w.ReviewRequests {
			old := &w.ReviewRequests[i]
			if old.RequestID == review.RequestID {
				if old.Action == review.Action {
					if !reflect.DeepEqual(old.priorityReviewInput, review) {
						return nil, priorityConflict()
					}
					return priorityView(d), nil
				}
				if old.Action == "request" {
					requested = old
					open = true
				} else {
					open = false
				}
			}
		}
		if review.Action == "resolve" && (!open || requested == nil ||
			(review.FeedbackID != "" && review.FeedbackID != requested.FeedbackID)) {
			return nil, notebookInvalid("resolve requires an open request with matching feedback")
		}
		if len(w.ReviewRequests) >= 500 {
			return nil, notebookInvalid("at most 500 review history entries per work")
		}
		w.ReviewRequests = append(w.ReviewRequests, priorityReview{priorityReviewInput: review, ActorID: uid.String(), Source: "self_reported", CreatedAt: time.Now().UTC()})
	}
	if len(notebookValue(w)) > notebookPayloadLimit {
		return nil, notebookInvalid("work history exceeds document size limit")
	}
	if _, err := tx.Exec(ctx, `UPDATE priority_learning_documents SET payload=$3 WHERE id=$1 AND user_id=$2`, id, uid, notebookValue(w)); err != nil {
		return nil, err
	}
	d, err = priorityRead(ctx, tx, uid, "work", id)
	return priorityView(d), err
}

func priorityValidateHistory(w priorityWork, uid uuid.UUID) error {
	if len(w.Feedback) > 500 || len(w.ReviewRequests) > 500 {
		return notebookInvalid("oversized work history")
	}
	seen := map[string]bool{}
	for _, f := range w.Feedback {
		if f.ID != w.ID || f.ActorID != uid.String() || f.Verified || f.CreatedAt.IsZero() {
			return notebookInvalid("invalid or unverifiable feedback provenance")
		}
		if err := f.priorityFeedbackInput.validate(w); err != nil {
			return err
		}
		if seen[f.FeedbackID] {
			return notebookInvalid("duplicate feedback history")
		}
		seen[f.FeedbackID] = true
	}
	requests := map[string]priorityReview{}
	resolved := map[string]bool{}
	for _, r := range w.ReviewRequests {
		if r.ID != w.ID || r.ActorID != uid.String() || r.Source != "self_reported" || r.CreatedAt.IsZero() {
			return notebookInvalid("invalid review provenance")
		}
		if err := r.priorityReviewInput.validate(w); err != nil {
			return err
		}
		old, exists := requests[r.RequestID]
		if r.Action == "request" {
			if exists {
				return notebookInvalid("duplicate review request")
			}
			requests[r.RequestID] = r
		} else {
			if !exists || resolved[r.RequestID] || (r.FeedbackID != "" && r.FeedbackID != old.FeedbackID) {
				return notebookInvalid("resolution without matching open request")
			}
			resolved[r.RequestID] = true
		}
	}
	return nil
}
