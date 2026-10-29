// Package delayqueue 基于 Redis ZSET 的延迟队列。
// 消息队列选型决策：放弃 RocketMQ 的延迟消息能力，改用 Redis ZSET 实现，
// 首要用途是复习提醒推送（review-svc 生产，notification-svc 消费）。
//
// 数据结构：
//   - {prefix}:zset    ZSET，member = 唯一消息 id（如 plan_id），score = 触发时间 Unix 秒
//   - {prefix}:payload HASH，field = 消息 id，value = 业务载荷（避免 ZSET member 过大）
//
// 同一 member 重复 Push 天然覆盖（score/payload 均被替换），即「重排」语义，
// 正好解决复习计划改期：改期只需用同一 plan_id 再 Push 一次。
//
// 原子性取舍：PopDue 用 Lua 脚本把「查到期 + ZREM 认领 + 取/删 payload」原子完成，
// 多实例并发抢同一批消息时只有一方能拿到（ZREM 后另一方的脚本查不到）。
// 返回即认领（at-most-once）：消费者拿到消息后崩溃，消息即丢失，不做处理态/ACK/重投。
// 复习提醒属可丢失场景（用户打开 App 时今日复习队列是天然兜底），
// 以此换取实现与运维的简单。若未来用于不可丢失场景，需加处理态 ZSET + 超时回收。
package delayqueue

import (
	"context"
	"fmt"
	"strconv"
	"time"

	"github.com/redis/go-redis/v9"
)

// ReviewReminderPrefix 复习提醒队列的 key 前缀。
// review-svc（生产）与 notification-svc（消费）共用，两侧必须一致，勿单方修改。
const ReviewReminderPrefix = "dq:review_reminder"

// AssignmentReminderPrefix 作业提醒（截止前提醒 / 截止后教师汇总）队列的 key 前缀。
// org-svc 生产并消费（到期后复核资格再经 outbox 发事件，notification-svc 负责推送）。
const AssignmentReminderPrefix = "dq:assignment_reminder"

// payloadTTL payload HASH key 的兜底 TTL：Push 崩溃留下的孤儿载荷（无对应 score，
// 永不取出）靠它最终回收；每次 Push 刷新（滑动续期），正常消息存续期远小于 7 天。
const payloadTTL = 7 * 24 * time.Hour

// Message 一条到期消息。At 为调度时刻（score），Payload 为业务载荷。
type Message struct {
	Member  string
	At      time.Time
	Payload []byte
}

// cmdable go-redis 命令子集抽象：*redis.Client 直接满足；
// 单元测试用内存 fake 实现，不依赖真实 Redis（miniredis 属新依赖，不引入）。
type cmdable interface {
	ZAdd(ctx context.Context, key string, members ...redis.Z) *redis.IntCmd
	ZCard(ctx context.Context, key string) *redis.IntCmd
	ZScore(ctx context.Context, key, member string) *redis.FloatCmd
	ZRangeWithScores(ctx context.Context, key string, start, stop int64) *redis.ZSliceCmd
	ZRem(ctx context.Context, key string, members ...interface{}) *redis.IntCmd
	HSet(ctx context.Context, key string, values ...interface{}) *redis.IntCmd
	HDel(ctx context.Context, key string, fields ...string) *redis.IntCmd
	Expire(ctx context.Context, key string, expiration time.Duration) *redis.BoolCmd
	Eval(ctx context.Context, script string, keys []string, args ...interface{}) *redis.Cmd
	Del(ctx context.Context, keys ...string) *redis.IntCmd
}

// popScript 原子认领到期消息：ZRANGEBYSCORE ... WITHSCORES 查到期 member 与触发
// 时刻 → ZREM 认领 → 逐个 HGET 载荷 → HDEL 清理，
// 返回 [member1, score1, payload1, member2, score2, payload2, ...]。
// 全程单脚本执行，多实例并发安全（ZREM 后其他实例的脚本查不到这些 member）。
// KEYS[1]=zset key, KEYS[2]=payload hash key, ARGV[1]=now（Unix 秒）, ARGV[2]=limit
const popScript = `
local rows = redis.call('ZRANGEBYSCORE', KEYS[1], '-inf', ARGV[1], 'LIMIT', 0, ARGV[2], 'WITHSCORES')
if #rows == 0 then
  return {}
end
local members = {}
for i = 1, #rows, 2 do
  members[#members+1] = rows[i]
end
redis.call('ZREM', KEYS[1], unpack(members))
local out = {}
for i = 1, #rows, 2 do
  local p = redis.call('HGET', KEYS[2], rows[i])
  if p == false then p = '' end
  out[#out+1] = rows[i]
  out[#out+1] = rows[i+1]
  out[#out+1] = p
end
redis.call('HDEL', KEYS[2], unpack(members))
return out
`

// Queue 一个延迟队列实例（按 prefix 隔离，测试用独立前缀避免污染）。
type Queue struct {
	cli        cmdable
	zsetKey    string
	payloadKey string
}

// New 以 key 前缀构造队列。prefix 建议形如 "dq:业务名"（见 ReviewReminderPrefix）。
func New(cli *redis.Client, prefix string) *Queue {
	return newQueue(cli, prefix)
}

// newQueue 供包内测试以 fake 注入。
func newQueue(cli cmdable, prefix string) *Queue {
	return &Queue{
		cli:        cli,
		zsetKey:    prefix + ":zset",
		payloadKey: prefix + ":payload",
	}
}

// Push 投递/重排消息：member 已存在时覆盖触发时间与载荷（重排语义）。
// 顺序上先写载荷再写 score，保证「score 可见则 payload 必可见」；
// 两次调用之间崩溃会留下孤儿 payload（无对应 score，永不取出），由 payload
// HASH key 的兜底 TTL（payloadTTL，每次 Push 滑动续期）最终回收。
// 与并发 PopDue 竞态（HSet 后 ZAdd 前被抢先按旧 score 认领）概率极低，接受。
func (q *Queue) Push(ctx context.Context, member string, at time.Time, payload []byte) error {
	if member == "" {
		return fmt.Errorf("delayqueue: member 不能为空")
	}
	if err := q.cli.HSet(ctx, q.payloadKey, member, payload).Err(); err != nil {
		return fmt.Errorf("delayqueue: 写载荷失败: %w", err)
	}
	// 兜底 TTL：防孤儿载荷永久滞留；续期失败不致命（日志不可见则靠下次 Push）
	if err := q.cli.Expire(ctx, q.payloadKey, payloadTTL).Err(); err != nil {
		return fmt.Errorf("delayqueue: 设置载荷兜底 TTL 失败: %w", err)
	}
	if err := q.cli.ZAdd(ctx, q.zsetKey, redis.Z{
		Score:  float64(at.Unix()),
		Member: member,
	}).Err(); err != nil {
		return fmt.Errorf("delayqueue: 写调度时间失败: %w", err)
	}
	return nil
}

// PopDue 原子认领所有到期（score <= now）消息，最多 limit 条。
// 返回即认领：消息已从队列删除，消费者崩溃则消息丢失（见包注释取舍说明）。
// Message.At 回填触发时刻（score），供消费方判断延迟/做观测。
func (q *Queue) PopDue(ctx context.Context, now time.Time, limit int) ([]Message, error) {
	if limit <= 0 {
		limit = 100
	}
	res, err := q.cli.Eval(ctx, popScript,
		[]string{q.zsetKey, q.payloadKey}, now.Unix(), limit).Result()
	if err != nil {
		return nil, fmt.Errorf("delayqueue: 认领到期消息失败: %w", err)
	}
	pairs, ok := res.([]interface{})
	if !ok {
		return nil, fmt.Errorf("delayqueue: 脚本返回类型异常 %T", res)
	}
	msgs := make([]Message, 0, len(pairs)/3)
	for i := 0; i+2 < len(pairs); i += 3 {
		member, _ := pairs[i].(string)
		payload, _ := pairs[i+2].(string)
		msgs = append(msgs, Message{Member: member, At: time.Unix(scoreUnix(pairs[i+1]), 0), Payload: []byte(payload)})
	}
	return msgs, nil
}

// scoreUnix 解析脚本返回的 score（真实 Redis 为 bulk string；单测 fake 为字符串数字）。
func scoreUnix(v interface{}) int64 {
	switch n := v.(type) {
	case string:
		i, _ := strconv.ParseInt(n, 10, 64)
		return i
	case int64:
		return n
	}
	return 0
}

// Remove 删除消息（如复习计划被取消）。不存在不算错误。
func (q *Queue) Remove(ctx context.Context, member string) error {
	if err := q.cli.ZRem(ctx, q.zsetKey, member).Err(); err != nil {
		return fmt.Errorf("delayqueue: 删除调度时间失败: %w", err)
	}
	if err := q.cli.HDel(ctx, q.payloadKey, member).Err(); err != nil {
		return fmt.Errorf("delayqueue: 删除载荷失败: %w", err)
	}
	return nil
}

// Peek 查看接下来最早触发的 n 条（不取载荷、不删除），用于观测/调试。
func (q *Queue) Peek(ctx context.Context, limit int) ([]Message, error) {
	if limit <= 0 {
		limit = 100
	}
	zs, err := q.cli.ZRangeWithScores(ctx, q.zsetKey, 0, int64(limit-1)).Result()
	if err != nil {
		return nil, fmt.Errorf("delayqueue: peek 失败: %w", err)
	}
	msgs := make([]Message, 0, len(zs))
	for _, z := range zs {
		member, _ := z.Member.(string)
		msgs = append(msgs, Message{Member: member, At: time.Unix(int64(z.Score), 0)})
	}
	return msgs, nil
}

// Size 队列中待触发消息总数。
func (q *Queue) Size(ctx context.Context) (int64, error) {
	n, err := q.cli.ZCard(ctx, q.zsetKey).Result()
	if err != nil {
		return 0, fmt.Errorf("delayqueue: size 失败: %w", err)
	}
	return n, nil
}
