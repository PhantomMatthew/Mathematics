package server

import (
	"context"
	"log"
	"strings"
	"time"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/user/internal/repo/sqlcdb"
)

// avatarURLTTL 头像预签名 GET URL 有效期。
const avatarURLTTL = time.Hour

// AvatarStore 头像所需的对象存储能力（*storage.S3 满足；nil = 本地盘 dev 模式，跳过对象校验）。
type AvatarStore interface {
	Stat(ctx context.Context, key string) (int64, string, error)
	Head(ctx context.Context, key string, n int64) ([]byte, error)
	PresignGetAs(ctx context.Context, key string, ttl time.Duration, contentType string) (string, error)
	Delete(ctx context.Context, key string) error
}

// WithAvatarStore 注入对象存储；publicBase 为本地盘 dev 模式下拼 avatar_url 的网关对外地址。
func (s *UserServer) WithAvatarStore(store AvatarStore, publicBase string) *UserServer {
	s.avatars = store
	if publicBase != "" {
		s.publicBase = strings.TrimRight(publicBase, "/")
	}
	return s
}

// verifyAvatarObject 复核已上传对象：key 归属 + 存在 + ≤1MB + Content-Type + 魔数。
// 违规的超大/伪装对象 best-effort 删除，避免留垃圾。
func (s *UserServer) verifyAvatarObject(ctx context.Context, userID, key string) error {
	if err := storage.ValidateAvatarKey(userID, key); err != nil {
		return status.Error(codes.InvalidArgument, "INVALID_AVATAR_KEY: "+err.Error())
	}
	if s.avatars == nil {
		return nil
	}
	size, ct, err := s.avatars.Stat(ctx, key)
	if err != nil {
		if storage.IsNotFound(err) {
			return status.Error(codes.InvalidArgument, "AVATAR_NOT_UPLOADED: 对象不存在，请先用 /uploads/sts 凭证上传")
		}
		log.Printf("user-svc avatar stat %s: %v", key, err)
		return status.Error(codes.Unavailable, "UPSTREAM_ERROR: 对象存储不可用")
	}
	reject := func(code, msg string) error {
		_ = s.avatars.Delete(ctx, key)
		return status.Error(codes.InvalidArgument, code+": "+msg)
	}
	if size <= 0 || size > storage.MaxAvatarBytes {
		return reject("AVATAR_TOO_LARGE", "头像必须在 1MB 以内")
	}
	// 直传可能未带 Content-Type（octet-stream）：放行并以魔数把关；显式声明为非图片类型则拒绝
	base := strings.ToLower(strings.TrimSpace(strings.SplitN(ct, ";", 2)[0]))
	if base != "" && base != "application/octet-stream" && base != "binary/octet-stream" && base != storage.AvatarKeyContentType(key) {
		return reject("AVATAR_BAD_TYPE", "头像仅支持 jpeg/png/webp")
	}
	head, err := s.avatars.Head(ctx, key, 12)
	if err != nil {
		log.Printf("user-svc avatar head %s: %v", key, err)
		return status.Error(codes.Unavailable, "UPSTREAM_ERROR: 对象存储不可用")
	}
	if !storage.SniffAvatar(key, head) {
		return reject("AVATAR_BAD_TYPE", "文件内容不是声明的图片格式")
	}
	return nil
}

// deleteAvatarObject best-effort 删除旧头像对象（仅限合法 avatars/<uid>/ key）。
func (s *UserServer) deleteAvatarObject(ctx context.Context, userID, key string) {
	if s.avatars == nil || key == "" || storage.ValidateAvatarKey(userID, key) != nil {
		return
	}
	if err := s.avatars.Delete(ctx, key); err != nil {
		log.Printf("user-svc delete avatar %s: %v", key, err)
	}
}

// avatarURL 由 key 派生短时效预签名 GET URL；无 key 时透传遗留 avatar_url。
func (s *UserServer) avatarURL(ctx context.Context, u sqlcdb.User) string {
	if u.AvatarKey.Valid && u.AvatarKey.String != "" {
		key := u.AvatarKey.String
		if s.avatars == nil {
			return s.publicBase + "/uploads/dev/" + key
		}
		url, err := s.avatars.PresignGetAs(ctx, key, avatarURLTTL, storage.AvatarKeyContentType(key))
		if err != nil {
			log.Printf("user-svc presign avatar %s: %v", key, err)
			return ""
		}
		return url
	}
	if u.AvatarUrl.Valid {
		return u.AvatarUrl.String
	}
	return ""
}
