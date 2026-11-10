package content

import (
	"context"
	"encoding/json"
	"strings"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/phantommatthew/mathematics/pkg/competition"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type PaperItem struct {
	ContentID string `json:"content_id"`
	Revision  int    `json:"revision"`
}

type PaperSection struct {
	Title string      `json:"title"`
	Items []PaperItem `json:"items"`
}

type PaperBody struct {
	Title            string         `json:"title"`
	ContestTagID     int32          `json:"contest_tag_id"`
	Year             int            `json:"year"`
	Round            string         `json:"round"`
	DurationMinutes  int            `json:"duration_minutes"`
	Stages           []string       `json:"stages"`
	CompetitionLevel string         `json:"competition_level,omitempty"`
	TrackID          int32          `json:"track_id,omitempty"`
	Sections         []PaperSection `json:"sections"`
	Instructions     string         `json:"instructions,omitempty"`
	Rights           Rights         `json:"rights"`
	ChangeNote       string         `json:"change_note,omitempty"`
}

// ValidatePaper checks the paper shape. requirePublished is true at submit and publish.
func ValidatePaper(ctx context.Context, tx pgx.Tx, subjectID int16, b *PaperBody, requirePublished bool) error {
	if b == nil || strings.TrimSpace(b.Title) == "" || utf8.RuneCountInString(b.Title) > maxTitleRunes {
		return status.Error(codes.InvalidArgument, "CONTENT_TITLE_AND_SOURCE_REQUIRED")
	}
	if b.ContestTagID < 1 {
		return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
	}
	if err := tx.QueryRow(ctx, `SELECT true FROM competition_tags WHERE id=$1 AND facet='contest' AND subject_id=$2 AND NOT deprecated`, b.ContestTagID, subjectID).Scan(new(bool)); err != nil {
		return status.Error(codes.InvalidArgument, "PROBLEM_TAG_INVALID")
	}
	if b.Year < 2000 || b.Year > 2100 || strings.TrimSpace(b.Round) == "" || utf8.RuneCountInString(b.Round) > maxRoundRunes {
		return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
	}
	if b.DurationMinutes < 1 || b.DurationMinutes > 600 || !competition.ValidStages(b.Stages) {
		return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
	}
	if b.CompetitionLevel != "" && b.TrackID == 0 {
		return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
	}
	if b.TrackID != 0 {
		var raw []byte
		var trackSubject int16
		if err := tx.QueryRow(ctx, `SELECT subject_id, levels FROM competition_tracks WHERE id=$1 AND NOT deprecated`, b.TrackID).Scan(&trackSubject, &raw); err != nil || trackSubject != subjectID {
			return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
		}
		if b.CompetitionLevel != "" {
			var levels []competition.Level
			if json.Unmarshal(raw, &levels) != nil {
				return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
			}
			if _, ok := competition.FindLevel(levels, b.CompetitionLevel); !ok {
				return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
			}
		}
	}
	if len(b.Sections) < 1 || len(b.Sections) > 10 {
		return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
	}
	total := 0
	seen := map[string]bool{}
	for _, section := range b.Sections {
		if strings.TrimSpace(section.Title) == "" || utf8.RuneCountInString(section.Title) > maxTitleRunes || len(section.Items) == 0 {
			return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
		}
		for _, item := range section.Items {
			total++
			if total > 60 || !contentUUID(item.ContentID) || item.Revision < 1 || seen[item.ContentID] {
				return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
			}
			seen[item.ContentID] = true
			var kind string
			var itemSubject int16
			var published *int
			err := tx.QueryRow(ctx, `SELECT d.kind, d.subject_id, d.published_revision FROM knowledge_content_documents d WHERE d.id=$1`, item.ContentID).
				Scan(&kind, &itemSubject, &published)
			if err != nil || kind != "problem" || itemSubject != subjectID {
				return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
			}
			if requirePublished {
				var statusName string
				err = tx.QueryRow(ctx, `SELECT status FROM knowledge_content_revisions WHERE content_id=$1 AND revision=$2`, item.ContentID, item.Revision).Scan(&statusName)
				if err != nil || statusName != "published" {
					return status.Error(codes.FailedPrecondition, "PAPER_PROBLEM_NOT_PUBLISHED")
				}
			}
		}
	}
	if total < 1 {
		return status.Error(codes.InvalidArgument, "PAPER_ITEMS_INVALID")
	}
	if utf8.RuneCountInString(b.Instructions) > maxInstructions || utf8.RuneCountInString(b.ChangeNote) > maxChangeNote {
		return status.Error(codes.InvalidArgument, "CONTENT_TEXT_TOO_LARGE")
	}
	if err := validateRights(b.Rights, false); err != nil {
		return err
	}
	raw, _ := json.Marshal(b)
	if len(raw) > maxPaperPayload {
		return status.Error(codes.InvalidArgument, "CONTENT_TEXT_TOO_LARGE")
	}
	return nil
}

func paperScore(ctx context.Context, tx pgx.Tx, b PaperBody) (float64, error) {
	total := 0.0
	for _, section := range b.Sections {
		for _, item := range section.Items {
			var raw []byte
			if err := tx.QueryRow(ctx, `SELECT payload FROM knowledge_content_revisions WHERE content_id=$1 AND revision=$2`, item.ContentID, item.Revision).Scan(&raw); err != nil {
				return 0, err
			}
			var problem ProblemBody
			if json.Unmarshal(raw, &problem) != nil {
				return 0, status.Error(codes.Internal, "invalid stored problem")
			}
			for _, part := range problem.Parts {
				total += part.MaxScore
			}
		}
	}
	return total, nil
}
