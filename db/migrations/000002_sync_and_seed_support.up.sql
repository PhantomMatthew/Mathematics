-- 000002_sync_and_seed_support.up.sql
-- v1.1 补丁：同步协议支撑（SYNC_PROTOCOL.md §3.2/§4.3）+ 种子数据支撑（SEED_FORMAT.md §7）
-- 微服务架构下按服务 schema 执行；此处按属主服务分节，部署时拆分或在对应 schema 下执行。

-- ============================================================
-- mistake-svc（scope: user_data）
-- ============================================================
CREATE SEQUENCE IF NOT EXISTS mistake_sync_seq;

ALTER TABLE mistakes      ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT nextval('mistake_sync_seq');
ALTER TABLE tags          ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT nextval('mistake_sync_seq');
ALTER TABLE mistake_kps   ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT nextval('mistake_sync_seq');
ALTER TABLE mistake_tags  ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT nextval('mistake_sync_seq');

-- pull 主查询索引：按用户扫序列（含软删，delete 事件也在序列里）
CREATE INDEX idx_mistakes_sync_seq     ON mistakes(user_id, sync_seq);
CREATE INDEX idx_tags_sync_seq         ON tags(user_id, sync_seq);
CREATE INDEX idx_mistake_kps_sync_seq  ON mistake_kps(sync_seq);      -- 经 mistake 反查 user
CREATE INDEX idx_mistake_tags_sync_seq ON mistake_tags(sync_seq);

-- 存量数据回填：按创建时间顺序补 seq，保证与客户端已见数据顺序一致
WITH ordered AS (
    SELECT id, ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY created_at, id) AS rn
    FROM mistakes
)
UPDATE mistakes m SET sync_seq = (SELECT rn FROM ordered WHERE id = m.id);
SELECT setval('mistake_sync_seq', (SELECT coalesce(max(sync_seq), 0) + 1 FROM mistakes));

-- 每次写都刷新 sync_seq（UPDATE 触发；INSERT 靠 DEFAULT）
CREATE OR REPLACE FUNCTION bump_sync_seq() RETURNS trigger AS $$
BEGIN
    NEW.sync_seq = nextval(TG_ARGV[0]);
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trg_mistakes_seq BEFORE UPDATE ON mistakes
    FOR EACH ROW EXECUTE FUNCTION bump_sync_seq('mistake_sync_seq');
CREATE TRIGGER trg_tags_seq BEFORE UPDATE ON tags
    FOR EACH ROW EXECUTE FUNCTION bump_sync_seq('mistake_sync_seq');

-- push 幂等表（每个接收 push 的服务各建一张：mistake-svc / review-svc / practice-svc）
CREATE TABLE processed_mutations (
    mutation_id UUID PRIMARY KEY,
    user_id     UUID NOT NULL,
    applied_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    result      JSONB NOT NULL
);
CREATE INDEX idx_processed_mutations_cleanup ON processed_mutations(applied_at);
-- 清理策略：applied_at < now() - INTERVAL '30 days' 定期删除（pg_cron）

-- ============================================================
-- review-svc（scope: review_data）
-- ============================================================
CREATE SEQUENCE IF NOT EXISTS review_sync_seq;

ALTER TABLE review_plans ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT nextval('review_sync_seq');
ALTER TABLE review_logs  ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT nextval('review_sync_seq');

CREATE INDEX idx_review_plans_sync_seq ON review_plans(user_id, sync_seq);
CREATE INDEX idx_review_logs_sync_seq  ON review_logs(user_id, sync_seq);

CREATE TRIGGER trg_review_plans_seq BEFORE UPDATE ON review_plans
    FOR EACH ROW EXECUTE FUNCTION bump_sync_seq('review_sync_seq');

-- ============================================================
-- practice-svc（scope: practice_data）
-- 注：practice_attempts 也需要 sync_seq —— LLM 判分在服务端更新 is_correct 后要能下行
-- ============================================================
CREATE SEQUENCE IF NOT EXISTS practice_sync_seq;

ALTER TABLE generated_problems ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT nextval('practice_sync_seq');
ALTER TABLE practice_sets      ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT nextval('practice_sync_seq');
ALTER TABLE practice_items     ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT nextval('practice_sync_seq');
ALTER TABLE practice_attempts  ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT nextval('practice_sync_seq');

CREATE INDEX idx_gen_problems_sync_seq ON generated_problems(user_id, sync_seq);
CREATE INDEX idx_practice_sets_sync_seq ON practice_sets(user_id, sync_seq);
CREATE INDEX idx_practice_attempts_sync_seq ON practice_attempts(user_id, sync_seq);

CREATE TRIGGER trg_practice_sets_seq BEFORE UPDATE ON practice_sets
    FOR EACH ROW EXECUTE FUNCTION bump_sync_seq('practice_sync_seq');
CREATE TRIGGER trg_practice_attempts_seq BEFORE UPDATE ON practice_attempts
    FOR EACH ROW EXECUTE FUNCTION bump_sync_seq('practice_sync_seq');
CREATE TRIGGER trg_gen_problems_seq BEFORE UPDATE ON generated_problems
    FOR EACH ROW EXECUTE FUNCTION bump_sync_seq('practice_sync_seq');

-- ============================================================
-- knowledge-svc（scope: catalog，全局版本号制）+ 种子数据支撑
-- ============================================================
ALTER TABLE knowledge_points
    ADD COLUMN code       VARCHAR(50) UNIQUE,          -- SEED_FORMAT.md §5；存量回填后改 NOT NULL
    ADD COLUMN deprecated BOOLEAN NOT NULL DEFAULT false;

ALTER TABLE knowledge_edges
    ADD COLUMN source      VARCHAR(20) NOT NULL DEFAULT 'MANUAL',   -- MANUAL | LLM_SUGGESTED
    ADD COLUMN reviewed    BOOLEAN NOT NULL DEFAULT true,
    ADD COLUMN reviewed_by VARCHAR(50);

-- C 端查询过滤未审核边
CREATE INDEX idx_ke_to_reviewed   ON knowledge_edges(to_kp)   WHERE reviewed;
CREATE INDEX idx_ke_from_reviewed ON knowledge_edges(from_kp) WHERE reviewed;

-- catalog 全局版本（种子导入 apply 成功 +1，客户端 catalog 域按此重同步）
CREATE TABLE catalog_meta (
    id          SMALLINT PRIMARY KEY DEFAULT 1 CHECK (id = 1),  -- 单行表
    version     BIGINT NOT NULL DEFAULT 1,
    description TEXT,
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
INSERT INTO catalog_meta (id, version) VALUES (1, 1);

-- ============================================================
-- notification-svc
-- ============================================================
CREATE TABLE push_tokens (
    id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id    UUID NOT NULL,
    device_id  UUID NOT NULL,
    platform   VARCHAR(10) NOT NULL,                 -- ios / android / macos / windows / fcm_ios
    token      TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (device_id, platform)
);

-- ============================================================
-- 所有服务：Outbox（ARCHITECTURE.md §5.3，每服务 schema 各建一张）
-- ============================================================
CREATE TABLE outbox_events (
    id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id     UUID NOT NULL UNIQUE,               -- 消费方幂等键
    event_type   VARCHAR(60) NOT NULL,               -- mistake.created / practice.graded ...
    payload      JSONB NOT NULL,
    trace_id     VARCHAR(64),
    occurred_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    published_at TIMESTAMPTZ                         -- NULL = 待 relay 投递
);
CREATE INDEX idx_outbox_pending ON outbox_events(id) WHERE published_at IS NULL;

-- 消费方幂等表（每个消费服务各建一张）
CREATE TABLE processed_events (
    event_id     UUID PRIMARY KEY,
    consumer     VARCHAR(60) NOT NULL,
    processed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
