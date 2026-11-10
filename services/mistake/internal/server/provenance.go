package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"log"
	"strings"

	"github.com/google/uuid"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/types/known/structpb"

	"github.com/phantommatthew/mathematics/pkg/competition"
	"github.com/phantommatthew/mathematics/services/mistake/internal/repo/sqlcdb"
)

// provenanceUpdate 区分同步 payload 里出处字段的三种语义。
// 键不出现时不修改；显式 null 清空；对象先校验再写成规范 JSON。
func provenanceUpdate(raw json.RawMessage) (set bool, value []byte, err error) {
	if len(bytes.TrimSpace(raw)) == 0 {
		return false, nil, nil
	}
	if bytes.Equal(bytes.TrimSpace(raw), []byte("null")) {
		return true, nil, nil
	}
	decoded, err := competition.DecodeMistakeProvenance(raw)
	if err != nil {
		return false, nil, err
	}
	canonical, err := json.Marshal(decoded)
	if err != nil {
		return false, nil, err
	}
	return true, canonical, nil
}

func createMistakeProvenance(st *structpb.Struct) ([]byte, error) {
	if st == nil {
		return nil, nil
	}
	raw, err := protojson.Marshal(st)
	if err != nil {
		return nil, err
	}
	_, canonical, err := provenanceUpdate(raw)
	if err != nil {
		return nil, err
	}
	if len(canonical) == 0 {
		return nil, fmt.Errorf("invalid provenance")
	}
	return canonical, nil
}

// attachCompetitionTags 把词表 code 解析成未删除的系统标签并挂到错题上。
// 尚未镜像到的 code 跳过并记日志，不让整次创建失败。
func attachCompetitionTags(ctx context.Context, q *sqlcdb.Queries, mistakeID uuid.UUID, codes []string) ([]uuid.UUID, error) {
	if len(codes) == 0 {
		return nil, nil
	}
	rows, err := q.ListSystemTagsByVocabCodes(ctx, codes)
	if err != nil {
		return nil, err
	}
	byCode := make(map[string]uuid.UUID, len(rows))
	for _, row := range rows {
		if row.VocabCode.Valid {
			byCode[row.VocabCode.String] = row.ID
		}
	}
	var missing []string
	seen := map[uuid.UUID]struct{}{}
	var ids []uuid.UUID
	for _, code := range codes {
		id, ok := byCode[code]
		if !ok {
			missing = append(missing, code)
			continue
		}
		if _, dup := seen[id]; dup {
			continue
		}
		seen[id] = struct{}{}
		ids = append(ids, id)
	}
	if len(missing) > 0 {
		log.Printf("competition tag codes not mirrored, skipped: %s", strings.Join(missing, ","))
	}
	if len(ids) == 0 {
		return nil, nil
	}
	if err := q.AttachMistakeTags(ctx, sqlcdb.AttachMistakeTagsParams{MistakeID: mistakeID, TagIds: ids}); err != nil {
		return nil, err
	}
	return ids, nil
}
