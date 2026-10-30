package server

import (
	"context"
	"encoding/json"
	"net/http"
	"time"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func (s *Server) sessionMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Legacy RPC authentication also accepts raw JWTs, so check every supplied credential.
		if !s.sessionChecks || authTierPaths[r.URL.Path] || r.Header.Get("Authorization") == "" {
			next.ServeHTTP(w, r)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		if s.up == nil || s.up.User == nil {
			writeRPCError(w, r, status.Error(codes.Unavailable, "session verification unavailable"))
			return
		}
		ctx, cancel := context.WithTimeout(upstream.Context(r), 10*time.Second)
		defer cancel()
		result, err := s.up.User.Family(ctx, &userv1.FamilyRequest{Operation: "session.check", Payload: []byte("{}")})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		var valid struct {
			Valid bool `json:"valid"`
		}
		if result == nil || json.Unmarshal(result.Payload, &valid) != nil || !valid.Valid {
			writeRPCError(w, r, status.Error(codes.Unavailable, "session verification failed"))
			return
		}
		next.ServeHTTP(w, r)
	})
}
