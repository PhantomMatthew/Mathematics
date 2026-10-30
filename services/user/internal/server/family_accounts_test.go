package server

import (
	"context"
	"crypto/subtle"
	"strings"
	"testing"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/phantommatthew/mathematics/pkg/auth"
)

func TestLearnerCredentialValidation(t *testing.T) {
	for _, s := range []string{"abcde", strings.Repeat("a", 41), "a name", "Kelvin1", "用户名字测试", "_hello1"} {
		if _, ok := learnerUsername(s); ok {
			t.Errorf("accepted username %q", s)
		}
	}
	if got, ok := learnerUsername("  Learner.Name-01 "); !ok || got != "learner.name-01" {
		t.Fatal(got, ok)
	}
	for _, n := range []int{11, 12, 128, 129} {
		if got := learnerPassword(strings.Repeat("x", n)); got != (n >= 12 && n <= 128) {
			t.Fatal(n, got)
		}
	}
	if learnerPassword(string([]byte{0xff}) + strings.Repeat("x", 12)) {
		t.Fatal("invalid UTF8 password accepted")
	}
	all, err := familyValidateScopes(append([]string{}, familyScopes...))
	if err != nil || len(all) != len(familyScopes) {
		t.Fatal(all, err)
	}
	if _, err := familyValidateScopes([]string{"read_progress", "read_progress"}); status.Code(err) != codes.InvalidArgument {
		t.Fatal(err)
	}
}

func TestLearnerPasswordKDF(t *testing.T) {
	ctx := context.Background()
	salt, hash, err := learnerNewPassword(ctx, "private password")
	if err != nil {
		t.Fatal(err)
	}
	salt2, hash2, err := learnerNewPassword(ctx, "private password")
	if err != nil {
		t.Fatal(err)
	}
	got, err := learnerDerive(ctx, "private password", salt)
	if err != nil || subtle.ConstantTimeCompare(got, hash) != 1 {
		t.Fatal("password round trip", err)
	}
	wrong, err := learnerDerive(ctx, "wrong password", salt)
	if err != nil || subtle.ConstantTimeCompare(wrong, hash) == 1 || subtle.ConstantTimeCompare(salt, salt2) == 1 || subtle.ConstantTimeCompare(hash, hash2) == 1 {
		t.Fatal("password/salt isolation", err)
	}
	for i := 0; i < cap(learnerKDFSlots); i++ {
		learnerKDFSlots <- struct{}{}
	}
	defer func() {
		for i := 0; i < cap(learnerKDFSlots); i++ {
			<-learnerKDFSlots
		}
	}()
	if _, err := learnerDerive(ctx, "private password", salt); status.Code(err) != codes.ResourceExhausted {
		t.Fatal("KDF concurrency not bounded", err)
	}
}

func TestLearnerAuthPublicMethodIsExact(t *testing.T) {
	intercept := auth.UnaryInterceptor(nil, false, "user")
	for _, method := range []string{"/user.v1.UserService/LearnerAuth", "/user.v1.UserService/LearnerAuthAnything", "/user.v1.UserService/Family"} {
		called := false
		_, err := intercept(context.Background(), nil, &grpc.UnaryServerInfo{FullMethod: method}, func(context.Context, any) (any, error) {
			called = true
			return nil, nil
		})
		if called != (method == "/user.v1.UserService/LearnerAuth") || (!called && status.Code(err) != codes.Unauthenticated) {
			t.Fatal(method, called, err)
		}
	}
}
