package content

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// Handle runs one content operation inside a transaction and returns the JSON response.
func Handle(ctx context.Context, pool *pgxpool.Pool, uid uuid.UUID, op string, payload []byte) ([]byte, error) {
	tx, err := pool.Begin(ctx)
	if err != nil {
		return nil, status.Error(codes.Unavailable, "content storage unavailable")
	}
	defer tx.Rollback(ctx)
	var active bool
	if err := tx.QueryRow(ctx, "SELECT true FROM users WHERE id=$1 AND deleted_at IS NULL FOR SHARE", uid).Scan(&active); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Error(codes.PermissionDenied, "CONTENT_ACCOUNT_INACTIVE")
		}
		return nil, status.Error(codes.Internal, "read content account")
	}
	reviewer := false
	for _, id := range strings.Split(os.Getenv("KNOWLEDGE_CONTENT_REVIEWER_IDS"), ",") {
		if strings.TrimSpace(id) == uid.String() {
			reviewer = true
		}
	}
	c := &contentSession{ctx: ctx, tx: tx, uid: uid, reviewer: reviewer}
	var result any
	switch op {
	case "content.coverage":
		result, err = c.coverage(payload)
	case "content.issue.create", "content.issue.list", "content.issue.update":
		result, err = c.issues(op, payload)
	default:
		result, err = c.document(op, payload)
	}
	if err != nil {
		if _, ok := status.FromError(err); ok {
			return nil, err
		}
		return nil, status.Error(codes.Internal, "content storage failure")
	}
	raw, err := json.Marshal(result)
	if err != nil {
		return nil, status.Error(codes.Internal, "encode content response")
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Error(codes.Unavailable, "content commit unconfirmed; retry the same request")
	}
	return raw, nil
}
