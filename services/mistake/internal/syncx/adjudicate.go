// Package syncx 实现同步协议的纯逻辑部分（SYNC_PROTOCOL.md v1.0 §4/§6）。
// 与 DB 无关，便于单测；gRPC 处理器负责事务与落库。
package syncx

import "time"

// ClockSkewTolerance bounds future timestamps; offline edits may be arbitrarily old.
const ClockSkewTolerance = 5 * time.Minute

type Verdict int

const (
	VerdictApply    Verdict = iota // 应用客户端变更（create/update/delete）
	VerdictConflict                // 服务端版本胜出，返回 server_version
	VerdictNoop                    // 删除不存在的实体等空操作，视为 applied
)

// Adjudicate 实体级 LWW 裁决（§6.1 mistake/tag 行）。
//
//	serverExists: 服务端是否存在该实体（含软删）
//	serverDeleted: 服务端记录是否已软删（tombstone 也参与裁决，支持复活判定）
//	serverUpdatedAt / clientUpdatedAt: LWW 比较依据
//	serverNow: 服务端当前时间，用于时钟异常检测
func Adjudicate(serverExists, serverDeleted bool, serverUpdatedAt, clientUpdatedAt, serverNow time.Time, op string, sequences ...int64) Verdict {
	// Older timestamps can be legitimate offline edits, not clock skew.
	if clientUpdatedAt.Sub(serverNow) > ClockSkewTolerance {
		return VerdictConflict
	}

	if !serverExists {
		if op == "delete" {
			return VerdictNoop // 删除一个服务端没有的实体
		}
		return VerdictApply
	}
	if len(sequences) == 2 && sequences[1] > 0 && sequences[1] == sequences[0] {
		return VerdictApply
	}

	if serverDeleted {
		// 服务端已是 tombstone：客户端带来更新的内容则复活，否则维持删除
		if op != "delete" && clientUpdatedAt.After(serverUpdatedAt) {
			return VerdictApply
		}
		return VerdictNoop
	}

	// 常规 LWW：平局取服务端
	if clientUpdatedAt.After(serverUpdatedAt) {
		return VerdictApply
	}
	return VerdictConflict
}
