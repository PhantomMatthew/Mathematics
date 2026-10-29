package server

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"strings"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/notebookarchive"
	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc"
)

func (s *Server) readBackupImage(r *http.Request, uid, key string) ([]byte, error) {
	if s.s3 == nil {
		if s.uploads == nil {
			return nil, fmt.Errorf("image storage unavailable")
		}
		data, _, err := s.uploads.Read(uid, key)
		return data, err
	}
	stream, size, _, err := s.s3.Get(r.Context(), key)
	if err != nil {
		return nil, err
	}
	defer stream.Close()
	if size > notebookarchive.MaxAssetBytes {
		return nil, fmt.Errorf("image exceeds 10 MiB")
	}
	return io.ReadAll(io.LimitReader(stream, notebookarchive.MaxAssetBytes+1))
}

func (s *Server) backupImageKey(userID, reference string) (string, error) {
	u, err := url.Parse(reference)
	if err != nil || u.User != nil || u.Fragment != "" {
		return "", fmt.Errorf("invalid stored image reference")
	}
	key := reference
	if u.IsAbs() {
		key = ""
		if u.Scheme != "https" && u.Scheme != "http" {
			return "", fmt.Errorf("unsupported image reference")
		}
		if s.uploads != nil {
			base, _ := url.Parse(s.uploads.Endpoint())
			if base != nil && u.Host == base.Host && strings.HasPrefix(u.Path, base.Path+"/") {
				key = strings.TrimPrefix(u.Path, base.Path+"/")
			}
		}
		if key == "" && s.s3 != nil {
			base, _ := url.Parse(s.s3.PublicEndpoint())
			prefix := "/" + s.s3.Bucket() + "/"
			if base != nil && u.Host == base.Host && strings.HasPrefix(u.Path, prefix) {
				key = strings.TrimPrefix(u.Path, prefix)
			}
		}
		if key == "" {
			return "", fmt.Errorf("external image cannot be embedded; import it into your own storage first")
		}
	} else if strings.HasPrefix(reference, "/uploads/dev/") {
		key = strings.TrimPrefix(u.Path, "/uploads/dev/")
	}
	if err := uploads.ValidateKey(userID, key); err != nil {
		return "", fmt.Errorf("image reference is not owned by this account")
	}
	return key, nil
}

func (s *Server) handleNotebookBackupExport(w http.ResponseWriter, r *http.Request) {
	uid, err := s.callerUserID(r)
	if err != nil {
		writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "需要登录后备份")
		return
	}
	response, err := s.up.Mistake.Notebook(upstream.Context(r), &mistakev1.NotebookRequest{
		Operation: "backup.export", Payload: []byte("{}"),
	}, grpc.MaxCallRecvMsgSize(notebookarchive.MaxManifestBytes+1024))
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	packed, err := notebookarchive.Pack(response.Payload, func(ref string) ([]byte, error) {
		key, err := s.backupImageKey(uid, ref)
		if err != nil {
			return nil, err
		}
		return s.readBackupImage(r, uid, key)
	})
	if err != nil {
		writeError(w, r, http.StatusUnprocessableEntity, "BACKUP_INCOMPLETE", "未生成不完整备份："+err.Error())
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Content-Disposition", `attachment; filename="notebook-backup.json"`)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(packed)
}

func (s *Server) handleNotebookBackupRestore(w http.ResponseWriter, r *http.Request) {
	uid, err := s.callerUserID(r)
	if err != nil {
		writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "需要登录后恢复")
		return
	}
	if r.Body == nil {
		writeError(w, r, http.StatusBadRequest, "INVALID_BACKUP", "缺少备份文件")
		return
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, notebookarchive.MaxFileBytes))
	if err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			writeError(w, r, http.StatusRequestEntityTooLarge, "BACKUP_TOO_LARGE", "备份文件超过 48 MiB")
		} else {
			writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "无法读取备份")
		}
		return
	}
	manifest, err := notebookarchive.Unpack(data, func(ref string, image []byte) (string, error) {
		u, err := url.Parse(ref)
		if err != nil {
			return "", fmt.Errorf("invalid image reference")
		}
		ext := strings.ToLower(path.Ext(u.Path))
		if ext != ".png" && ext != ".jpg" && ext != ".webp" && ext != ".heic" {
			return "", fmt.Errorf("unsupported image extension")
		}
		hash := sha256.Sum256(image)
		key := uid + "/restored/" + hex.EncodeToString(hash[:]) + ext
		replacement := key
		if owned, err := s.backupImageKey(uid, ref); err == nil {
			existing, err := s.readBackupImage(r, uid, owned)
			if err == nil {
				if !bytes.Equal(existing, image) {
					return "", fmt.Errorf("backup image conflicts with existing stored bytes")
				}
				return ref, nil
			}
			if !errors.Is(err, uploads.ErrNotFound) && !storage.IsNotFound(err) {
				return "", fmt.Errorf("cannot check existing image")
			}
			key, replacement = owned, ref
		}
		if err := uploads.ValidateKey(uid, key); err != nil {
			return "", err
		}
		if s.s3 != nil {
			err = s.s3.Put(r.Context(), key, bytes.NewReader(image), int64(len(image)), uploads.ContentTypeForKey(key))
		} else if s.uploads != nil {
			err = s.uploads.Write(uid, key, bytes.NewReader(image), int64(len(image)))
		} else {
			err = fmt.Errorf("image storage unavailable")
		}
		if err != nil {
			return "", fmt.Errorf("restored image storage write failed")
		}
		return replacement, nil
	})
	if err != nil {
		writeError(w, r, http.StatusBadRequest, "INVALID_BACKUP", err.Error())
		return
	}
	response, err := s.up.Mistake.Notebook(upstream.Context(r), &mistakev1.NotebookRequest{
		Operation: "backup.restore", Payload: manifest,
	}, grpc.MaxCallRecvMsgSize(notebookarchive.MaxManifestBytes+1024))
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, json.RawMessage(response.Payload))
}
