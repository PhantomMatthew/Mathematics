package content

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/phantommatthew/mathematics/pkg/competition"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type SnapshotProblemRef struct {
	ContentID string
	Revision  int
}

type SnapshotRequest struct {
	PaperID       string
	PaperRevision int
	Problems      []SnapshotProblemRef
	MetadataOnly  bool
}

type SnapshotSection struct {
	Title string               `json:"title"`
	Items []SnapshotProblemRef `json:"items"`
}

type SnapshotPaper struct {
	Title           string            `json:"title"`
	DurationMinutes int               `json:"duration_minutes"`
	TotalScore      float64           `json:"total_score"`
	Sections        []SnapshotSection `json:"sections"`
}

type SnapshotProblem struct {
	ContentID string
	Revision  int
	Body      []byte
	TagCodes  []string
	KpIDs     []int64
	TrackIDs  []int32
}

type SnapshotResult struct {
	SubjectID int32
	Paper     *SnapshotPaper
	Problems  []SnapshotProblem
}

// Snapshot returns published problem bodies for an acting learner.
// metadata_only skips the stage gate and omits problem bodies.
func Snapshot(ctx context.Context, pool *pgxpool.Pool, actingUser uuid.UUID, req SnapshotRequest) (*SnapshotResult, error) {
	if actingUser == uuid.Nil {
		return nil, status.Error(codes.Unauthenticated, "acting user required")
	}
	tx, err := pool.Begin(ctx)
	if err != nil {
		return nil, status.Error(codes.Unavailable, "content storage unavailable")
	}
	defer tx.Rollback(ctx)
	if !req.MetadataOnly {
		if err := requireLearnerAccess(ctx, tx, actingUser); err != nil {
			return nil, err
		}
	}
	if req.PaperID != "" {
		return snapshotPaper(ctx, tx, req)
	}
	return snapshotProblems(ctx, tx, req.Problems, req.MetadataOnly)
}

func requireLearnerAccess(ctx context.Context, tx pgx.Tx, uid uuid.UUID) error {
	enabled := competition.EnabledStages()
	var grade pgtype.Int2
	err := tx.QueryRow(ctx, `SELECT grade FROM users WHERE id=$1`, uid).Scan(&grade)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return status.Error(codes.Internal, "user grade")
	}
	var ptr *int16
	if err == nil && grade.Valid {
		ptr = &grade.Int16
	}
	allowed, reason := competition.AccessAllowed(enabled, ptr)
	if !allowed {
		return status.Error(codes.FailedPrecondition, reason)
	}
	return nil
}

func snapshotPaper(ctx context.Context, tx pgx.Tx, req SnapshotRequest) (*SnapshotResult, error) {
	var subject int16
	var published *int
	var raw []byte
	err := tx.QueryRow(ctx, `SELECT d.subject_id, d.published_revision, r.payload
		FROM knowledge_content_documents d
		JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=$2
		WHERE d.id=$1 AND d.kind='paper' AND r.status='published'`, req.PaperID, req.PaperRevision).Scan(&subject, &published, &raw)
	if errors.Is(err, pgx.ErrNoRows) || published == nil || *published != req.PaperRevision {
		return nil, status.Error(codes.FailedPrecondition, "BANK_CONTENT_UNAVAILABLE")
	}
	if err != nil {
		return nil, err
	}
	var body PaperBody
	if json.Unmarshal(raw, &body) != nil {
		return nil, status.Error(codes.Internal, "invalid stored paper")
	}
	result := &SnapshotResult{SubjectID: int32(subject)}
	total, err := paperScore(ctx, tx, body)
	if err != nil {
		return nil, err
	}
	paper := &SnapshotPaper{Title: body.Title, DurationMinutes: body.DurationMinutes, TotalScore: total}
	var refs []SnapshotProblemRef
	for _, section := range body.Sections {
		out := SnapshotSection{Title: section.Title}
		for _, item := range section.Items {
			ref := SnapshotProblemRef{ContentID: item.ContentID, Revision: item.Revision}
			out.Items = append(out.Items, ref)
			refs = append(refs, ref)
		}
		paper.Sections = append(paper.Sections, out)
	}
	result.Paper = paper
	_, problems, err := loadSnapshotProblems(ctx, tx, refs, subject, req.MetadataOnly)
	if err != nil {
		return nil, err
	}
	result.Problems = problems
	return result, nil
}

func snapshotProblems(ctx context.Context, tx pgx.Tx, refs []SnapshotProblemRef, metadataOnly bool) (*SnapshotResult, error) {
	if len(refs) == 0 {
		return nil, status.Error(codes.InvalidArgument, "exactly one of paper_id or problems is required")
	}
	subject, problems, err := loadSnapshotProblems(ctx, tx, refs, 0, metadataOnly)
	if err != nil {
		return nil, err
	}
	return &SnapshotResult{SubjectID: int32(subject), Problems: problems}, nil
}

func loadSnapshotProblems(ctx context.Context, tx pgx.Tx, refs []SnapshotProblemRef, wantSubject int16, metadataOnly bool) (int16, []SnapshotProblem, error) {
	out := make([]SnapshotProblem, 0, len(refs))
	var subject int16
	for _, ref := range refs {
		var kind string
		var itemSubject int16
		var published *int
		var raw []byte
		err := tx.QueryRow(ctx, `SELECT d.kind, d.subject_id, d.published_revision, r.payload
			FROM knowledge_content_documents d
			JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=$2
			WHERE d.id=$1 AND r.status='published'`, ref.ContentID, ref.Revision).Scan(&kind, &itemSubject, &published, &raw)
		if errors.Is(err, pgx.ErrNoRows) || kind != "problem" || published == nil || *published != ref.Revision {
			return 0, nil, status.Error(codes.FailedPrecondition, "BANK_CONTENT_UNAVAILABLE")
		}
		if err != nil {
			return 0, nil, err
		}
		if wantSubject != 0 && itemSubject != wantSubject {
			return 0, nil, status.Error(codes.InvalidArgument, "BANK_SUBJECT_MISMATCH")
		}
		if subject == 0 {
			subject = itemSubject
		} else if subject != itemSubject {
			return 0, nil, status.Error(codes.InvalidArgument, "BANK_SUBJECT_MISMATCH")
		}
		var body ProblemBody
		if json.Unmarshal(raw, &body) != nil {
			return 0, nil, status.Error(codes.Internal, "invalid stored problem")
		}
		item := SnapshotProblem{ContentID: ref.ContentID, Revision: ref.Revision, KpIDs: body.KpIDs}
		if !metadataOnly {
			item.Body = raw
		}
		for _, kp := range body.KpIDs {
			var track pgtype.Int2
			if err := tx.QueryRow(ctx, `SELECT track_id FROM knowledge_points WHERE id=$1`, kp).Scan(&track); err == nil && track.Valid {
				item.TrackIDs = append(item.TrackIDs, int32(track.Int16))
			}
		}
		ids := append([]int32{}, body.TagIDs...)
		extra, err := tagIDsForRevision(ctx, tx, ref.ContentID, ref.Revision)
		if err != nil {
			return 0, nil, err
		}
		ids = append(ids, extra...)
		if len(ids) > 0 {
			rows, err := tx.Query(ctx, `SELECT code FROM competition_tags WHERE id = ANY($1::int[])`, ids)
			if err != nil {
				return 0, nil, err
			}
			for rows.Next() {
				var code string
				if err := rows.Scan(&code); err != nil {
					rows.Close()
					return 0, nil, err
				}
				item.TagCodes = append(item.TagCodes, code)
			}
			rows.Close()
			if err := rows.Err(); err != nil {
				return 0, nil, err
			}
		}
		out = append(out, item)
	}
	return subject, out, nil
}

func tagIDsForRevision(ctx context.Context, tx pgx.Tx, contentID string, revision int) ([]int32, error) {
	rows, err := tx.Query(ctx, `SELECT tag_id FROM knowledge_content_tag_resolutions
		WHERE content_id=$1 AND revision=$2 AND decision <> 'reject' AND tag_id IS NOT NULL`, contentID, revision)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var ids []int32
	for rows.Next() {
		var id int32
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		ids = append(ids, id)
	}
	return ids, rows.Err()
}
