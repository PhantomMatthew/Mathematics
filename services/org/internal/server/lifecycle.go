package server

import (
	"context"
	"errors"
	"log"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/org/internal/rbac"
	"github.com/phantommatthew/mathematics/services/org/internal/repo/sqlcdb"
)

// ConsumerName processed_events.consumer 取值（消费组同名）。
const ConsumerName = "org-svc"

// UserEventPayload user.deleted / user.restored 事件载荷（user-svc 经 outbox 与账号状态变更同事务发布）。
type UserEventPayload struct {
	UserID string `json:"user_id"`
}

// 账号生命周期：
//
//	user.deleted  → suspendUser：成员关系/作业行挂起（suspended_at，对读写不可见、可逆），
//	                唯一 ORG_ADMIN 触发孤儿组织处理（晋升继任教师，否则归档组织及班级）。
//	user.restored → restoreUser：解除挂起；因无管理员被动归档的组织还原；已晋升继任者时原管理员以 TEACHER 回归。
//	冷静期届满    → purgeUser：物理删除成员行、匿名化作业行（不可逆，仅 sweeper/内部 RPC 触发）。
//
// users.deleted_at 是账号状态的唯一真相：事件处理前先回读，过期/乱序事件不会误挂起或误恢复；
// sweeper 周期性按 users 表对账，覆盖事件丢失 / 未配置 Kafka 的场景。

// suspendUser 挂起用户的一切成员关系（幂等）。调用方负责事务。
func suspendUser(ctx context.Context, tx pgx.Tx, user uuid.UUID) error {
	tq := sqlcdb.New(tx)
	orgs, err := tq.ListActiveAdminOrgsOfUser(ctx, user)
	if err != nil {
		return err
	}
	for _, orgID := range orgs {
		// 锁组织行串行化同一组织的并发挂起/恢复/角色变更
		if _, err := tq.LockOrg(ctx, orgID); err != nil {
			return err
		}
		others, err := tq.CountOtherActiveAdmins(ctx, sqlcdb.CountOtherActiveAdminsParams{OrgID: orgID, UserID: user})
		if err != nil {
			return err
		}
		if others > 0 {
			continue
		}
		succ, err := tq.FindSuccessorTeacher(ctx, sqlcdb.FindSuccessorTeacherParams{OrgID: orgID, UserID: user})
		switch {
		case err == nil:
			if err := tq.PromoteOrgAdmin(ctx, sqlcdb.PromoteOrgAdminParams{OrgID: orgID, UserID: succ}); err != nil {
				return err
			}
			// 恢复后回归为 TEACHER，不抢回已交接的管理权
			if err := tq.SetOrgMemberRestoreRole(ctx, sqlcdb.SetOrgMemberRestoreRoleParams{
				OrgID: orgID, UserID: user, RestoreRole: pgText(rbac.Teacher)}); err != nil {
				return err
			}
		case errors.Is(err, pgx.ErrNoRows):
			if err := tq.ArchiveOrgNoAdmin(ctx, orgID); err != nil {
				return err
			}
			if err := tq.ArchiveOrgClassesNoAdmin(ctx, orgID); err != nil {
				return err
			}
		default:
			return err
		}
	}
	if _, err := tq.SuspendClassMembersByUser(ctx, user); err != nil {
		return err
	}
	if _, err := tq.SuspendOrgMembersByUser(ctx, user); err != nil {
		return err
	}
	return tq.SuspendAssignmentsByUser(ctx, pgUUID(user))
}

// restoreUser 解除挂起并还原因其注销而被动归档的组织（幂等）。
func restoreUser(ctx context.Context, tx pgx.Tx, user uuid.UUID) error {
	tq := sqlcdb.New(tx)
	orgs, err := tq.ListOrgIDsOfUser(ctx, user)
	if err != nil {
		return err
	}
	for _, orgID := range orgs { // 与 suspendUser 相同的「先锁组织」顺序，避免死锁
		if _, err := tq.LockOrg(ctx, orgID); err != nil {
			return err
		}
	}
	if _, err := tq.UnsuspendClassMembersByUser(ctx, user); err != nil {
		return err
	}
	if _, err := tq.UnsuspendOrgMembersByUser(ctx, user); err != nil {
		return err
	}
	if err := tq.UnsuspendAssignmentsByUser(ctx, pgUUID(user)); err != nil {
		return err
	}
	archived, err := tq.ListNoAdminOrgsOfAdmin(ctx, user)
	if err != nil {
		return err
	}
	for _, orgID := range archived {
		if err := tq.UnarchiveOrgNoAdmin(ctx, orgID); err != nil {
			return err
		}
		if err := tq.UnarchiveOrgClassesNoAdmin(ctx, orgID); err != nil {
			return err
		}
	}
	return nil
}

// purgeUser 不可逆清除：先走一遍挂起（保证孤儿组织已处理），再删成员行、匿名化作业行。
func purgeUser(ctx context.Context, tx pgx.Tx, user uuid.UUID) (classes, orgs int64, err error) {
	if err := suspendUser(ctx, tx, user); err != nil {
		return 0, 0, err
	}
	tq := sqlcdb.New(tx)
	if err := tq.AnonymizeAssignmentsByUser(ctx, pgUUID(user)); err != nil {
		return 0, 0, err
	}
	if err := tq.DeleteClassDeparturesByUser(ctx, user); err != nil {
		return 0, 0, err
	}
	if classes, err = tq.DeleteClassMembersByUser(ctx, user); err != nil {
		return 0, 0, err
	}
	if orgs, err = tq.DeleteOrgMembersByUser(ctx, user); err != nil {
		return 0, 0, err
	}
	return classes, orgs, nil
}

// coolingExpired deletedAt 起算冷静期是否已满；coolingDays<=0 表示无冷静期（注销即定稿）。
func (s *OrgServer) coolingExpired(deletedAt time.Time, now time.Time) bool {
	if s.coolingDays <= 0 {
		return true
	}
	return !deletedAt.Add(time.Duration(s.coolingDays) * 24 * time.Hour).After(now)
}

// applyAccountState 依 users.deleted_at 对账单个用户：已注销 → 冷静期内挂起 / 届满清除；已恢复 → 解除挂起。
func (s *OrgServer) applyAccountState(ctx context.Context, tx pgx.Tx, user uuid.UUID, now time.Time) error {
	deletedAt, err := sqlcdb.New(tx).GetUserDeletedAt(ctx, user)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil // 用户行不存在，没有可对账的依据
	}
	if err != nil {
		return err
	}
	switch {
	case !deletedAt.Valid:
		return restoreUser(ctx, tx, user)
	case s.coolingExpired(deletedAt.Time, now):
		_, _, err = purgeUser(ctx, tx, user)
		return err
	default:
		return suspendUser(ctx, tx, user)
	}
}

// PurgeUserMemberships 内部 RPC（仅 internal 令牌）：无视冷静期的强制清除（运营/合规补偿用）。
func (s *OrgServer) PurgeUserMemberships(ctx context.Context, req *orgv1.PurgeUserMembershipsRequest) (*orgv1.PurgeUserMembershipsResponse, error) {
	id, err := parseID(req.UserId, "user_id")
	if err != nil {
		return nil, err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, errInternal("begin", err)
	}
	defer tx.Rollback(ctx)
	c, o, err := purgeUser(ctx, tx, id)
	if err != nil {
		return nil, errInternal("purge memberships", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, errInternal("commit", err)
	}
	return &orgv1.PurgeUserMembershipsResponse{ClassMemberships: int32(c), OrgMemberships: int32(o)}, nil
}

// HandleUserDeleted 消费 user.deleted。
func (s *OrgServer) HandleUserDeleted(ctx context.Context, e eventbus.Event) error {
	return s.handleUserEvent(ctx, e)
}

// HandleUserRestored 消费 user.restored（冷静期内恢复账号）。
func (s *OrgServer) HandleUserRestored(ctx context.Context, e eventbus.Event) error {
	return s.handleUserEvent(ctx, e)
}

// handleUserEvent processed_events 去重 + 按 users 表当前状态对账（事件本身只提供 user_id，
// 因此乱序/重复/过期事件都收敛到同一结果）。坏消息记日志跳过（重投无意义）。
func (s *OrgServer) handleUserEvent(ctx context.Context, e eventbus.Event) error {
	var p UserEventPayload
	if err := e.DecodePayload(&p); err != nil {
		log.Printf("org consumer: 无法解析的 payload（跳过） event=%s: %v", e.ID, err)
		return nil
	}
	uid, err := uuid.Parse(p.UserID)
	if err != nil {
		log.Printf("org consumer: 非法 user_id（跳过） event=%s user_id=%q", e.ID, p.UserID)
		return nil
	}
	eid, err := uuid.Parse(e.ID)
	if err != nil {
		log.Printf("org consumer: 非法 event_id（跳过） event=%q", e.ID)
		return nil
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if _, err := sqlcdb.New(tx).MarkEventProcessed(ctx, sqlcdb.MarkEventProcessedParams{EventID: eid, Consumer: ConsumerName}); errors.Is(err, pgx.ErrNoRows) {
		return nil // 重复事件
	} else if err != nil {
		return err
	}
	if err := s.applyAccountState(ctx, tx, uid, time.Now()); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// RunSweeper 兜底对账：周期性按 users 表状态挂起 / 清除 / 恢复（无 Kafka 或事件丢失时）。
func (s *OrgServer) RunSweeper(ctx context.Context, every time.Duration) {
	t := time.NewTicker(every)
	defer t.Stop()
	for {
		s.SweepOnce(ctx)
		s.SweepRemindersOnce(ctx)
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

// SweepOnce 执行一轮对账。
func (s *OrgServer) SweepOnce(ctx context.Context) {
	q := sqlcdb.New(s.pool)
	now := time.Now()
	cutoff := now
	if s.coolingDays > 0 {
		cutoff = now.Add(-time.Duration(s.coolingDays) * 24 * time.Hour)
	}
	if _, err := q.DeleteExpiredClassDepartures(ctx, now.Add(-time.Duration(s.rejoinCooldown)*24*time.Hour)); err != nil {
		log.Printf("org sweeper: expire departures: %v", err)
	}
	ids := map[uuid.UUID]struct{}{}
	deleted, err := q.ListDeletedUsersWithMemberships(ctx, pgtype.Timestamptz{Time: cutoff, Valid: true})
	if err != nil {
		log.Printf("org sweeper: list deleted: %v", err)
	}
	for _, d := range deleted {
		ids[d.ID] = struct{}{}
	}
	restored, err := q.ListRestoredUsersWithSuspended(ctx)
	if err != nil {
		log.Printf("org sweeper: list restored: %v", err)
	}
	for _, id := range restored {
		ids[id] = struct{}{}
	}
	for id := range ids {
		if err := s.reconcileUser(ctx, id, now); err != nil {
			log.Printf("org sweeper: reconcile %s: %v", id, err)
		}
	}
}

func (s *OrgServer) reconcileUser(ctx context.Context, id uuid.UUID, now time.Time) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if err := s.applyAccountState(ctx, tx, id, now); err != nil {
		return err
	}
	return tx.Commit(ctx)
}
