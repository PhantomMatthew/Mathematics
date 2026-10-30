// Package server 实现 UserService gRPC 接口：短信验证码登录、JWT 签发/刷新轮换、用户资料。
package server

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"math/big"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/services/user/internal/repo/sqlcdb"
	"github.com/phantommatthew/mathematics/services/user/internal/sms"
)

const (
	smsCodeTTL     = 5 * time.Minute
	smsResendAfter = 60 * time.Second
	smsMaxAttempts = 5

	// defaultDeleteCoolingDays 注销冷静期缺省天数（USER_DELETE_COOLING_DAYS 可调，
	// 0 = 无冷静期，注销即放号）。
	defaultDeleteCoolingDays = 15
)

var phoneRe = regexp.MustCompile(`^1\d{10}$`)

type UserServer struct {
	userv1.UnimplementedUserServiceServer
	pool          *pgxpool.Pool
	authMgr       *auth.Manager
	sms           sms.Sender
	coolingDays   int
	avatars       AvatarStore
	publicBase    string
	caseOperators map[uuid.UUID]bool
}

// NewUserServer 构造函数注入短信下发实现；nil 时回退 LogSender（验证码掩码日志，测试用）。
// 生产路径应经 sms.FromEnv 选择（未配置渠道时 fail-fast）。
// 注销冷静期天数读 USER_DELETE_COOLING_DAYS，未设置/非法时回退 15 天。
func NewUserServer(pool *pgxpool.Pool, authMgr *auth.Manager, smsSender sms.Sender) *UserServer {
	if smsSender == nil {
		smsSender = sms.NewLogSender()
	}
	cooling := defaultDeleteCoolingDays
	if v, err := strconv.Atoi(os.Getenv("USER_DELETE_COOLING_DAYS")); err == nil && v >= 0 {
		cooling = v
	}
	publicBase := strings.TrimRight(os.Getenv("GATEWAY_PUBLIC_BASE"), "/")
	if publicBase == "" {
		publicBase = "http://localhost:9080"
	}
	return &UserServer{pool: pool, authMgr: authMgr, sms: smsSender, coolingDays: cooling, publicBase: publicBase,
		caseOperators: configuredCaseOperators()}
}

// ================= SendSmsCode =================

func (s *UserServer) SendSmsCode(ctx context.Context, req *userv1.SendSmsCodeRequest) (*userv1.SendSmsCodeResponse, error) {
	if !phoneRe.MatchString(req.Phone) {
		return nil, status.Error(codes.InvalidArgument, "INVALID_PHONE: 手机号格式错误")
	}
	q := sqlcdb.New(s.pool)

	// 60s 重发间隔
	if latest, err := q.LatestSmsCode(ctx, req.Phone); err == nil {
		if since := time.Since(latest.CreatedAt); since < smsResendAfter {
			return nil, status.Errorf(codes.ResourceExhausted,
				"RESEND_TOO_SOON: 请 %d 秒后重试", int(smsResendAfter.Seconds()-since.Seconds())+1)
		}
	} else if !errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Errorf(codes.Internal, "query sms code: %v", err)
	}

	code, err := generateSmsCode()
	if err != nil {
		return nil, status.Errorf(codes.Internal, "generate code: %v", err)
	}
	if _, err := q.InsertSmsCode(ctx, sqlcdb.InsertSmsCodeParams{
		Phone: req.Phone, Code: code, ExpiresAt: time.Now().Add(smsCodeTTL),
	}); err != nil {
		return nil, status.Errorf(codes.Internal, "store sms code: %v", err)
	}

	// 验证码已入库，下发失败时调用方可稍后重试（同手机号 60s 重发间隔仍生效）
	var retryable *sms.RetryableError
	if err := s.sms.Send(ctx, req.Phone, code); err != nil {
		if errors.As(err, &retryable) {
			return nil, status.Errorf(codes.Unavailable, "SMS_UNAVAILABLE: 短信服务暂不可用，请稍后重试")
		}
		return nil, status.Errorf(codes.Internal, "send sms: %v", err)
	}

	return &userv1.SendSmsCodeResponse{
		TtlS:         int32(smsCodeTTL.Seconds()),
		ResendAfterS: int32(smsResendAfter.Seconds()),
	}, nil
}

// ================= Login =================

func (s *UserServer) Login(ctx context.Context, req *userv1.LoginRequest) (*userv1.LoginResponse, error) {
	if !phoneRe.MatchString(req.Phone) {
		return nil, status.Error(codes.InvalidArgument, "INVALID_PHONE: 手机号格式错误")
	}
	if req.Code == "" {
		return nil, status.Error(codes.InvalidArgument, "CODE_REQUIRED")
	}
	deviceID, err := parseDeviceID(req.DeviceId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "INVALID_DEVICE_ID: 需为 UUID")
	}
	q := sqlcdb.New(s.pool)

	// 校验最新未消费验证码
	code, err := q.LatestSmsCode(ctx, req.Phone)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.FailedPrecondition, "CODE_NOT_FOUND: 请先获取验证码")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "query sms code: %v", err)
	}
	switch {
	case code.ConsumedAt.Valid:
		return nil, status.Error(codes.FailedPrecondition, "CODE_CONSUMED: 验证码已使用，请重新获取")
	case time.Now().After(code.ExpiresAt):
		return nil, status.Error(codes.FailedPrecondition, "CODE_EXPIRED: 验证码已过期，请重新获取")
	case code.Attempts >= smsMaxAttempts:
		return nil, status.Error(codes.PermissionDenied, "TOO_MANY_ATTEMPTS: 尝试次数过多，请重新获取验证码")
	}
	if code.Code != req.Code {
		_ = q.IncrementSmsAttempts(ctx, code.ID)
		return nil, status.Error(codes.Unauthenticated, "CODE_INVALID: 验证码错误")
	}

	// 消费原子化（对齐 refresh 轮换模式）：先消费——仅未消费才置位，
	// 影响行数=1 是继续登录的唯一凭证；并发下同验证码必只有一方胜出，
	// 落败方按 CODE_CONSUMED 处理（上方 ConsumedAt 预检只是早退提示，
	// 安全语义由这条原子 UPDATE 保证）。
	consumed, err := q.ConsumeSmsCode(ctx, code.ID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "consume sms code: %v", err)
	}
	if consumed == 0 {
		return nil, status.Error(codes.FailedPrecondition, "CODE_CONSUMED: 验证码已使用，请重新获取")
	}

	// 账号状态判定（验证码校验通过后进行，避免向未验证方泄露账号状态）。
	// 同一手机号可能有多行（迁移 000015 放号重注册）：活跃行唯一，软删行保留历史。
	phone := pgtype.Text{String: req.Phone, Valid: true}
	if active, err := q.GetActiveUserByPhone(ctx, phone); err == nil {
		// 活跃账号：正常登录
		return s.issueTokenPair(ctx, q, active, deviceID)
	} else if !errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Errorf(codes.Internal, "query active user: %v", err)
	}

	// 无活跃行：查最近一条软删行判定冷静期/放号
	if deleted, err := q.GetLatestDeletedUserByPhone(ctx, phone); err == nil {
		// 已知风险点：「反复注销重注册刷配额」不做服务端防滥用，留待运营规则。
		if remaining := s.coolingRemaining(deleted.DeletedAt.Time); remaining > 0 {
			if !req.ConfirmRestore {
				// 冷静期内可恢复：返回可恢复信号，回滚验证码消费——
				// 用户确认后以同一验证码 confirm_restore=true 重试必须仍能通过。
				// 防爆破语义不减弱：错码 attempts 计数/过期/重发间隔均保持原样。
				if err := q.UnconsumeSmsCode(ctx, code.ID); err != nil {
					return nil, status.Errorf(codes.Internal, "unconsume sms code: %v", err)
				}
				days := int((remaining + 24*time.Hour - 1) / (24 * time.Hour))
				return nil, status.Errorf(codes.FailedPrecondition,
					"ACCOUNT_COOLING: 账号在注销冷静期（剩余 %d 天），确认恢复请重试", days)
			}
			restored, err := s.restoreDeletedUser(ctx, deleted.ID)
			if err != nil {
				return nil, err
			}
			return s.issueTokenPair(ctx, q, restored, deviceID)
		}
		// 超过冷静期：视为放号，落入下方新注册路径（老软删行原样保留）
	} else if !errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Errorf(codes.Internal, "query deleted user: %v", err)
	}

	// 新注册（全新号码 或 超期放号）：建新行
	user, err := q.CreateUserByPhone(ctx, phone)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "create user: %v", err)
	}
	return s.issueTokenPair(ctx, q, user, deviceID)
}

// coolingRemaining 返回冷静期剩余时长；≤0 表示已过冷静期（放号）。
// coolingDays=0 表示无冷静期，注销即放号。
func (s *UserServer) coolingRemaining(deletedAt time.Time) time.Duration {
	if s.coolingDays <= 0 {
		return 0
	}
	return deletedAt.Add(time.Duration(s.coolingDays) * 24 * time.Hour).Sub(time.Now())
}

// ================= RefreshToken（轮换） =================

func (s *UserServer) RefreshToken(ctx context.Context, req *userv1.RefreshTokenRequest) (*userv1.LoginResponse, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Error(codes.Internal, "refresh transaction unavailable")
	}
	defer tx.Rollback(ctx)
	// Serialize rotation with credential changes and account/consent deletion.
	if _, err := tx.Exec(ctx, familyLockSQL); err != nil {
		return nil, status.Error(codes.Internal, "refresh lock unavailable")
	}
	result, err := s.refreshToken(ctx, req, sqlcdb.New(tx))
	if err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Error(codes.Internal, "refresh commit failure")
	}
	return result, nil
}

func (s *UserServer) refreshToken(ctx context.Context, req *userv1.RefreshTokenRequest, q *sqlcdb.Queries) (*userv1.LoginResponse, error) {
	claims, err := s.authMgr.Parse(req.RefreshToken, auth.TokenRefresh)
	if err != nil {
		return nil, status.Error(codes.Unauthenticated, "TOKEN_EXPIRED or invalid: "+err.Error())
	}
	jti, err := uuid.Parse(claims.JTI)
	if err != nil {
		return nil, status.Error(codes.Unauthenticated, "TOKEN_INVALID: missing jti")
	}
	// 轮换原子化（防并发窗口）：先消费——仅未吊销且未过期才置位，
	// 影响行数=1 是继续签发的唯一凭证；并发下同 token 必只有一方胜出，
	// 落败方进入下方错误分类（分类只是提示，安全语义由原子 UPDATE 保证）。
	consumed, err := q.ConsumeRefreshToken(ctx, jti)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "consume refresh token: %v", err)
	}
	if consumed == 0 {
		stored, err := q.GetRefreshToken(ctx, jti)
		switch {
		case errors.Is(err, pgx.ErrNoRows):
			return nil, status.Error(codes.Unauthenticated, "TOKEN_REVOKED: refresh token unknown")
		case err != nil:
			return nil, status.Errorf(codes.Internal, "query refresh token: %v", err)
		case stored.RevokedAt.Valid:
			return nil, status.Error(codes.Unauthenticated, "TOKEN_REVOKED: refresh token 已吊销")
		default:
			return nil, status.Error(codes.Unauthenticated, "TOKEN_EXPIRED: refresh token 已过期")
		}
	}
	user, err := q.GetUserByID(ctx, claims.UserID)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.Unauthenticated, "user not found or deleted")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "load user: %v", err)
	}
	return s.issueTokenPair(ctx, q, user, claims.DeviceID)
}

// ================= Logout =================

func (s *UserServer) Logout(ctx context.Context, _ *userv1.LogoutRequest) (*userv1.LogoutResponse, error) {
	if err := s.checkRecoveryAccess(ctx); err != nil {
		return nil, err
	}
	claims, ok := auth.ClaimsFromContext(ctx)
	if !ok {
		return nil, status.Error(codes.Unauthenticated, "missing authenticated user")
	}
	q := sqlcdb.New(s.pool)
	// access token 不携带 refresh jti（pkg/auth.Issue 仅 refresh 有 jti）：
	// 有 jti 则精确吊销，否则吊销该用户当前设备的全部 refresh token
	if claims.JTI != "" {
		if jti, err := uuid.Parse(claims.JTI); err == nil {
			if err := q.RevokeRefreshToken(ctx, jti); err != nil {
				return nil, status.Errorf(codes.Internal, "revoke token: %v", err)
			}
			return &userv1.LogoutResponse{}, nil
		}
	}
	if err := q.RevokeRefreshTokensByDevice(ctx, sqlcdb.RevokeRefreshTokensByDeviceParams{
		UserID: claims.UserID, DeviceID: claims.DeviceID,
	}); err != nil {
		return nil, status.Errorf(codes.Internal, "revoke device tokens: %v", err)
	}
	return &userv1.LogoutResponse{}, nil
}

// ================= DeleteAccount（用户注销） =================

// DeleteAccount 注销当前账号：软删除（置 users.deleted_at）+ 吊销全部设备的
// refresh token。幂等：重复调用返回成功。注销后 RefreshToken（GetUserByID 过滤
// deleted_at）被拒；Login 走冷静期/放号状态机（见 Login，迁移 000015）。
// 定期物理清除不做，留给运营任务（ARCHITECTURE.md §11.1）。
func (s *UserServer) DeleteAccount(ctx context.Context, _ *userv1.DeleteAccountRequest) (*userv1.DeleteAccountResponse, error) {
	if err := s.checkRecoveryAccess(ctx); err != nil {
		return nil, err
	}
	claims, ok := auth.ClaimsFromContext(ctx)
	if !ok {
		return nil, status.Error(codes.Unauthenticated, "missing authenticated user")
	}
	var avatarKey string
	if cur, err := sqlcdb.New(s.pool).GetUserByID(ctx, claims.UserID); err == nil && cur.AvatarKey.Valid {
		avatarKey = cur.AvatarKey.String
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	if err := revokeFamilyForDeletedUser(ctx, tx, claims.UserID); err != nil {
		return nil, status.Errorf(codes.Internal, "revoke family consent: %v", err)
	}
	if _, err := q.SoftDeleteUser(ctx, claims.UserID); err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Errorf(codes.Internal, "soft delete user: %v", err)
	}
	if avatarKey != "" {
		if err := q.ClearUserAvatarKey(ctx, claims.UserID); err != nil {
			return nil, status.Errorf(codes.Internal, "clear avatar: %v", err)
		}
	}
	if err := q.RevokeRefreshTokensByUser(ctx, claims.UserID); err != nil {
		return nil, status.Errorf(codes.Internal, "revoke user tokens: %v", err)
	}
	// user.deleted 与软删同事务入 outbox；org-svc 消费后挂起班级成员关系（冷静期内可随 user.restored 恢复）
	ev, err := eventbus.NewEvent(eventbus.TopicUserDeleted, map[string]string{"user_id": claims.UserID.String()})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "build event: %v", err)
	}
	if err := outbox.NewPublisher().PublishTx(ctx, tx, eventbus.TopicUserDeleted, claims.UserID.String(), ev); err != nil {
		return nil, status.Errorf(codes.Internal, "publish user.deleted: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	s.deleteAvatarObject(ctx, claims.UserID.String(), avatarKey)
	return &userv1.DeleteAccountResponse{}, nil
}

// restoreDeletedUser 冷静期内恢复账号：清除 deleted_at 并在同事务经 outbox 发布 user.restored，
// org-svc 据此解除班级成员关系的挂起。
func (s *UserServer) restoreDeletedUser(ctx context.Context, id uuid.UUID) (sqlcdb.User, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return sqlcdb.User{}, status.Errorf(codes.Internal, "begin: %v", err)
	}
	defer tx.Rollback(ctx)
	restored, err := sqlcdb.New(tx).RestoreUser(ctx, id)
	if err != nil {
		return sqlcdb.User{}, status.Errorf(codes.Internal, "restore user: %v", err)
	}
	ev, err := eventbus.NewEvent(eventbus.TopicUserRestored, map[string]string{"user_id": id.String()})
	if err != nil {
		return sqlcdb.User{}, status.Errorf(codes.Internal, "build event: %v", err)
	}
	if err := outbox.NewPublisher().PublishTx(ctx, tx, eventbus.TopicUserRestored, id.String(), ev); err != nil {
		return sqlcdb.User{}, status.Errorf(codes.Internal, "publish user.restored: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return sqlcdb.User{}, status.Errorf(codes.Internal, "commit: %v", err)
	}
	return restored, nil
}

// ================= GetMe / UpdateMe =================

func (s *UserServer) GetMe(ctx context.Context, _ *userv1.GetMeRequest) (*userv1.User, error) {
	if err := s.checkRecoveryAccess(ctx); err != nil {
		return nil, err
	}
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	user, err := sqlcdb.New(s.pool).GetUserByID(ctx, uid)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "user not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "get user: %v", err)
	}
	return s.userToProto(ctx, user), nil
}

func (s *UserServer) UpdateMe(ctx context.Context, req *userv1.UpdateMeRequest) (*userv1.User, error) {
	if err := s.checkRecoveryAccess(ctx); err != nil {
		return nil, err
	}
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	if req.Grade != nil && (*req.Grade < 1 || *req.Grade > 12) {
		return nil, status.Error(codes.InvalidArgument, "INVALID_GRADE: 年级范围 1~12")
	}
	if req.AvatarUrl != nil {
		return nil, status.Error(codes.InvalidArgument, "AVATAR_URL_DEPRECATED: 不再接受 avatar_url 写入，请用 /uploads/sts(purpose=avatar) 上传后提交 avatar_key")
	}
	params := sqlcdb.UpdateUserProfileParams{ID: uid}
	if req.Nickname != nil {
		params.Nickname = pgtype.Text{String: *req.Nickname, Valid: true}
	}
	if req.Grade != nil {
		params.Grade = pgtype.Int2{Int16: int16(*req.Grade), Valid: true}
	}
	var oldKey string
	if req.AvatarKey != nil {
		if *req.AvatarKey != "" {
			if err := s.verifyAvatarObject(ctx, uid.String(), *req.AvatarKey); err != nil {
				return nil, err
			}
			params.AvatarKey = pgtype.Text{String: *req.AvatarKey, Valid: true}
		}
		params.SetAvatar = true
		if cur, err := sqlcdb.New(s.pool).GetUserByID(ctx, uid); err == nil && cur.AvatarKey.Valid {
			oldKey = cur.AvatarKey.String
		}
	}
	user, err := sqlcdb.New(s.pool).UpdateUserProfile(ctx, params)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "user not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "update user: %v", err)
	}
	if oldKey != "" && oldKey != user.AvatarKey.String {
		s.deleteAvatarObject(ctx, uid.String(), oldKey)
	}
	return s.userToProto(ctx, user), nil
}

// ================= 辅助 =================

// issueTokenPair 签发令牌对并持久化 refresh token（jti + device_id + expires）。
func (s *UserServer) issueTokenPair(ctx context.Context, q *sqlcdb.Queries, user sqlcdb.User, deviceID uuid.UUID) (*userv1.LoginResponse, error) {
	access, refresh, jti, err := s.authMgr.Issue(user.ID, deviceID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "issue token: %v", err)
	}
	jtiUUID, err := uuid.Parse(jti)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "parse jti: %v", err)
	}
	if err := q.InsertRefreshToken(ctx, sqlcdb.InsertRefreshTokenParams{
		Jti:       jtiUUID,
		UserID:    user.ID,
		DeviceID:  deviceID,
		ExpiresAt: time.Now().Add(auth.DefaultRefreshTTL),
	}); err != nil {
		return nil, status.Errorf(codes.Internal, "store refresh token: %v", err)
	}
	return &userv1.LoginResponse{
		AccessToken:      access,
		AccessTokenTtlS:  int32(auth.AccessTTL().Seconds()),
		RefreshToken:     refresh,
		RefreshTokenTtlS: int32(auth.DefaultRefreshTTL.Seconds()),
		User:             s.userToProto(ctx, user),
	}, nil
}

// generateSmsCode crypto/rand 生成 6 位数字验证码。
func generateSmsCode() (string, error) {
	n, err := rand.Int(rand.Reader, big.NewInt(1000000))
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%06d", n.Int64()), nil
}

// parseDeviceID 解析设备 UUID；为空时生成新设备标识。
func parseDeviceID(s string) (uuid.UUID, error) {
	if s == "" {
		return uuid.New(), nil
	}
	return uuid.Parse(s)
}

// maskPhone 手机号脱敏：138****1234。
func maskPhone(phone string) string {
	if len(phone) != 11 {
		return phone
	}
	return phone[:3] + "****" + phone[7:]
}

func (s *UserServer) userToProto(ctx context.Context, u sqlcdb.User) *userv1.User {
	pb := &userv1.User{
		Id:        u.ID.String(),
		CreatedAt: timestamppb.New(u.CreatedAt),
	}
	if u.Phone.Valid {
		pb.Phone = maskPhone(u.Phone.String)
	}
	if u.Nickname.Valid {
		pb.Nickname = u.Nickname.String
	}
	if u.Grade.Valid {
		pb.Grade = int32(u.Grade.Int16)
	}
	pb.AvatarUrl = s.avatarURL(ctx, u)
	if u.AvatarKey.Valid {
		pb.AvatarKey = u.AvatarKey.String
	}
	return pb
}
