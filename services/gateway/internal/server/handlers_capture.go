package server

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"

	"github.com/phantommatthew/mathematics/pkg/capture"
)

// Capture decoding can allocate a full-resolution canvas. One active preview per
// gateway process bounds peak memory even across multiple Server instances.
var captureSlots = make(chan struct{}, 1)

func (s *Server) registerCaptureRoutes() {
	s.mux.HandleFunc("POST /captures/segment", s.handleCaptureSegment)
}

func (s *Server) handleCaptureSegment(w http.ResponseWriter, r *http.Request) {
	if _, err := s.callerUserID(r); err != nil {
		writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "Verified identity required")
		return
	}
	select {
	case captureSlots <- struct{}{}:
		defer func() { <-captureSlots }()
	default:
		w.Header().Set("Retry-After", "1")
		writeError(w, r, http.StatusTooManyRequests, "CAPTURE_BUSY", "A capture preview is already processing; retry shortly")
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	if r.ContentLength > capture.MaxRequestBytes {
		writeError(w, r, http.StatusRequestEntityTooLarge, "CAPTURE_TOO_LARGE", "Capture request exceeds 17 MiB")
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, capture.MaxRequestBytes)
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	var req capture.Request
	if err := dec.Decode(&req); err != nil {
		writeCaptureDecodeError(w, r, err)
		return
	}
	if err := dec.Decode(new(any)); err != io.EOF {
		if err == nil {
			err = errors.New("multiple JSON values")
		}
		writeCaptureDecodeError(w, r, err)
		return
	}
	resp, err := capture.Segment(r.Context(), req)
	if err != nil {
		status, code := http.StatusBadRequest, "BAD_REQUEST"
		if errors.Is(err, capture.ErrLimit) {
			status, code = http.StatusRequestEntityTooLarge, "CAPTURE_TOO_LARGE"
		}
		writeError(w, r, status, code, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, resp)
}

func writeCaptureDecodeError(w http.ResponseWriter, r *http.Request, err error) {
	var tooLarge *http.MaxBytesError
	if errors.As(err, &tooLarge) || errors.Is(err, capture.ErrLimit) {
		writeError(w, r, http.StatusRequestEntityTooLarge, "CAPTURE_TOO_LARGE", "Capture request exceeds 17 MiB or 20 regions")
		return
	}
	writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "Expected one capture JSON object with valid numeric fields and plain base64 image bytes")
}
