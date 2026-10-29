package server

import (
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

const maxSearchRunes = 50

func invalidArg(format string, a ...any) error {
	return status.Errorf(codes.InvalidArgument, "VALIDATION_FAILED: "+format, a...)
}

// normalizeSearchQuery 去首尾空白并校验：≤50 字符（按 rune）、合法 UTF-8、无控制字符
// （NUL 等会让 Postgres 报错，需在入口挡掉）。通配符转义由 escapeILike 负责。
func normalizeSearchQuery(raw string) (string, error) {
	q := strings.TrimSpace(raw)
	if !utf8.ValidString(q) {
		return "", invalidArg("q 不是合法 UTF-8")
	}
	if utf8.RuneCountInString(q) > maxSearchRunes {
		return "", invalidArg("q 最长 %d 个字符", maxSearchRunes)
	}
	for _, r := range q {
		if unicode.IsControl(r) {
			return "", invalidArg("q 不得包含控制字符")
		}
	}
	return q, nil
}

// parseTagFilter 合并旧的单值 tag_id 与 tag_ids，去重；返回非 nil 切片
// （nil 经 pgx 会变 NULL，使 cardinality 判断失效）。
func parseTagFilter(single string, many []string) ([]uuid.UUID, error) {
	out := []uuid.UUID{}
	seen := map[uuid.UUID]struct{}{}
	add := func(s string) error {
		id, err := uuid.Parse(s)
		if err != nil {
			return invalidArg("invalid tag_id: %q", s)
		}
		if _, ok := seen[id]; !ok {
			seen[id] = struct{}{}
			out = append(out, id)
		}
		return nil
	}
	if single != "" {
		if err := add(single); err != nil {
			return nil, err
		}
	}
	for _, s := range many {
		if err := add(s); err != nil {
			return nil, err
		}
	}
	if len(out) > maxTagsPerMistake {
		return nil, invalidArg("tag_ids 最多 %d 个", maxTagsPerMistake)
	}
	return out, nil
}

func distinctTagCount(ids []uuid.UUID) int {
	seen := make(map[uuid.UUID]struct{}, len(ids))
	for _, id := range ids {
		seen[id] = struct{}{}
	}
	return len(seen)
}
