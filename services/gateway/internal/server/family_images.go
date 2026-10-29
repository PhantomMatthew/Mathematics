package server

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"path"
	"strings"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	"github.com/phantommatthew/mathematics/pkg/notebookarchive"
	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

var familyImageSlots = make(chan struct{}, 2)

func familyDecode(raw []byte, target any) error {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(target); err != nil {
		return status.Error(codes.InvalidArgument, "invalid family action fields")
	}
	if dec.Decode(new(any)) != io.EOF {
		return status.Error(codes.InvalidArgument, "one family action required")
	}
	return nil
}

func (s *Server) copyFamilyImages(r *http.Request, child string, content *commonv1.ProblemContent) error {
	parent, err := s.callerUserID(r)
	if err != nil {
		return status.Error(codes.Unauthenticated, "parent authentication required")
	}
	if len(content.Images)+len(content.NoteImages) > 20 {
		return status.Error(codes.ResourceExhausted, "at most 20 question images")
	}
	if len(content.Images)+len(content.NoteImages) == 0 {
		return nil
	}
	select {
	case familyImageSlots <- struct{}{}:
		defer func() { <-familyImageSlots }()
	default:
		return status.Error(codes.ResourceExhausted, "family image copy busy; retry with the same request ID")
	}
	replacements := map[string]string{}
	total := 0
	for _, list := range [][]string{content.Images, content.NoteImages} {
		for i, ref := range list {
			if replacement, exists := replacements[ref]; exists {
				list[i] = replacement
				continue
			}
			key, err := s.backupImageKey(parent, ref)
			if err != nil {
				return status.Error(codes.InvalidArgument, "family images must come from the parent's own stored images")
			}
			u, err := url.Parse(key)
			if err != nil {
				return status.Error(codes.InvalidArgument, "invalid image key")
			}
			ext := strings.ToLower(path.Ext(u.Path))
			if ext != ".jpg" && ext != ".png" && ext != ".webp" && ext != ".heic" {
				return status.Error(codes.InvalidArgument, "unsupported family image extension")
			}
			image, err := s.readBackupImage(r, parent, key)
			if err != nil || len(image) == 0 || len(image) > notebookarchive.MaxAssetBytes {
				return status.Error(codes.InvalidArgument, "parent image missing, unreadable or larger than 10 MiB")
			}
			total += len(image)
			if total > notebookarchive.MaxTotalBytes {
				return status.Error(codes.ResourceExhausted, "family images exceed 24 MiB")
			}
			hash := sha256.Sum256(image)
			destination := child + "/family/" + parent + "/" + hex.EncodeToString(hash[:]) + ext
			if err := uploads.ValidateKey(child, destination); err != nil {
				return status.Error(codes.InvalidArgument, "invalid child image namespace")
			}
			existing, readErr := s.readBackupImage(r, child, destination)
			switch {
			case readErr == nil:
				if !bytes.Equal(existing, image) {
					return status.Error(codes.AlreadyExists, "family image bytes conflict")
				}
			case errors.Is(readErr, uploads.ErrNotFound) || storage.IsNotFound(readErr):
				if s.s3 != nil {
					err = s.s3.Put(r.Context(), destination, bytes.NewReader(image), int64(len(image)), uploads.ContentTypeForKey(destination))
				} else if s.uploads != nil {
					err = s.uploads.Write(child, destination, bytes.NewReader(image), int64(len(image)))
				} else {
					err = errors.New("image storage unavailable")
				}
				if err != nil {
					return status.Error(codes.Unavailable, "cannot store child image")
				}
			default:
				return status.Error(codes.Unavailable, "cannot verify existing child image")
			}
			replacements[ref], list[i] = destination, destination
		}
	}
	return nil
}
