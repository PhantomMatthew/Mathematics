package storage

import (
	"bytes"
	"errors"
	"fmt"
	"regexp"
	"strings"

	"github.com/google/uuid"
)

// 头像对象约定：avatars/<user_id>/<uuid>.<ext>，jpg/png/webp，≤1MB。
// gateway（签发 STS key）与 user-svc（PATCH 校验）共用同一套规则。
const (
	AvatarPrefix   = "avatars/"
	MaxAvatarBytes = 1 << 20
)

// avatarExts 头像扩展名白名单 → Content-Type。
var avatarExts = map[string]string{
	"jpg":  "image/jpeg",
	"png":  "image/png",
	"webp": "image/webp",
}

var avatarKeyRe = regexp.MustCompile(`^avatars/([A-Za-z0-9-]{1,64})/([0-9a-f-]{36})\.(jpg|png|webp)$`)

// AvatarContentType 头像扩展名（不含点，大小写不敏感）对应的 Content-Type；不在白名单返回 false。
func AvatarContentType(ext string) (string, bool) {
	ct, ok := avatarExts[strings.ToLower(strings.TrimPrefix(ext, "."))]
	return ct, ok
}

// NewAvatarKey 生成 avatars/<user_id>/<uuid>.<ext>。
func NewAvatarKey(userID, ext string) (string, error) {
	ext = strings.ToLower(strings.TrimPrefix(ext, "."))
	if _, ok := avatarExts[ext]; !ok {
		return "", fmt.Errorf("avatar file_ext 仅支持 jpg/png/webp: %s", ext)
	}
	return fmt.Sprintf("%s%s/%s.%s", AvatarPrefix, userID, uuid.NewString(), ext), nil
}

// ValidateAvatarKey 严格校验 key 属于 userID 的头像前缀（拒绝穿越、他人 key、非白名单扩展名）。
func ValidateAvatarKey(userID, key string) error {
	m := avatarKeyRe.FindStringSubmatch(key)
	if m == nil || m[1] != userID {
		return errors.New("avatar_key 必须形如 avatars/<当前用户 id>/<uuid>.<jpg|png|webp>")
	}
	if _, err := uuid.Parse(m[2]); err != nil {
		return errors.New("avatar_key 文件名必须是 uuid")
	}
	return nil
}

// AvatarKeyContentType 由（已通过 ValidateAvatarKey 的）key 扩展名推导 Content-Type。
func AvatarKeyContentType(key string) string {
	if i := strings.LastIndex(key, "."); i >= 0 {
		if ct, ok := avatarExts[strings.ToLower(key[i+1:])]; ok {
			return ct
		}
	}
	return "application/octet-stream"
}

// SniffAvatar 校验文件头魔数是否与 key 扩展名所声明的格式一致（至少 12 字节）。
func SniffAvatar(key string, head []byte) bool {
	switch AvatarKeyContentType(key) {
	case "image/jpeg":
		return bytes.HasPrefix(head, []byte{0xFF, 0xD8, 0xFF})
	case "image/png":
		return bytes.HasPrefix(head, []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'})
	case "image/webp":
		return len(head) >= 12 && bytes.HasPrefix(head, []byte("RIFF")) && bytes.Equal(head[8:12], []byte("WEBP"))
	}
	return false
}
