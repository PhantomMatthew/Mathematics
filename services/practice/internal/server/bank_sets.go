package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"strings"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/structpb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/competition"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

// bankMistakeNamespace 固定命名空间，保证同一练习条目转出的错题 id 可重放。
var bankMistakeNamespace = uuid.MustParse("6f1c0c2e-7a4b-4e1a-9c3d-2b8e5a1d4f70")

func BankMistakeID(itemID uuid.UUID) uuid.UUID {
	return uuid.NewSHA1(bankMistakeNamespace, []byte(itemID.String()))
}

// ContentSnapshotter 以学生身份读取 knowledge-svc 的已发布题库快照。
type ContentSnapshotter interface {
	GetContentSnapshot(ctx context.Context, userID uuid.UUID, req *knowledgev1.GetContentSnapshotRequest) (*knowledgev1.GetContentSnapshotResponse, error)
}

func WithContentSnapshotter(s ContentSnapshotter) func(*PracticeServer) {
	return func(srv *PracticeServer) { srv.snapshots = s }
}

func (s *PracticeServer) createBankPracticeSet(ctx context.Context, uid uuid.UUID, req *practicev1.CreatePracticeSetRequest) (*practicev1.CreatePracticeSetResponse, error) {
	requestID, payload, snapReq, err := bankRequest(req)
	if err != nil {
		return nil, err
	}
	existing, err := sqlcdb.New(s.pool).GetPracticeSetByBankRequest(ctx, sqlcdb.GetPracticeSetByBankRequestParams{UserID: uid, BankRequestID: pgtype.UUID{Bytes: requestID, Valid: true}})
	if err == nil {
		return existingBankPracticeSet(existing, payload)
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Errorf(codes.Internal, "lookup bank request: %v", err)
	}
	if s.snapshots == nil {
		return nil, status.Error(codes.Unavailable, "content snapshot unavailable")
	}
	snap, err := s.snapshots.GetContentSnapshot(ctx, uid, snapReq)
	if err != nil {
		return nil, err
	}
	parts, err := bankParts(snap)
	if err != nil {
		return nil, err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, "SELECT pg_advisory_xact_lock(hashtextextended($1, 751))", uid.String()+":"+requestID.String()); err != nil {
		return nil, status.Errorf(codes.Internal, "lock bank request: %v", err)
	}
	q := sqlcdb.New(tx)
	existing, err = q.GetPracticeSetByBankRequest(ctx, sqlcdb.GetPracticeSetByBankRequestParams{UserID: uid, BankRequestID: pgtype.UUID{Bytes: requestID, Valid: true}})
	if err == nil {
		return existingBankPracticeSet(existing, payload)
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Errorf(codes.Internal, "lookup bank request: %v", err)
	}
	title := "题库练习"
	var timeLimit pgtype.Int4
	var paperID pgtype.UUID
	var paperRevision pgtype.Int4
	if snap.GetPaper() != nil {
		title = snap.Paper.Title
		if snap.Paper.DurationMinutes > 0 {
			timeLimit = pgtype.Int4{Int32: snap.Paper.DurationMinutes * 60, Valid: true}
		}
		if id, perr := uuid.Parse(req.BankPaperId); perr == nil {
			paperID = pgtype.UUID{Bytes: id, Valid: true}
			paperRevision = pgtype.Int4{Int32: req.BankPaperRevision, Valid: true}
		}
	} else if req.TimeLimitS != nil && *req.TimeLimitS > 0 {
		timeLimit = pgtype.Int4{Int32: *req.TimeLimitS, Valid: true}
	}
	if utf8.RuneCountInString(title) > 100 {
		title = string([]rune(title)[:100])
	}
	set, err := q.InsertBankPracticeSet(ctx, sqlcdb.InsertBankPracticeSetParams{
		UserID: uid, Title: pgtype.Text{String: title, Valid: true},
		SubjectID:  pgtype.Int2{Int16: int16(snap.SubjectId), Valid: snap.SubjectId > 0},
		TotalCount: int16(len(parts)), TimeLimitS: timeLimit,
		BankPaperID: paperID, BankPaperRevision: paperRevision,
		BankRequestID: pgtype.UUID{Bytes: requestID, Valid: true}, BankRequestPayload: payload,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "insert bank set: %v", err)
	}
	for i, part := range parts {
		meta, err := json.Marshal(part.meta)
		if err != nil || len(meta) > 8192 {
			return nil, status.Error(codes.InvalidArgument, "PROBLEM_TAG_INVALID")
		}
		body, err := json.Marshal(part.content)
		if err != nil {
			return nil, status.Errorf(codes.Internal, "encode bank part: %v", err)
		}
		problemID, err := q.InsertBankProblem(ctx, sqlcdb.InsertBankProblemParams{
			UserID: uid, Content: body,
			SubjectID:     pgtype.Int2{Int16: int16(snap.SubjectId), Valid: snap.SubjectId > 0},
			BankContentID: pgtype.UUID{Bytes: part.contentID, Valid: true},
			BankRevision:  pgtype.Int4{Int32: part.revision, Valid: true},
			BankMeta:      meta,
		})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "insert bank problem: %v", err)
		}
		if err := q.InsertBankPracticeItem(ctx, sqlcdb.InsertBankPracticeItemParams{
			SetID: set.ID, ProblemID: problemID, Seq: int16(i + 1),
			MaxScore:  pgtype.Float4{Float32: float32(part.content.MaxScore), Valid: true},
			PartLabel: pgtype.Text{String: part.content.PartLabel, Valid: part.content.PartLabel != ""},
			GroupSeq:  pgtype.Int2{Int16: part.group, Valid: true},
		}); err != nil {
			return nil, status.Errorf(codes.Internal, "insert bank item: %v", err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	return &practicev1.CreatePracticeSetResponse{SetId: set.ID.String(), Status: practicev1.PracticeSetStatus_READY}, nil
}

func existingBankPracticeSet(existing sqlcdb.PracticeSet, payload []byte) (*practicev1.CreatePracticeSetResponse, error) {
	if bankPayloadSame(existing.BankRequestPayload, payload) {
		return &practicev1.CreatePracticeSetResponse{SetId: existing.ID.String(), Status: statusToProto(existing.Status)}, nil
	}
	return nil, status.Error(codes.AlreadyExists, "BANK_REQUEST_CONFLICT")
}

type bankPart struct {
	contentID uuid.UUID
	revision  int32
	group     int16
	content   bankPartContent
	meta      map[string]any
}

type bankPartContent struct {
	StemText        string           `json:"stem_text"`
	StemLatex       string           `json:"stem_latex"`
	Images          []string         `json:"images,omitempty"`
	CodeBlocks      []map[string]any `json:"code_blocks,omitempty"`
	AnswerType      string           `json:"answer_type"`
	PartPromptText  string           `json:"part_prompt_text,omitempty"`
	PartPromptLatex string           `json:"part_prompt_latex,omitempty"`
	PartLabel       string           `json:"part_label,omitempty"`
	Options         []map[string]any `json:"options,omitempty"`
	Answer          string           `json:"answer,omitempty"`
	Analysis        string           `json:"analysis,omitempty"`
	Rubric          []map[string]any `json:"rubric,omitempty"`
	MaxScore        float64          `json:"-"`
}

func bankRequest(req *practicev1.CreatePracticeSetRequest) (uuid.UUID, []byte, *knowledgev1.GetContentSnapshotRequest, error) {
	requestID, err := uuid.Parse(req.GetBankRequestId())
	if err != nil {
		return uuid.Nil, nil, nil, status.Error(codes.InvalidArgument, "bank_request_id required")
	}
	paper := req.GetBankPaperId() != ""
	problems := len(req.GetBankProblems()) > 0
	if paper == problems || len(req.GetBankProblems()) > 30 {
		return uuid.Nil, nil, nil, status.Error(codes.InvalidArgument, "bank paper and problems are mutually exclusive")
	}
	snap := &knowledgev1.GetContentSnapshotRequest{}
	body := map[string]any{}
	if paper {
		if _, err := uuid.Parse(req.BankPaperId); err != nil || req.BankPaperRevision < 1 {
			return uuid.Nil, nil, nil, status.Error(codes.InvalidArgument, "bank paper id and revision required")
		}
		snap.PaperId, snap.PaperRevision = req.BankPaperId, req.BankPaperRevision
		body["paper_id"] = req.BankPaperId
		body["paper_revision"] = req.BankPaperRevision
	} else {
		refs := make([]map[string]any, 0, len(req.BankProblems))
		for _, item := range req.BankProblems {
			if _, err := uuid.Parse(item.GetContentId()); err != nil || item.GetRevision() < 1 {
				return uuid.Nil, nil, nil, status.Error(codes.InvalidArgument, "bank problem id and revision required")
			}
			snap.Problems = append(snap.Problems, &knowledgev1.ContentItemRef{ContentId: item.ContentId, Revision: item.Revision})
			refs = append(refs, map[string]any{"content_id": item.ContentId, "revision": item.Revision})
		}
		body["problems"] = refs
	}
	payload, err := json.Marshal(body)
	if err != nil || len(payload) > 8192 {
		return uuid.Nil, nil, nil, status.Error(codes.InvalidArgument, "bank request too large")
	}
	return requestID, payload, snap, nil
}

func bankPayloadSame(stored, want []byte) bool {
	var left, right any
	if json.Unmarshal(stored, &left) != nil || json.Unmarshal(want, &right) != nil {
		return bytes.Equal(stored, want)
	}
	a, _ := json.Marshal(left)
	b, _ := json.Marshal(right)
	return bytes.Equal(a, b)
}

func bankParts(snap *knowledgev1.GetContentSnapshotResponse) ([]bankPart, error) {
	if snap == nil || len(snap.Problems) == 0 {
		return nil, status.Error(codes.FailedPrecondition, "BANK_CONTENT_UNAVAILABLE")
	}
	var parts []bankPart
	for group, problem := range snap.Problems {
		id, err := uuid.Parse(problem.GetContentId())
		if err != nil || len(problem.GetBody()) == 0 {
			return nil, status.Error(codes.FailedPrecondition, "BANK_CONTENT_UNAVAILABLE")
		}
		var body struct {
			Stem       struct{ Text, Latex string } `json:"stem"`
			CodeBlocks []map[string]any             `json:"code_blocks"`
			Images     []string                     `json:"images"`
			Parts      []struct {
				Label      string                       `json:"label"`
				Prompt     struct{ Text, Latex string } `json:"prompt"`
				AnswerType string                       `json:"answer_type"`
				Options    []string                     `json:"options"`
				Answer     string                       `json:"answer"`
				Solution   string                       `json:"solution"`
				MaxScore   float64                      `json:"max_score"`
				Rubric     []map[string]any             `json:"rubric"`
			} `json:"parts"`
			Provenance struct {
				Year          int    `json:"year"`
				Round         string `json:"round"`
				ProblemNumber string `json:"problem_number"`
				SourceTitle   string `json:"source_title"`
			} `json:"provenance"`
		}
		if json.Unmarshal(problem.Body, &body) != nil || len(body.Parts) == 0 {
			return nil, status.Error(codes.FailedPrecondition, "BANK_CONTENT_UNAVAILABLE")
		}
		for _, part := range body.Parts {
			provenance := competition.MistakeProvenance{
				BankContentID: id.String(), BankRevision: int(problem.Revision), PartLabel: part.Label,
				Year: body.Provenance.Year, Round: body.Provenance.Round,
				ProblemNumber: body.Provenance.ProblemNumber, SourceTitle: body.Provenance.SourceTitle,
			}
			for _, code := range problem.TagCodes {
				if strings.HasPrefix(code, competition.FacetContest+".") {
					provenance.ContestCode = code
					break
				}
			}
			provenanceJSON, err := json.Marshal(provenance)
			if err != nil {
				return nil, status.Error(codes.Internal, "encode bank provenance")
			}
			meta := map[string]any{"tag_codes": problem.TagCodes, "kp_ids": problem.KpIds, "provenance": json.RawMessage(provenanceJSON)}
			options := make([]map[string]any, 0, len(part.Options))
			for _, option := range part.Options {
				options = append(options, map[string]any{"key": option, "text": option})
			}
			parts = append(parts, bankPart{
				contentID: id, revision: problem.Revision, group: int16(group + 1),
				meta: meta,
				content: bankPartContent{
					StemText: body.Stem.Text, StemLatex: body.Stem.Latex, Images: body.Images, CodeBlocks: body.CodeBlocks,
					AnswerType: part.AnswerType, PartPromptText: part.Prompt.Text, PartPromptLatex: part.Prompt.Latex,
					PartLabel: part.Label, Options: options, Answer: part.Answer, Analysis: part.Solution,
					Rubric: part.Rubric, MaxScore: part.MaxScore,
				},
			})
		}
	}
	if len(parts) == 0 || len(parts) > 360 {
		return nil, status.Error(codes.InvalidArgument, "PROBLEM_PARTS_REQUIRED")
	}
	return parts, nil
}

func (s *PracticeServer) DescribeBankPaper(ctx context.Context, req *practicev1.DescribeBankPaperRequest) (*practicev1.DescribeBankPaperResponse, error) {
	if err := requireCallerService(ctx, "org-svc"); err != nil {
		return nil, err
	}
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if s.snapshots == nil {
		return nil, status.Error(codes.Unavailable, "content snapshot unavailable")
	}
	if _, err := uuid.Parse(req.GetPaperId()); err != nil || req.GetRevision() < 1 {
		return nil, status.Error(codes.InvalidArgument, "paper_id and revision required")
	}
	snap, err := s.snapshots.GetContentSnapshot(ctx, uid, &knowledgev1.GetContentSnapshotRequest{
		PaperId: req.PaperId, PaperRevision: req.Revision, MetadataOnly: true,
	})
	if err != nil {
		return nil, err
	}
	if snap.GetPaper() == nil {
		return nil, status.Error(codes.FailedPrecondition, "BANK_CONTENT_UNAVAILABLE")
	}
	count := 0
	for _, section := range snap.Paper.Sections {
		count += len(section.Items)
	}
	return &practicev1.DescribeBankPaperResponse{
		Title: snap.Paper.Title, SubjectId: snap.SubjectId, TotalScore: snap.Paper.TotalScore, ItemCount: int32(count),
		DurationSeconds: snap.Paper.DurationMinutes * 60,
	}, nil
}

func (s *PracticeServer) ReviewAttempt(ctx context.Context, req *practicev1.ReviewAttemptRequest) (*practicev1.ReviewAttemptResponse, error) {
	if err := requireCallerService(ctx, "org-svc"); err != nil {
		return nil, err
	}
	reviewer, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	student, err := uuid.Parse(req.GetStudentId())
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "student_id required")
	}
	setID, err := uuid.Parse(req.GetSetId())
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "set_id required")
	}
	attemptID, err := uuid.Parse(req.GetAttemptId())
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "attempt_id required")
	}
	if req.ScoreRatio < 0 || req.ScoreRatio > 1 || utf8.RuneCountInString(req.Comment) > 2000 || req.ExpectedVersion < 0 {
		return nil, status.Error(codes.InvalidArgument, "score_ratio, comment, or expected_version invalid")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	row, err := q.GetAttemptForReview(ctx, attemptID)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && (row.UserID != student || row.SetID != setID)) {
		return nil, status.Error(codes.NotFound, "attempt not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "load attempt: %v", err)
	}
	if _, err := q.GetPracticeSetForUpdate(ctx, sqlcdb.GetPracticeSetForUpdateParams{ID: setID, UserID: student}); err != nil {
		return nil, status.Errorf(codes.Internal, "lock reviewed set: %v", err)
	}
	var saved sqlcdb.InsertAttemptReviewRow
	if req.ExpectedVersion == 0 {
		saved, err = q.InsertAttemptReview(ctx, sqlcdb.InsertAttemptReviewParams{
			AttemptID: attemptID, ReviewerID: reviewer, ScoreRatio: req.ScoreRatio, Comment: req.Comment,
		})
		if err != nil {
			var pgErr *pgconn.PgError
			if errors.As(err, &pgErr) && pgErr.Code == "23505" {
				return nil, status.Error(codes.Aborted, "ATTEMPT_REVIEW_CONFLICT")
			}
			return nil, status.Errorf(codes.Internal, "insert review: %v", err)
		}
	} else {
		updated, uerr := q.UpdateAttemptReview(ctx, sqlcdb.UpdateAttemptReviewParams{
			AttemptID: attemptID, ReviewerID: reviewer, ScoreRatio: req.ScoreRatio, Comment: req.Comment, Version: req.ExpectedVersion,
		})
		if errors.Is(uerr, pgx.ErrNoRows) {
			return nil, status.Error(codes.Aborted, "ATTEMPT_REVIEW_CONFLICT")
		}
		if uerr != nil {
			return nil, status.Errorf(codes.Internal, "update review: %v", uerr)
		}
		saved = sqlcdb.InsertAttemptReviewRow(updated)
	}
	if err := q.ApplyAttemptReview(ctx, sqlcdb.ApplyAttemptReviewParams{
		ID:             attemptID,
		IsCorrect:      pgtype.Bool{Bool: req.ScoreRatio >= 0.999, Valid: true},
		GradingComment: pgtype.Text{String: req.Comment, Valid: req.Comment != ""},
		ScoreRatio:     pgtype.Float8{Float64: req.ScoreRatio, Valid: true},
	}); err != nil {
		return nil, status.Errorf(codes.Internal, "apply review: %v", err)
	}
	pending, err := q.CountSetPendingAttempts(ctx, setID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "count pending after review: %v", err)
	}
	counts, err := q.CountSetAttemptsGraded(ctx, sqlcdb.CountSetAttemptsGradedParams{SetID: setID, UserID: student})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "rescore: %v", err)
	}
	score := percentScore(counts.Earned, counts.Weight)
	if pending == 0 {
		if err := q.FinishPracticeSet(ctx, sqlcdb.FinishPracticeSetParams{ID: setID, Score: score}); err != nil {
			return nil, status.Errorf(codes.Internal, "finish reviewed set: %v", err)
		}
	}
	if err := q.RescoreFinishedSet(ctx, sqlcdb.RescoreFinishedSetParams{ID: setID, Score: score}); err != nil {
		return nil, status.Errorf(codes.Internal, "rescore set: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit review: %v", err)
	}
	return &practicev1.ReviewAttemptResponse{Review: &practicev1.AttemptReview{
		AttemptId: saved.AttemptID.String(), ReviewerId: saved.ReviewerID.String(),
		ScoreRatio: saved.ScoreRatio, Comment: saved.Comment, Version: saved.Version,
	}}, nil
}

func requireCallerService(ctx context.Context, service string) error {
	claims, ok := auth.ClaimsFromContext(ctx)
	if !ok || claims.Type != auth.TokenInternal || claims.Service != service {
		return status.Error(codes.PermissionDenied, "internal caller "+service+" required")
	}
	return nil
}

func percentScore(earned, weight float64) pgtype.Float4 {
	if weight <= 0 {
		return pgtype.Float4{}
	}
	return pgtype.Float4{Float32: float32(earned / weight * 100), Valid: true}
}

func (s *PracticeServer) convertBankItem(ctx context.Context, uid uuid.UUID, itemID uuid.UUID, problem sqlcdb.ListSetProblemsForMistakeRow) (*practicev1.ConvertItemToMistakeResponse, error) {
	var subject pgtype.Int2
	var meta []byte
	if err := s.pool.QueryRow(ctx, `SELECT subject_id, bank_meta FROM generated_problems WHERE id=$1 AND user_id=$2`, problem.ID, uid).Scan(&subject, &meta); err != nil {
		return nil, status.Error(codes.NotFound, "practice item not found")
	}
	var stored struct {
		TagCodes   []string        `json:"tag_codes"`
		KpIDs      []int64         `json:"kp_ids"`
		Provenance json.RawMessage `json:"provenance"`
	}
	_ = json.Unmarshal(meta, &stored)
	mistakeID := BankMistakeID(itemID)
	req := &mistakev1.CreateMistakeRequest{
		Id: mistakeID.String(), SubjectId: int32(subject.Int16), Source: "BANK",
		Content: flattenBankContent(problem.Content), KpIds: stored.KpIDs,
		CompetitionTagCodes: stored.TagCodes,
	}
	if len(stored.Provenance) > 0 {
		req.Provenance = provenanceStruct(stored.Provenance)
	}
	mk, err := s.mistake.CreateMistake(ctx, req)
	if err != nil && status.Code(err) != codes.AlreadyExists {
		return nil, status.Errorf(codes.Internal, "create mistake: %v", err)
	}
	if mk != nil && mk.Id != "" {
		mistakeID, _ = uuid.Parse(mk.Id)
	}
	return &practicev1.ConvertItemToMistakeResponse{MistakeId: mistakeID.String()}, nil
}

func provenanceStruct(raw json.RawMessage) *structpb.Struct {
	var fields map[string]any
	if json.Unmarshal(raw, &fields) != nil {
		return nil
	}
	st, err := structpb.NewStruct(fields)
	if err != nil {
		return nil
	}
	return st
}

func flattenBankContent(raw []byte) *commonv1.ProblemContent {
	pc := sanitizeContent(raw, true)
	if pc == nil {
		return &commonv1.ProblemContent{}
	}
	var extra []string
	if pc.PartPromptText != "" {
		extra = append(extra, pc.PartPromptText)
	}
	for _, block := range pc.CodeBlocks {
		if block.GetSource() != "" {
			extra = append(extra, block.Source)
		}
	}
	if len(extra) > 0 {
		pc.StemText = strings.TrimSpace(pc.StemText + "\n" + strings.Join(extra, "\n"))
	}
	return pc
}

func uuidText(id pgtype.UUID) string {
	if !id.Valid {
		return ""
	}
	return uuid.UUID(id.Bytes).String()
}

func itemWeight(score pgtype.Float4) float64 {
	if !score.Valid {
		return 1
	}
	if score.Float32 < 0 {
		return 0
	}
	return float64(score.Float32)
}

func storedMax(score pgtype.Float4) float64 {
	if !score.Valid {
		return 0
	}
	return float64(score.Float32)
}
