-- 000001_init.up.sql
-- 基础 schema（对应 ARCHITECTURE.md §6.2 表清单）
-- 设计修正记录：
--   1. review_logs / practice_attempts 主键改用 UUID（客户端生成）——append-only 离线同步要求
--   2. mistake_kps / mistake_tags 增加 deleted_at —— 关联删除也是同步事件（SYNC_PROTOCOL.md §6.1 集合语义）
--   3. 不再建 sync_tombstones 表 —— 被 000002 的 sync_seq 序列内 delete 事件取代
--   4. users 预留 org_id（toB 扩展点，ARCHITECTURE.md §12）

CREATE EXTENSION IF NOT EXISTS "pgcrypto";     -- gen_random_uuid()
CREATE EXTENSION IF NOT EXISTS "pg_trgm";      -- 模糊检索
CREATE EXTENSION IF NOT EXISTS "vector";       -- pgvector，变式题 embedding
-- 中文分词按需启用（需镜像支持）：CREATE EXTENSION zhparser;

-- ========== 枚举 ==========
CREATE TYPE mastery_status AS ENUM ('UNMASTERED', 'REVIEWING', 'MASTERED');
CREATE TYPE ocr_status     AS ENUM ('NONE', 'RECOGNIZING', 'DONE', 'FAILED');
CREATE TYPE review_grade   AS ENUM ('FORGOT', 'FUZZY', 'REMEMBERED');
CREATE TYPE gen_task_status AS ENUM ('PENDING', 'GENERATING', 'VERIFYING', 'DONE', 'FAILED');
CREATE TYPE practice_status AS ENUM ('GENERATING', 'READY', 'IN_PROGRESS', 'FINISHED');
CREATE TYPE kp_edge_type   AS ENUM ('PREREQUISITE', 'RELATED', 'EXTENDS');

-- ========== user-svc ==========
CREATE TABLE users (
    id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    phone        VARCHAR(20) UNIQUE,
    nickname     VARCHAR(50),
    grade        SMALLINT,                       -- 年级 1-12
    avatar_url   TEXT,
    org_id       UUID,                           -- toB 预留（ARCHITECTURE.md §12）
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at   TIMESTAMPTZ
);

-- ========== knowledge-svc ==========
CREATE TABLE subjects (
    id         SMALLINT PRIMARY KEY,
    name       VARCHAR(20) NOT NULL,
    sort_order SMALLINT NOT NULL DEFAULT 0
);

CREATE TABLE knowledge_points (
    id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    subject_id  SMALLINT NOT NULL REFERENCES subjects(id),
    parent_id   BIGINT REFERENCES knowledge_points(id),
    name        VARCHAR(100) NOT NULL,
    level       SMALLINT NOT NULL,               -- 1章 2节 3知识点
    grade_range INT4RANGE,
    summary     TEXT,
    detail      JSONB,                           -- {formulas: [...], examples: [...]}
    sort_order  INT NOT NULL DEFAULT 0
);
CREATE INDEX idx_kp_parent ON knowledge_points(parent_id);

CREATE TABLE knowledge_edges (
    id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    from_kp  BIGINT NOT NULL REFERENCES knowledge_points(id),
    to_kp    BIGINT NOT NULL REFERENCES knowledge_points(id),
    type     kp_edge_type NOT NULL,
    weight   REAL NOT NULL DEFAULT 1.0,
    UNIQUE (from_kp, to_kp, type)
);
CREATE INDEX idx_ke_from ON knowledge_edges(from_kp);
CREATE INDEX idx_ke_to   ON knowledge_edges(to_kp);

-- ========== mistake-svc ==========
CREATE TABLE tags (
    id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id    UUID REFERENCES users(id),        -- NULL = 系统预置
    name       VARCHAR(30) NOT NULL,
    type       VARCHAR(20) NOT NULL DEFAULT 'CAUSE',
    sort_order INT NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE mistakes (
    id            UUID PRIMARY KEY,              -- 客户端生成
    user_id       UUID NOT NULL REFERENCES users(id),
    subject_id    SMALLINT NOT NULL REFERENCES subjects(id),
    content       JSONB NOT NULL,                -- 结构见 openapi.yaml MistakeContent
    mastery       mastery_status NOT NULL DEFAULT 'UNMASTERED',
    ocr_status    ocr_status     NOT NULL DEFAULT 'NONE',
    source        VARCHAR(50),
    difficulty    SMALLINT CHECK (difficulty BETWEEN 1 AND 5),
    search_vector TSVECTOR,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at    TIMESTAMPTZ                    -- 软删除 = 同步 delete 事件
);
CREATE INDEX idx_mistakes_user_subject_time
    ON mistakes(user_id, subject_id, created_at DESC) WHERE deleted_at IS NULL;
CREATE INDEX idx_mistakes_fts ON mistakes USING GIN(search_vector);
CREATE INDEX idx_mistakes_content ON mistakes USING GIN(content jsonb_path_ops);
-- 中文子串检索（pg_trgm）：ILIKE '%kw%' 走三元组索引
CREATE INDEX idx_mistakes_stem_trgm ON mistakes USING GIN((content->>'stem_text') gin_trgm_ops);

CREATE TABLE mistake_kps (
    mistake_id UUID NOT NULL REFERENCES mistakes(id) ON DELETE CASCADE,
    kp_id      BIGINT NOT NULL REFERENCES knowledge_points(id),
    confirmed  BOOLEAN NOT NULL DEFAULT false,   -- false = AI 推荐待确认
    deleted_at TIMESTAMPTZ,                      -- 关联删除 = 同步事件
    PRIMARY KEY (mistake_id, kp_id)
);
CREATE INDEX idx_mkp_kp ON mistake_kps(kp_id) WHERE deleted_at IS NULL;

CREATE TABLE mistake_tags (
    mistake_id UUID NOT NULL REFERENCES mistakes(id) ON DELETE CASCADE,
    tag_id     UUID NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
    deleted_at TIMESTAMPTZ,
    PRIMARY KEY (mistake_id, tag_id)
);

-- ========== review-svc ==========
CREATE TABLE review_plans (
    id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id        UUID NOT NULL REFERENCES users(id),
    mistake_id     UUID NOT NULL REFERENCES mistakes(id) ON DELETE CASCADE,
    next_review_at TIMESTAMPTZ NOT NULL,
    interval_days  DOUBLE PRECISION NOT NULL DEFAULT 1,
    ease_factor    DOUBLE PRECISION NOT NULL DEFAULT 2.5,
    review_count   INT NOT NULL DEFAULT 0,
    lapse_count    INT NOT NULL DEFAULT 0,
    consecutive_remembered INT NOT NULL DEFAULT 0,  -- 复习算法 mastery 推进依据（review_algorithm_test_cases.json）
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (user_id, mistake_id)
);
-- 「今日复习队列」主查询索引（到期条件 now() 不可用于部分索引谓词，用普通索引 + 查询过滤）
CREATE INDEX idx_review_due ON review_plans(user_id, next_review_at);

CREATE TABLE review_logs (
    id          UUID PRIMARY KEY,                -- 客户端生成（append-only 离线同步）
    plan_id     UUID NOT NULL REFERENCES review_plans(id),
    user_id     UUID NOT NULL,
    mistake_id  UUID NOT NULL,
    grade       review_grade NOT NULL,
    duration_ms INT,
    reviewed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_review_logs_time ON review_logs(user_id, reviewed_at);
CREATE INDEX idx_review_logs_mistake ON review_logs(mistake_id, reviewed_at);

-- ========== ocr-svc ==========
CREATE TABLE ocr_tasks (
    id           BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    mistake_id   UUID NOT NULL REFERENCES mistakes(id),
    image_url    TEXT NOT NULL,
    status       VARCHAR(20) NOT NULL DEFAULT 'PENDING',  -- PENDING/PROCESSING/DONE/FAILED
    result       JSONB,
    retry_count  INT NOT NULL DEFAULT 0,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    processed_at TIMESTAMPTZ
);
CREATE INDEX idx_ocr_pending ON ocr_tasks(id) WHERE status = 'PENDING';

-- ========== practice-svc ==========
CREATE TABLE generation_tasks (
    id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id      UUID NOT NULL REFERENCES users(id),
    mistake_id   UUID NOT NULL REFERENCES mistakes(id),
    gen_type     VARCHAR(20) NOT NULL,           -- VARIANT / SAME_KP / TARGETED
    count        SMALLINT NOT NULL DEFAULT 3,
    template_id  VARCHAR(50),
    template_ver INT,
    provider     VARCHAR(30),                    -- 生成方，验证路由排除用（§9.2 交叉验证约束）
    status       gen_task_status NOT NULL DEFAULT 'PENDING',
    error        TEXT,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    finished_at  TIMESTAMPTZ
);
CREATE INDEX idx_gen_pending ON generation_tasks(id) WHERE status = 'PENDING';

CREATE TABLE generated_problems (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    task_id          UUID NOT NULL REFERENCES generation_tasks(id),
    user_id          UUID NOT NULL,
    mistake_id       UUID NOT NULL,
    content          JSONB NOT NULL,             -- 与 mistakes.content 同构
    confidence_score REAL,
    verify_method    VARCHAR(30),                -- CROSS_MODEL / NONE
    status           VARCHAR(20) NOT NULL DEFAULT 'ACTIVE',   -- ACTIVE / FLAGGED / REMOVED
    simhash          BIGINT,
    embedding        VECTOR(1024),
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_gen_problems_mistake ON generated_problems(mistake_id) WHERE status = 'ACTIVE';
CREATE INDEX idx_gen_problems_embedding ON generated_problems USING hnsw (embedding vector_cosine_ops);

CREATE TABLE practice_sets (
    id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id      UUID NOT NULL REFERENCES users(id),
    title        VARCHAR(100),
    source       VARCHAR(20) NOT NULL,           -- MANUAL / SMART / KP
    subject_id   SMALLINT REFERENCES subjects(id),
    status       practice_status NOT NULL DEFAULT 'GENERATING',
    total_count  SMALLINT NOT NULL,
    time_limit_s INT,
    score        REAL,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    finished_at  TIMESTAMPTZ
);
CREATE INDEX idx_practice_sets_user ON practice_sets(user_id, created_at DESC);

CREATE TABLE practice_items (
    id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    set_id     UUID NOT NULL REFERENCES practice_sets(id) ON DELETE CASCADE,
    problem_id UUID NOT NULL REFERENCES generated_problems(id),
    mistake_id UUID NOT NULL,                    -- 冗余：判分回灌用
    seq        SMALLINT NOT NULL,
    UNIQUE (set_id, seq)
);

CREATE TABLE practice_attempts (
    id           UUID PRIMARY KEY,               -- 客户端生成（append-only）
    item_id      UUID NOT NULL REFERENCES practice_items(id),
    problem_id   UUID NOT NULL,
    user_id      UUID NOT NULL,
    user_answer  TEXT,
    is_correct   BOOLEAN,                        -- NULL = LLM 判分中
    graded_by    VARCHAR(20),                    -- AUTO / LLM
    duration_ms  INT,
    reported     BOOLEAN NOT NULL DEFAULT false,
    attempted_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_attempts_user ON practice_attempts(user_id, attempted_at);

CREATE TABLE prompt_templates (
    id      VARCHAR(50) NOT NULL,
    version INT NOT NULL,
    subject_id SMALLINT,
    gen_type VARCHAR(20) NOT NULL,
    content TEXT NOT NULL,
    schema  JSONB,
    enabled BOOLEAN NOT NULL DEFAULT true,
    PRIMARY KEY (id, version)
);

-- ========== llm-gateway ==========
CREATE TABLE llm_usage_logs (
    id             BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id        UUID,
    task_type      VARCHAR(30) NOT NULL,         -- GENERATE / VERIFY / TAG_KP / GRADE / SUGGEST_EDGES
    provider       VARCHAR(30) NOT NULL,
    model          VARCHAR(50) NOT NULL,
    prompt_tokens  INT NOT NULL,
    output_tokens  INT NOT NULL,
    cost_micro_usd BIGINT,                       -- 微美元，整数避免浮点
    latency_ms     INT,
    success        BOOLEAN NOT NULL,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_llm_usage_user ON llm_usage_logs(user_id, created_at);

-- ========== 触发器：updated_at / 全文检索 ==========
CREATE OR REPLACE FUNCTION touch_updated_at() RETURNS trigger AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trg_users_touch    BEFORE UPDATE ON users        FOR EACH ROW EXECUTE FUNCTION touch_updated_at();
CREATE TRIGGER trg_mistakes_touch BEFORE UPDATE ON mistakes     FOR EACH ROW EXECUTE FUNCTION touch_updated_at();
CREATE TRIGGER trg_tags_touch     BEFORE UPDATE ON tags         FOR EACH ROW EXECUTE FUNCTION touch_updated_at();
CREATE TRIGGER trg_plans_touch    BEFORE UPDATE ON review_plans FOR EACH ROW EXECUTE FUNCTION touch_updated_at();

CREATE OR REPLACE FUNCTION mistakes_fts_update() RETURNS trigger AS $$
BEGIN
    NEW.search_vector =
        setweight(to_tsvector('simple', coalesce(NEW.content->>'stem_text','')), 'A') ||
        setweight(to_tsvector('simple', coalesce(NEW.content->>'analysis','')), 'B') ||
        setweight(to_tsvector('simple', coalesce(NEW.source,'')), 'C');
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trg_mistakes_fts
    BEFORE INSERT OR UPDATE OF content, source ON mistakes
    FOR EACH ROW EXECUTE FUNCTION mistakes_fts_update();

-- ========== 统计物化视图（stats-svc 调度刷新） ==========
CREATE MATERIALIZED VIEW mv_kp_weakness AS
SELECT m.user_id,
       mk.kp_id,
       count(*)                                                       AS mistake_count,
       sum(CASE WHEN m.mastery != 'MASTERED' THEN 1 ELSE 0 END)       AS unmastered_count,
       coalesce(sum(rp.lapse_count), 0)                               AS total_lapses
FROM mistakes m
JOIN mistake_kps mk ON mk.mistake_id = m.id AND mk.deleted_at IS NULL
LEFT JOIN review_plans rp ON rp.mistake_id = m.id
WHERE m.deleted_at IS NULL
GROUP BY m.user_id, mk.kp_id;

CREATE UNIQUE INDEX idx_mv_kp_weakness ON mv_kp_weakness(user_id, kp_id);
-- 刷新（pg_cron）：SELECT cron.schedule('refresh_kp_weakness', '*/15 * * * *',
--     $$REFRESH MATERIALIZED VIEW CONCURRENTLY mv_kp_weakness$$);
