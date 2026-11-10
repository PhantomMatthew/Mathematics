// Package uploads 实现开发环境的对象存储直传（STS 凭证 + 落盘 + 读取）。
//
// 生产路径是真实 OSS STS（临时凭证 + 厂商 SDK 直传），本包是 dev-only 替代：
// 文件落本地目录，由网关自身的 PUT/GET /uploads/dev/{key...} 端点承接读写。
// 调用者身份必须验签：Bearer JWT 经 pkg/auth Manager.ParseServer 校验取 sub
// （网关与上游共用 JWT_SECRET）；X-User-Id 回退仅在 AUTH_DEV_MODE 开发模式保留。
package uploads

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/google/uuid"

	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/storage"
)

// MaxBytes 单文件上限 10MB。
const MaxBytes = 10 << 20

// ErrTooLarge 超过大小上限。
var ErrTooLarge = errors.New("file too large")

// ErrNotFound 对象不存在。
var ErrNotFound = errors.New("object not found")

// allowedExts 扩展名白名单 → Content-Type（openapi /uploads/sts 的 file_ext 枚举）。
var allowedExts = map[string]string{
	"jpg":  "image/jpeg",
	"png":  "image/png",
	"heic": "image/heic",
	"webp": "image/webp",
}

// Store dev 对象存储。
type Store struct {
	Dir        string // GATEWAY_UPLOAD_DIR，缺省 ./data/uploads
	PublicBase string // GATEWAY_PUBLIC_BASE，缺省 http://localhost:9080
}

// Endpoint 直传端点前缀（PUT {Endpoint}/{object_key}）。
func (s *Store) Endpoint() string {
	return strings.TrimRight(s.PublicBase, "/") + "/uploads/dev"
}

// CallerUserID 解析调用者 user_id：
//   - Bearer JWT 经 mgr.ParseServer 验签后取 sub（网关与上游共用 JWT_SECRET）；
//     internal 纯服务级令牌无用户身份，不可用于 uploads（路径隔离需要 user_id）
//   - devMode（AUTH_DEV_MODE=true）额外允许 X-User-Id 回退（Bearer 缺失/无效时）
//
// 非 dev 模式：Bearer 缺失或验签失败一律拒绝，X-User-Id 不予采信
// （该头在网关边缘已被剥离，此处再拦一道）。
func CallerUserID(r *http.Request, mgr *auth.Manager, devMode bool) (string, error) {
	if authz := r.Header.Get("Authorization"); strings.HasPrefix(authz, "Bearer ") && mgr != nil {
		claims, err := mgr.ParseServer(strings.TrimPrefix(authz, "Bearer "))
		if err == nil {
			if claims.UserID == uuid.Nil {
				return "", errors.New("token 无用户身份（纯服务级 internal 令牌不可用于 uploads）")
			}
			return claims.UserID.String(), nil
		}
		if !devMode {
			return "", fmt.Errorf("invalid token: %w", err)
		}
	}
	if devMode {
		if v := strings.TrimSpace(r.Header.Get("X-User-Id")); v != "" {
			return v, nil
		}
	}
	return "", errors.New("missing credentials")
}

// NewContentObjectKey 生成内容图片路径 content/{user_id}/{uuid}.{file_ext}。
func NewContentObjectKey(userID, fileExt string) (string, error) {
	ext := strings.ToLower(strings.TrimPrefix(fileExt, "."))
	if _, ok := allowedExts[ext]; !ok {
		return "", fmt.Errorf("unsupported file_ext: %s", fileExt)
	}
	return fmt.Sprintf("content/%s/%s.%s", userID, uuid.NewString(), ext), nil
}

// NewObjectKey 生成隔离路径 {user_id}/{yyyy-mm}/{uuid}.{file_ext}。
func NewObjectKey(userID, fileExt string) (string, error) {
	ext := strings.ToLower(strings.TrimPrefix(fileExt, "."))
	if _, ok := allowedExts[ext]; !ok {
		return "", fmt.Errorf("unsupported file_ext: %s", fileExt)
	}
	month := time.Now().UTC().Format("2006-01")
	return fmt.Sprintf("%s/%s/%s.%s", userID, month, uuid.NewString(), ext), nil
}

// ContentTypeForKey 按扩展名白名单推导 Content-Type。
// 不信任 S3 对象元数据：攻击者可直传时写入 text/html 等类型，
// 网关透传会导致同源 XSS。扩展名不在白名单时回退 octet-stream。
func ContentTypeForKey(key string) string {
	ext := ""
	if i := strings.LastIndex(key, "."); i >= 0 {
		ext = strings.ToLower(key[i+1:])
	}
	if ct, ok := allowedExts[ext]; ok {
		return ct
	}
	return "application/octet-stream"
}

// ValidateKey 校验 key：首段必须等于调用者 user_id（隔离）；
// 拒绝路径穿越（".."、空段、反斜杠、绝对路径）；扩展名白名单。
// local 落盘与 s3 模式共用同一套校验。
func ValidateKey(userID, key string) error {
	if key == "" || strings.HasPrefix(key, "/") || strings.Contains(key, "\\") {
		return errors.New("invalid object key")
	}
	segs := strings.Split(key, "/")
	for _, seg := range segs {
		if seg == "" || seg == "." || seg == ".." {
			return errors.New("invalid object key: path traversal")
		}
	}
	if segs[0] == "content" {
		if len(segs) < 3 || segs[1] != userID {
			return errors.New("content object key 必须为 content/<调用者 user_id>/...")
		}
		ext := ""
		if i := strings.LastIndex(segs[len(segs)-1], "."); i >= 0 {
			ext = strings.ToLower(segs[len(segs)-1][i+1:])
		}
		if _, ok := allowedExts[ext]; !ok {
			return fmt.Errorf("unsupported extension: %s", ext)
		}
		return nil
	}
	if segs[0] == "avatars" {
		if len(segs) != 3 || segs[1] != userID {
			return errors.New("avatar object key 首段必须为 avatars/<调用者 user_id>")
		}
		if storage.ValidateAvatarKey(userID, key) != nil {
			return errors.New("invalid avatar object key")
		}
		return nil
	}
	if segs[0] != userID {
		return errors.New("object key 首段必须为调用者 user_id")
	}
	ext := ""
	if i := strings.LastIndex(segs[len(segs)-1], "."); i >= 0 {
		ext = strings.ToLower(segs[len(segs)-1][i+1:])
	}
	if _, ok := allowedExts[ext]; !ok {
		return fmt.Errorf("unsupported extension: %s", ext)
	}
	return nil
}

// resolve 校验 key 并解析为落盘路径。
func (s *Store) resolve(userID, key string) (string, error) {
	if err := ValidateKey(userID, key); err != nil {
		return "", err
	}
	full := filepath.Join(s.Dir, filepath.FromSlash(key))
	rel, err := filepath.Rel(s.Dir, full)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", errors.New("invalid object key: escapes upload dir")
	}
	return full, nil
}

// Write 落盘（上限 MaxBytes；头像 key 上限 MaxAvatarBytes 且校验魔数）。
func (s *Store) Write(userID, key string, body io.Reader, contentLength int64) error {
	limit := int64(MaxBytes)
	avatar := strings.HasPrefix(key, storage.AvatarPrefix)
	if avatar {
		limit = storage.MaxAvatarBytes
	}
	if contentLength > limit {
		return ErrTooLarge
	}
	full, err := s.resolve(userID, key)
	if err != nil {
		return err
	}
	data, err := io.ReadAll(io.LimitReader(body, limit+1))
	if err != nil {
		return err
	}
	if int64(len(data)) > limit {
		return ErrTooLarge
	}
	if avatar && !storage.SniffAvatar(key, data) {
		return errors.New("头像内容与扩展名声明的图片格式不符")
	}
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		return err
	}
	return os.WriteFile(full, data, 0o644)
}

// ReadPath 按已授权的 key 读取内容图片。调用方必须先完成授权，这里只拒绝路径穿越。
func ReadPath(dir, key string) ([]byte, error) {
	if key == "" || strings.HasPrefix(key, "/") || strings.Contains(key, "\\") || strings.Contains(key, "..") {
		return nil, errors.New("invalid object key")
	}
	full := filepath.Join(dir, filepath.FromSlash(key))
	rel, err := filepath.Rel(dir, full)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return nil, errors.New("invalid object key")
	}
	data, err := os.ReadFile(full)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	return data, nil
}

// Read 读取文件内容与 Content-Type。
func (s *Store) Read(userID, key string) ([]byte, string, error) {
	full, err := s.resolve(userID, key)
	if err != nil {
		return nil, "", err
	}
	data, err := os.ReadFile(full)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, "", ErrNotFound
		}
		return nil, "", err
	}
	return data, ContentTypeForKey(key), nil
}
