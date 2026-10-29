package server

import "time"

// 班级统计防差分的纯规则（无 I/O，便于单测）。设计与残余风险见 ARCHITECTURE.md §12.2「差分防护」。

const (
	// DefaultMinTenureDays 学生入班满多少天才计入聚合统计（ORG_STATS_MIN_TENURE_DAYS）。
	DefaultMinTenureDays = 7
	// DefaultRejoinCooldownDays 退班后多少天内不可重新入班（ORG_REJOIN_COOLDOWN_DAYS）。
	DefaultRejoinCooldownDays = 7
	// DefaultStatsRoundBelow 计入人数低于该值时对「人数类」指标做取整（ORG_STATS_ROUND_BELOW）。
	DefaultStatsRoundBelow = 30
	// DefaultStatsRoundStep 取整步长（ORG_STATS_ROUND_STEP）。
	DefaultStatsRoundStep = 5
	// DefaultStatsSnapshotTTLHours 统计快照有效期（ORG_STATS_SNAPSHOT_TTL_HOURS）：按日冻结。
	DefaultStatsSnapshotTTLHours = 24
)

// tenureCutoff 入班时间不晚于该时刻的学生才计入统计；days<=0 表示不设任期门槛。
func tenureCutoff(now time.Time, days int) time.Time {
	if days <= 0 {
		return now
	}
	return now.Add(-time.Duration(days) * 24 * time.Hour)
}

// cooldownRemaining 退班冷却剩余时长；<=0 表示已可重新入班。days<=0 表示不设冷却。
func cooldownRemaining(leftAt, now time.Time, days int) time.Duration {
	if days <= 0 {
		return 0
	}
	return leftAt.Add(time.Duration(days) * 24 * time.Hour).Sub(now)
}

// roundCount 就近取整到 step 的倍数（半值进位）；step<=1 原样返回。
func roundCount(n, step int) int {
	if step <= 1 || n <= 0 {
		return n
	}
	return (n + step/2) / step * step
}

// shouldRound 小群体（计入人数 < below）才取整。
func shouldRound(cohort, below, step int) bool {
	return step > 1 && cohort < below
}

// snapshotFresh 快照在有效期内：snapshot_at 不晚于 now（容忍时钟回拨视为过期）且未满 ttl。
func snapshotFresh(snapshotAt, now time.Time, ttl time.Duration) bool {
	age := now.Sub(snapshotAt)
	return age >= 0 && age < ttl
}
