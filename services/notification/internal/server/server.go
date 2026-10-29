// Package server 实现 NotificationService gRPC 接口（ARCHITECTURE.md §5.1）。
// 正常推送经 MQ 事件触发（mistake.recognized / generation.completed），
// SendPush RPC 为补偿通道。
package server

import (
	"context"
	"fmt"
	"log"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	notificationv1 "github.com/phantommatthew/mathematics/gen/notification/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/notification/internal/policy"
	"github.com/phantommatthew/mathematics/services/notification/internal/repo/sqlcdb"
)

var validPlatforms = map[string]bool{
	"ios": true, "android": true, "macos": true, "windows": true, "fcm_ios": true,
}

type NotificationServer struct {
	notificationv1.UnimplementedNotificationServiceServer
	pool     *pgxpool.Pool
	provider Provider
}

func NewNotificationServer(pool *pgxpool.Pool, provider Provider) *NotificationServer {
	if provider == nil {
		provider = NewMockProvider()
	}
	return &NotificationServer{pool: pool, provider: provider}
}

func (s *NotificationServer) RegisterPushToken(ctx context.Context, req *notificationv1.RegisterPushTokenRequest) (*notificationv1.RegisterPushTokenResponse, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	deviceID, err := uuid.Parse(req.DeviceId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid device_id")
	}
	if !validPlatforms[req.Platform] {
		return nil, status.Errorf(codes.InvalidArgument, "invalid platform %q: want ios/android/macos/windows/fcm_ios", req.Platform)
	}
	if req.Token == "" {
		return nil, status.Error(codes.InvalidArgument, "token required")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin push token replacement: %v", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	queries := sqlcdb.New(tx)
	if err := queries.DeletePushTokensForDevice(ctx, deviceID); err != nil {
		return nil, status.Errorf(codes.Internal, "clear previous push tokens: %v", err)
	}
	if _, err := queries.UpsertPushToken(ctx, sqlcdb.UpsertPushTokenParams{
		UserID: uid, DeviceID: deviceID, Platform: req.Platform, Token: req.Token,
	}); err != nil {
		return nil, status.Errorf(codes.Internal, "upsert push token: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit push token replacement: %v", err)
	}
	return &notificationv1.RegisterPushTokenResponse{}, nil
}

func (s *NotificationServer) UnregisterPushToken(ctx context.Context, req *notificationv1.UnregisterPushTokenRequest) (*notificationv1.UnregisterPushTokenResponse, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	deviceID, err := uuid.Parse(req.DeviceId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid device_id")
	}
	if !validPlatforms[req.Platform] {
		return nil, status.Errorf(codes.InvalidArgument, "invalid platform %q", req.Platform)
	}
	n, err := sqlcdb.New(s.pool).DeletePushToken(ctx, sqlcdb.DeletePushTokenParams{
		DeviceID: deviceID, Platform: req.Platform, UserID: uid,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "delete push token: %v", err)
	}
	if n == 0 {
		return nil, status.Error(codes.NotFound, "push token not found")
	}
	return &notificationv1.UnregisterPushTokenResponse{}, nil
}

// SendPush 补偿通道：按 user_id 查全部设备令牌，逐台记录发送意图并经 Provider 投递。
func (s *NotificationServer) SendPush(ctx context.Context, req *notificationv1.SendPushRequest) (*notificationv1.SendPushResponse, error) {
	uid, err := uuid.Parse(req.UserId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid user_id")
	}
	if req.Title == "" {
		return nil, status.Error(codes.InvalidArgument, "title required")
	}
	// 补偿通道同样遵守偏好：类别取自 data["type"]，缺省 / 未知归 system
	cat := policy.CategoryOf(req.Data["type"])
	delivered, failed, err := Dispatch(ctx, s.pool, s.provider, uid, cat, time.Time{}, req.Title, req.Body, req.Data, time.Now())
	if err != nil {
		return nil, status.Errorf(codes.Internal, "%v", err)
	}
	return &notificationv1.SendPushResponse{Delivered: delivered, Failed: failed}, nil
}

// Dispatch 在 DeliverPushToUser 之前套用通知偏好：类别关闭丢弃（不重试）；免打扰期间
// system 丢弃，review/assignment 延后到免打扰结束（若届时已过 expiresAt 则丢弃）。
// 丢弃 / 延后时返回 (0,0,nil) 并记录原因；expiresAt 为零值表示无过期。
func Dispatch(ctx context.Context, db sqlcdb.DBTX, provider Provider, uid uuid.UUID, cat policy.Category, expiresAt time.Time, title, body string, data map[string]string, now time.Time) (delivered, failed int32, err error) {
	deleted, err := policy.AccountDeleted(ctx, db, uid)
	if err != nil {
		return 0, 0, fmt.Errorf("check account state: %w", err)
	}
	if deleted {
		log.Printf("notification dropped: user=%s category=%s reason=%s title=%q", uid, cat, policy.ReasonAccountDeleted, title)
		return 0, 0, nil
	}
	prefs, _, err := policy.Load(ctx, db, uid)
	if err != nil {
		return 0, 0, fmt.Errorf("load notification preferences: %w", err)
	}
	d := prefs.Decide(cat, now, expiresAt)
	switch d.Action {
	case policy.Drop:
		log.Printf("notification dropped: user=%s category=%s reason=%s title=%q", uid, cat, d.Reason, title)
		return 0, 0, nil
	case policy.Defer:
		if err := policy.Enqueue(ctx, db, uid, cat, title, body, data, d.DeliverAt, expiresAt); err != nil {
			return 0, 0, fmt.Errorf("defer notification: %w", err)
		}
		log.Printf("notification deferred: user=%s category=%s until=%s reason=%s title=%q",
			uid, cat, d.DeliverAt.UTC().Format(time.RFC3339), d.Reason, title)
		return 0, 0, nil
	}
	return DeliverPushToUser(ctx, db, provider, uid, title, body, data)
}

// GetPreferences 当前用户通知偏好；未保存过返回默认（全开、无免打扰）。
func (s *NotificationServer) GetPreferences(ctx context.Context, _ *notificationv1.GetPreferencesRequest) (*notificationv1.NotificationPreferences, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	p, updatedAt, err := policy.Load(ctx, s.pool, uid)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "load preferences: %v", err)
	}
	return prefsToProto(p, updatedAt), nil
}

// UpdatePreferences 整体替换：categories 缺失的类别重置为默认（开），quiet_hours 缺失 = 取消免打扰。
func (s *NotificationServer) UpdatePreferences(ctx context.Context, req *notificationv1.UpdatePreferencesRequest) (*notificationv1.NotificationPreferences, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	var quiet *policy.QuietHours
	if q := req.GetQuietHours(); q != nil {
		if quiet, err = policy.NewQuietHours(q.Start, q.End, q.Timezone); err != nil {
			return nil, status.Error(codes.InvalidArgument, err.Error())
		}
	}
	p, err := policy.NewPrefs(req.GetCategories(), quiet)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, err.Error())
	}
	updatedAt, err := policy.Save(ctx, s.pool, uid, p)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "save preferences: %v", err)
	}
	return prefsToProto(p, updatedAt), nil
}

func prefsToProto(p policy.Prefs, updatedAt time.Time) *notificationv1.NotificationPreferences {
	out := &notificationv1.NotificationPreferences{Categories: make(map[string]bool, len(p.Enabled))}
	for c, on := range p.Enabled {
		out.Categories[string(c)] = on
	}
	if p.Quiet != nil {
		out.QuietHours = &notificationv1.QuietHours{Start: p.Quiet.Start, End: p.Quiet.End, Timezone: p.Quiet.Timezone}
	}
	if !updatedAt.IsZero() {
		out.UpdatedAt = timestamppb.New(updatedAt)
	}
	return out
}

// DeliverPushToUser 推送核心逻辑：查用户全部设备令牌，逐台记录意图并经 Provider 投递。
// SendPush RPC 与事件消费者（internal/consumer）共用；db 可为连接池或事务。
func DeliverPushToUser(ctx context.Context, db sqlcdb.DBTX, provider Provider, uid uuid.UUID, title, body string, data map[string]string) (delivered, failed int32, err error) {
	tokens, err := sqlcdb.New(db).ListPushTokensByUser(ctx, uid)
	if err != nil {
		return 0, 0, err
	}
	for _, t := range tokens {
		logIntent(t.Platform, maskToken(t.Token), title)
		if serr := provider.Send(ctx, PushMessage{
			Platform: t.Platform, Token: t.Token,
			Title: title, Body: body, Data: data,
		}); serr != nil {
			failed++
		} else {
			delivered++
		}
	}
	return delivered, failed, nil
}

// maskToken 日志脱敏：仅保留前 8 位。
func maskToken(token string) string {
	if len(token) > 8 {
		return token[:8] + "***"
	}
	return "***"
}
