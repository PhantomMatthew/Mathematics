package server_test

// 冒烟测试：头像 avatar_key 闭环（SMOKE_DATABASE_URL 启用，默认跳过），对象存储用内存 fake。

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/minio/minio-go/v7"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/user/internal/server"
)

type fakeObj struct {
	data []byte
	size int64
	ct   string
}

type fakeAvatarStore struct{ objs map[string]fakeObj }

func (f *fakeAvatarStore) Stat(_ context.Context, key string) (int64, string, error) {
	o, ok := f.objs[key]
	if !ok {
		return 0, "", minio.ErrorResponse{Code: "NoSuchKey"}
	}
	return o.size, o.ct, nil
}

func (f *fakeAvatarStore) Head(_ context.Context, key string, n int64) ([]byte, error) {
	d := f.objs[key].data
	if int64(len(d)) > n {
		d = d[:n]
	}
	return d, nil
}

func (f *fakeAvatarStore) PresignGetAs(_ context.Context, key string, _ time.Duration, ct string) (string, error) {
	return "https://s3.example/" + key + "?sig=1&response-content-type=" + ct, nil
}

func (f *fakeAvatarStore) Delete(_ context.Context, key string) error {
	delete(f.objs, key)
	return nil
}

var pngHead = []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n', 0, 0, 0, 0}

func TestAvatarKeySmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	store := &fakeAvatarStore{objs: map[string]fakeObj{}}
	authMgr := auth.NewManager("smoke-secret", "mistake-app")
	srv := server.NewUserServer(pool, authMgr, nil).WithAvatarStore(store, "")

	phone := fmt.Sprintf("136%08d", uuid.New().ID()%100000000)
	seedSmsCode(t, pool, phone, "111222")
	login, err := srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: "111222", DeviceId: uuid.NewString()})
	if err != nil {
		t.Fatalf("Login: %v", err)
	}
	uid := login.User.Id
	claims, err := authMgr.Parse(login.AccessToken, auth.TokenAccess)
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	actx := auth.ContextWithClaims(ctx, claims)

	newKey := func() string { return "avatars/" + uid + "/" + uuid.NewString() + ".png" }
	update := func(key string) (*userv1.User, error) {
		return srv.UpdateMe(actx, &userv1.UpdateMeRequest{AvatarKey: &key})
	}
	wantInvalid := func(key, substr string) {
		t.Helper()
		_, err := update(key)
		if status.Code(err) != codes.InvalidArgument || !strings.Contains(err.Error(), substr) {
			t.Fatalf("key %q 期望 InvalidArgument/%s, got %v", key, substr, err)
		}
	}

	// 他人 key / 穿越 / 非白名单扩展名 / 非 avatars 前缀
	wantInvalid("avatars/"+uuid.NewString()+"/"+uuid.NewString()+".png", "INVALID_AVATAR_KEY")
	wantInvalid("avatars/"+uid+"/../"+uuid.NewString()+".png", "INVALID_AVATAR_KEY")
	wantInvalid("avatars/"+uid+"/"+uuid.NewString()+".gif", "INVALID_AVATAR_KEY")
	wantInvalid(uid+"/2026-01/"+uuid.NewString()+".png", "INVALID_AVATAR_KEY")
	// 对象不存在
	wantInvalid(newKey(), "AVATAR_NOT_UPLOADED")
	// 超大 / 伪装 / 错误 content-type
	big := newKey()
	store.objs[big] = fakeObj{data: pngHead, size: 2 << 20, ct: "image/png"}
	wantInvalid(big, "AVATAR_TOO_LARGE")
	if _, ok := store.objs[big]; ok {
		t.Fatal("超大对象应被 best-effort 删除")
	}
	fake := newKey()
	store.objs[fake] = fakeObj{data: []byte("<html>xxxxxxxx"), size: 14, ct: "application/octet-stream"}
	wantInvalid(fake, "AVATAR_BAD_TYPE")
	html := newKey()
	store.objs[html] = fakeObj{data: pngHead, size: 12, ct: "text/html"}
	wantInvalid(html, "AVATAR_BAD_TYPE")

	// 合法设置
	k1 := newKey()
	store.objs[k1] = fakeObj{data: pngHead, size: 12, ct: "image/png"}
	me, err := update(k1)
	if err != nil {
		t.Fatalf("set avatar: %v", err)
	}
	if me.AvatarKey != k1 || !strings.Contains(me.AvatarUrl, k1+"?sig=") {
		t.Fatalf("avatar 响应错误: %+v", me)
	}
	got, err := srv.GetMe(actx, &userv1.GetMeRequest{})
	if err != nil || got.AvatarKey != k1 || !strings.Contains(got.AvatarUrl, "sig=") {
		t.Fatalf("GetMe avatar: %+v %v", got, err)
	}

	// 替换：旧对象被删
	k2 := newKey()
	store.objs[k2] = fakeObj{data: pngHead, size: 12, ct: "application/octet-stream"}
	if _, err := update(k2); err != nil {
		t.Fatalf("replace avatar: %v", err)
	}
	if _, ok := store.objs[k1]; ok {
		t.Fatal("替换后旧头像对象应被删除")
	}

	// 清除：avatar_key="" → 空 + 对象删除
	me, err = update("")
	if err != nil || me.AvatarKey != "" || me.AvatarUrl != "" {
		t.Fatalf("clear avatar: %+v %v", me, err)
	}
	if _, ok := store.objs[k2]; ok {
		t.Fatal("清除后头像对象应被删除")
	}

	// 遗留 avatar_url 只读透传
	if _, err := pool.Exec(ctx, `UPDATE users SET avatar_url='https://legacy.example/a.png' WHERE id=$1`, uid); err != nil {
		t.Fatalf("seed legacy: %v", err)
	}
	got, err = srv.GetMe(actx, &userv1.GetMeRequest{})
	if err != nil || got.AvatarUrl != "https://legacy.example/a.png" || got.AvatarKey != "" {
		t.Fatalf("legacy 透传: %+v %v", got, err)
	}

	// 注销：头像对象被删、key 清空
	k3 := newKey()
	store.objs[k3] = fakeObj{data: pngHead, size: 12, ct: "image/png"}
	if _, err := update(k3); err != nil {
		t.Fatalf("set avatar 3: %v", err)
	}
	if _, err := srv.DeleteAccount(actx, &userv1.DeleteAccountRequest{}); err != nil {
		t.Fatalf("DeleteAccount: %v", err)
	}
	if _, ok := store.objs[k3]; ok {
		t.Fatal("注销后头像对象应被删除")
	}
	var key *string
	if err := pool.QueryRow(ctx, `SELECT avatar_key FROM users WHERE id=$1`, uid).Scan(&key); err != nil || key != nil {
		t.Fatalf("注销后 avatar_key 应为 NULL: %v %v", key, err)
	}
}
