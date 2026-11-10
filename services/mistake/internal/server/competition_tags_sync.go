package server

import (
	"context"
	"fmt"
	"log"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/competition"
	"github.com/phantommatthew/mathematics/services/mistake/internal/repo/sqlcdb"
)

const (
	// competitionTagSyncLock 是镜像轮次的会话级咨询锁。必须在同一条连接上获取和释放。
	competitionTagSyncLock int64 = 928374052
	competitionTagPage     int32 = 200
	competitionTagMaxPages       = 1000
)

// competitionSystemTagNamespace 让同一词表 code 在每次镜像时落到同一个系统标签 id。
var competitionSystemTagNamespace = uuid.MustParse("c0a1b2d3-4e5f-4a6b-8c7d-9e0f1a2b3c4d")

type competitionTagMirror interface {
	MirrorCompetitionTags(ctx context.Context, after time.Time, afterID, limit int32) (*knowledgev1.MirrorCompetitionTagsResponse, error)
}

func (s *MistakeServer) WithCompetitionTags(mirror competitionTagMirror) *MistakeServer {
	s.tagMirror = mirror
	return s
}

func CompetitionSystemTagID(code string) uuid.UUID {
	return uuid.NewSHA1(competitionSystemTagNamespace, []byte(code))
}

// competitionTagRetired 只把已弃用或已禁用的词表项做成墓碑。hidden 仍然是有效标签。
func competitionTagRetired(tag *knowledgev1.CompetitionTag) bool {
	return tag != nil && (tag.Deprecated || tag.Visibility == "disabled")
}

// mirroredTagWrite 把一条词表记录变成系统标签写入参数。retired 为真时调用方再软删除。
func mirroredTagWrite(tag *knowledgev1.CompetitionTag) (sqlcdb.UpsertCompetitionSystemTagParams, bool, error) {
	if tag == nil || !competition.ValidTagCode(tag.Code, tag.Facet) {
		return sqlcdb.UpsertCompetitionSystemTagParams{}, false, fmt.Errorf("invalid competition tag")
	}
	if tag.SubjectId <= 0 || tag.SubjectId > 32767 {
		return sqlcdb.UpsertCompetitionSystemTagParams{}, false, fmt.Errorf("invalid competition tag subject")
	}
	typ := competition.TagType(tag.Facet, int16(tag.SubjectId))
	if typ == "" || len(typ) > 20 {
		return sqlcdb.UpsertCompetitionSystemTagParams{}, false, fmt.Errorf("invalid competition tag type")
	}
	name := tag.Name
	if name == "" || utf8.RuneCountInString(name) > 30 {
		return sqlcdb.UpsertCompetitionSystemTagParams{}, false, fmt.Errorf("invalid competition tag name")
	}
	retired := competitionTagRetired(tag)
	return sqlcdb.UpsertCompetitionSystemTagParams{
		ID:           CompetitionSystemTagID(tag.Code),
		Name:         name,
		Type:         typ,
		SortOrder:    tag.SortOrder,
		VocabCode:    pgtype.Text{String: tag.Code, Valid: true},
		Stages:       tag.Stages,
		ClearDeleted: !retired,
	}, retired, nil
}

func (s *MistakeServer) RunCompetitionTagSync(ctx context.Context, interval time.Duration) {
	if s == nil || s.pool == nil || s.tagMirror == nil {
		return
	}
	if interval <= 0 {
		interval = 10 * time.Minute
	}
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		if err := s.syncCompetitionTagsOnce(ctx); err != nil && ctx.Err() == nil {
			log.Printf("competition tag sync: %v", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func (s *MistakeServer) syncCompetitionTagsOnce(ctx context.Context) error {
	if s == nil || s.pool == nil || s.tagMirror == nil {
		return nil
	}
	conn, err := s.pool.Acquire(ctx)
	if err != nil {
		return err
	}
	defer conn.Release()
	var locked bool
	if err := conn.QueryRow(ctx, `SELECT pg_try_advisory_lock($1)`, competitionTagSyncLock).Scan(&locked); err != nil {
		return err
	}
	if !locked {
		return nil
	}
	defer func() {
		unlockCtx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		_, _ = conn.Exec(unlockCtx, `SELECT pg_advisory_unlock($1)`, competitionTagSyncLock)
	}()

	q := sqlcdb.New(conn)
	for page := 0; page < competitionTagMaxPages; page++ {
		state, err := q.GetCompetitionTagSyncState(ctx)
		if err != nil {
			return err
		}
		var after time.Time
		if state.LastUpdatedAt.Valid {
			after = state.LastUpdatedAt.Time
		}
		resp, err := s.tagMirror.MirrorCompetitionTags(ctx, after, state.LastID, competitionTagPage)
		if err != nil {
			return err
		}
		if resp == nil || len(resp.Tags) == 0 {
			return nil
		}
		tx, err := conn.Begin(ctx)
		if err != nil {
			return err
		}
		tq := sqlcdb.New(tx)
		for _, tag := range resp.Tags {
			if err := applyMirroredTag(ctx, tq, tag); err != nil {
				_ = tx.Rollback(ctx)
				return err
			}
		}
		last := resp.Tags[len(resp.Tags)-1]
		updatedAt, err := mirrorCheckpoint(last)
		if err != nil {
			_ = tx.Rollback(ctx)
			return err
		}
		if err := tq.AdvanceCompetitionTagSyncState(ctx, sqlcdb.AdvanceCompetitionTagSyncStateParams{
			LastUpdatedAt: pgtype.Timestamptz{Time: updatedAt, Valid: true},
			LastID:        last.Id,
		}); err != nil {
			_ = tx.Rollback(ctx)
			return err
		}
		if err := tx.Commit(ctx); err != nil {
			return err
		}
		if !resp.HasMore {
			return nil
		}
	}
	return fmt.Errorf("competition tag sync exceeded %d pages", competitionTagMaxPages)
}

func applyMirroredTag(ctx context.Context, q *sqlcdb.Queries, tag *knowledgev1.CompetitionTag) error {
	params, retired, err := mirroredTagWrite(tag)
	if err != nil {
		return err
	}
	if _, err := q.UpsertCompetitionSystemTag(ctx, params); err != nil {
		return err
	}
	if retired {
		return q.SoftDeleteCompetitionSystemTag(ctx, params.ID)
	}
	return nil
}

func mirrorCheckpoint(tag *knowledgev1.CompetitionTag) (time.Time, error) {
	if tag == nil || tag.UpdatedAt == nil {
		return time.Time{}, fmt.Errorf("competition tag missing updated_at")
	}
	if err := tag.UpdatedAt.CheckValid(); err != nil {
		return time.Time{}, fmt.Errorf("competition tag updated_at: %w", err)
	}
	return tag.UpdatedAt.AsTime(), nil
}
