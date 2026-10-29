-- 000005_user_export_tables.up.sql
-- user-svc 认证支撑 + export-svc 任务表（ARCHITECTURE.md §5.1 数据归属）

-- 短信验证码（user-svc）
CREATE TABLE sms_codes (
    id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    phone       VARCHAR(20) NOT NULL,
    code        VARCHAR(6)  NOT NULL,
    expires_at  TIMESTAMPTZ NOT NULL,
    consumed_at TIMESTAMPTZ,
    attempts    INT NOT NULL DEFAULT 0,            -- 防爆破：单码最多试 5 次
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_sms_phone ON sms_codes(phone, created_at DESC);

-- refresh token 轮换与吊销（user-svc，jti 即令牌 ID）
CREATE TABLE refresh_tokens (
    jti        UUID PRIMARY KEY,
    user_id    UUID NOT NULL REFERENCES users(id),
    device_id  UUID NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL,
    revoked_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_refresh_user ON refresh_tokens(user_id) WHERE revoked_at IS NULL;

-- 导出任务（export-svc）
CREATE TABLE export_jobs (
    id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id      UUID NOT NULL REFERENCES users(id),
    type         VARCHAR(20) NOT NULL,             -- WORKBOOK / RETEST_PAPER
    filters      JSONB,
    options      JSONB,
    status       VARCHAR(20) NOT NULL DEFAULT 'PENDING',  -- PENDING/RENDERING/DONE/FAILED
    download_url TEXT,
    page_count   INT,
    error        TEXT,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    finished_at  TIMESTAMPTZ
);
CREATE INDEX idx_export_user ON export_jobs(user_id, created_at DESC);
-- worker 认领（SKIP LOCKED 模式）
CREATE INDEX idx_export_pending ON export_jobs(id) WHERE status = 'PENDING';
