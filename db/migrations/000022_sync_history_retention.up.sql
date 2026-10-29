-- 同步历史保留（SYNC_PROTOCOL.md §8.2）：
-- 1) 清理水位检查点：定期记录各域序列的 head（在同步屏障下读取，head 之前的 seq 均已提交）。
--    清理边界只取「早于保留期的检查点」的 head，保证保留期内有拉取的客户端 cursor ≥ 边界，不会误报 410。
-- 2) tombstone 物理清理的部分索引。
CREATE TABLE sync_retention_checkpoints (
    scope       TEXT        NOT NULL REFERENCES sync_retention(scope),
    head_seq    BIGINT      NOT NULL CHECK (head_seq >= 0),
    recorded_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    tenant_id   TEXT        NOT NULL DEFAULT 'default',
    PRIMARY KEY (scope, recorded_at)
);

CREATE INDEX idx_mistakes_tombstone_seq ON mistakes(sync_seq) WHERE deleted_at IS NOT NULL;
CREATE INDEX idx_tags_tombstone_seq ON tags(sync_seq) WHERE deleted_at IS NOT NULL;
CREATE INDEX idx_mistake_kps_tombstone_seq ON mistake_kps(sync_seq) WHERE deleted_at IS NOT NULL;
CREATE INDEX idx_mistake_tags_tombstone_seq ON mistake_tags(sync_seq) WHERE deleted_at IS NOT NULL;

-- ops 面：举报题 / 判分死信列表
CREATE INDEX idx_gen_problems_flagged ON generated_problems(created_at) WHERE status = 'FLAGGED';
CREATE INDEX idx_practice_attempts_dead_letter ON practice_attempts(attempted_at) WHERE graded_by = 'REVIEW';
