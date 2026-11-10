package server

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"path"
	"strconv"
	"strings"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func (s *Server) registerCompetitionRoutes() {
	s.mux.HandleFunc("GET /competition/tracks", s.handleListCompetitionTracks)
	s.mux.HandleFunc("PUT /competition/tracks/{id}/enrollment", s.handleSetCompetitionEnrollment)
	s.mux.HandleFunc("GET /competition/tracks/{id}/tree", s.handleCompetitionTree)
	s.mux.HandleFunc("GET /competition/tags", s.handleListCompetitionTags)
	s.mux.HandleFunc("POST /knowledge/content/images/copy", s.handleContentImageCopy)
	s.mux.HandleFunc("GET /knowledge/content/images", s.handleContentImageGet)
}

func (s *Server) handleListCompetitionTracks(w http.ResponseWriter, r *http.Request) {
	subjectID, ok := queryInt32(w, r, "subject_id", 0)
	if !ok {
		return
	}
	resp, err := s.up.Knowledge.ListCompetitionTracks(upstream.Context(r), &knowledgev1.ListCompetitionTracksRequest{SubjectId: subjectID})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	tracks := make([]restCompetitionTrack, 0, len(resp.Tracks))
	for _, track := range resp.Tracks {
		tracks = append(tracks, restTrack(track))
	}
	writeJSON(w, http.StatusOK, map[string]any{"tracks": tracks, "access": resp.GetAccess()})
}

func restTrack(track *knowledgev1.CompetitionTrack) restCompetitionTrack {
	levels := make([]restCompetitionLevel, 0, len(track.GetLevels()))
	for _, level := range track.GetLevels() {
		levels = append(levels, restCompetitionLevel{Code: level.Code, Name: level.Name, SortOrder: level.SortOrder, Stages: level.Stages})
	}
	return restCompetitionTrack{ID: track.Id, SubjectID: track.SubjectId, Code: track.Code, Name: track.Name, Levels: levels, SortOrder: track.SortOrder, Version: track.Version, ReviewStatus: track.ReviewStatus, Joined: track.Joined}
}

type restCompetitionLevel struct {
	Code      string   `json:"code"`
	Name      string   `json:"name"`
	SortOrder int32    `json:"sort_order"`
	Stages    []string `json:"stages"`
}

type restCompetitionTrack struct {
	ID           int32                  `json:"id"`
	SubjectID    int32                  `json:"subject_id"`
	Code         string                 `json:"code"`
	Name         string                 `json:"name"`
	Levels       []restCompetitionLevel `json:"levels"`
	SortOrder    int32                  `json:"sort_order"`
	Version      string                 `json:"version"`
	ReviewStatus string                 `json:"review_status"`
	Joined       bool                   `json:"joined"`
}

func (s *Server) handleSetCompetitionEnrollment(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.Atoi(r.PathValue("id"))
	if err != nil || id < 1 {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "invalid track id")
		return
	}
	var body struct {
		Joined bool `json:"joined"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	resp, err := s.up.Knowledge.SetCompetitionEnrollment(upstream.Context(r), &knowledgev1.SetCompetitionEnrollmentRequest{TrackId: int32(id), Joined: body.Joined})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"track": restTrack(resp.Track)})
}

func (s *Server) handleCompetitionTree(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.Atoi(r.PathValue("id"))
	if err != nil || id < 1 {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "invalid track id")
		return
	}
	resp, err := s.up.Knowledge.GetCompetitionTree(upstream.Context(r), &knowledgev1.GetCompetitionTreeRequest{TrackId: int32(id)})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	nodes := make([]map[string]any, 0, len(resp.Nodes))
	for _, node := range resp.Nodes {
		item := map[string]any{"id": node.Id, "code": node.Code, "subject_id": node.SubjectId, "track_id": node.TrackId, "name": node.Name, "level": node.Level, "sort_order": node.SortOrder, "competition_level": node.CompetitionLevel, "summary": node.Summary}
		if node.ParentId != nil {
			item["parent_id"] = node.ParentId
		}
		nodes = append(nodes, item)
	}
	edges := make([]map[string]any, 0, len(resp.Edges))
	for _, edge := range resp.Edges {
		edges = append(edges, map[string]any{"id": edge.Id, "from_kp": edge.FromKp, "to_kp": edge.ToKp, "type": edge.Type, "weight": edge.Weight, "from_name": edge.FromName, "to_name": edge.ToName, "crosses_curriculum": edge.CrossesCurriculum})
	}
	writeJSON(w, http.StatusOK, map[string]any{"track": restTrack(resp.Track), "nodes": nodes, "edges": edges})
}

func (s *Server) handleListCompetitionTags(w http.ResponseWriter, r *http.Request) {
	subjectID, ok := queryInt32(w, r, "subject_id", 0)
	if !ok {
		return
	}
	limit, ok := queryInt32(w, r, "limit", 0)
	if !ok {
		return
	}
	resp, err := s.up.Knowledge.ListCompetitionTags(upstream.Context(r), &knowledgev1.ListCompetitionTagsRequest{
		SubjectId: subjectID, Facet: r.URL.Query().Get("facet"), Cursor: r.URL.Query().Get("cursor"), Limit: limit,
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	tags := make([]map[string]any, 0, len(resp.Tags))
	for _, tag := range resp.Tags {
		tags = append(tags, map[string]any{"id": tag.Id, "code": tag.Code, "facet": tag.Facet, "subject_id": tag.SubjectId, "track_id": tag.TrackId, "name": tag.Name, "organizer": tag.Organizer, "stages": tag.Stages, "whitelist_years": tag.WhitelistYears, "visibility": tag.Visibility, "origin": tag.Origin, "sort_order": tag.SortOrder, "deprecated": tag.Deprecated})
	}
	writeJSON(w, http.StatusOK, map[string]any{"tags": tags, "next_cursor": resp.NextCursor})
}

func (s *Server) handleContentImageCopy(w http.ResponseWriter, r *http.Request) {
	userID, err := s.callerUserID(r)
	if err != nil {
		writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "login required")
		return
	}
	var body struct {
		Key string `json:"key"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if err := uploads.ValidateKey(userID, body.Key); err != nil || strings.HasPrefix(body.Key, "content/") {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "source image must be in the caller's own namespace")
		return
	}
	data, err := s.readOwnImage(r, userID, body.Key)
	if err != nil || len(data) == 0 {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "source image missing")
		return
	}
	sum := sha256.Sum256(data)
	ext := strings.ToLower(path.Ext(body.Key))
	key := "content/" + userID + "/" + hex.EncodeToString(sum[:]) + ext
	if err := s.writeImage(r, userID, key, data); err != nil {
		writeError(w, r, http.StatusBadGateway, "UPSTREAM_ERROR", "store content image")
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"key": key})
}

func (s *Server) handleContentImageGet(w http.ResponseWriter, r *http.Request) {
	if _, err := s.callerUserID(r); err != nil {
		writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "login required")
		return
	}
	key := r.URL.Query().Get("key")
	if key == "" || strings.Contains(key, "..") || strings.HasPrefix(key, "/") {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "key required")
		return
	}
	if s.up == nil || s.up.Knowledge == nil {
		writeRPCError(w, r, status.Error(codes.Unavailable, "content service unavailable"))
		return
	}
	raw, _ := json.Marshal(map[string]string{"key": key})
	response, err := s.up.Knowledge.Content(upstream.Context(r), &knowledgev1.ContentRequest{Operation: "content.image.authorize", Payload: raw})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	var allowed struct {
		Allowed bool `json:"allowed"`
	}
	if json.Unmarshal(response.Payload, &allowed) != nil || !allowed.Allowed {
		writeError(w, r, http.StatusForbidden, "FORBIDDEN", "CONTENT_IMAGE_KEY_INVALID")
		return
	}
	data, err := s.readStoredImage(r, key)
	if err != nil {
		writeError(w, r, http.StatusNotFound, "NOT_FOUND", "对象不存在")
		return
	}
	w.Header().Set("Content-Type", uploads.ContentTypeForKey(key))
	w.Header().Set("Cache-Control", "private")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(data)
}

func (s *Server) readOwnImage(r *http.Request, userID, key string) ([]byte, error) {
	if s.s3 != nil {
		rc, _, _, err := s.s3.Get(r.Context(), key)
		if err != nil {
			return nil, err
		}
		defer rc.Close()
		return io.ReadAll(rc)
	}
	data, _, err := s.uploads.Read(userID, key)
	return data, err
}

func (s *Server) writeImage(r *http.Request, userID, key string, data []byte) error {
	if s.s3 != nil {
		return s.s3.Put(r.Context(), key, strings.NewReader(string(data)), int64(len(data)), uploads.ContentTypeForKey(key))
	}
	return s.uploads.Write(userID, key, strings.NewReader(string(data)), int64(len(data)))
}

func (s *Server) readStoredImage(r *http.Request, key string) ([]byte, error) {
	if s.s3 != nil {
		rc, _, _, err := s.s3.Get(r.Context(), key)
		if err != nil {
			return nil, err
		}
		defer rc.Close()
		return io.ReadAll(rc)
	}
	return uploads.ReadPath(s.uploads.Dir, key)
}
