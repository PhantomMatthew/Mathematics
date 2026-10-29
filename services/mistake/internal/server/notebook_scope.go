package server

import (
	"context"
	"encoding/json"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// notebookScopeMistakeIDs shares notebook.items' exact membership predicate.
// The caller owns the transaction; use a repeatable-read transaction for a
// consistent subsequent study-candidate query. Manual notebooks are supported too.
// It returns all matching IDs or an error, never a silently truncated scope.
func notebookScopeMistakeIDs(ctx context.Context, tx pgx.Tx, uid uuid.UUID, notebookID string) ([]string, error) {
	if _, err := notebookUUID(notebookID); err != nil {
		return nil, err
	}
	var kind string
	var raw []byte
	if err := tx.QueryRow(ctx, `SELECT n.kind,n.filters FROM notebooks n JOIN users u ON u.id=n.user_id
		WHERE n.id=$1 AND n.user_id=$2 AND n.deleted_at IS NULL AND u.deleted_at IS NULL`,
		notebookID, uid).Scan(&kind, &raw); err != nil {
		return nil, notebookDBError(err)
	}
	var filters notebookFilters
	if err := notebookDecode(raw, &filters); err != nil {
		return nil, err
	}
	const maxScope = 10000
	rows, err := notebookItemRows(ctx, tx, uid, notebookQuery{ID: notebookID, Limit: maxScope}, kind, filters, true)
	if err != nil {
		return nil, notebookDBError(err)
	}
	if len(rows) > maxScope {
		return nil, status.Error(codes.ResourceExhausted, "NOTEBOOK_SCOPE_TOO_LARGE: at most 10000 matching mistakes")
	}
	ids := make([]string, 0, len(rows))
	for _, raw := range rows {
		var row struct {
			ID string `json:"id"`
		}
		if err := json.Unmarshal(raw, &row); err != nil {
			return nil, status.Error(codes.Internal, "invalid notebook scope row")
		}
		ids = append(ids, row.ID)
	}
	return ids, nil
}
