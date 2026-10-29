-- 000029: 通知偏好与免打扰（notification-svc）。
-- 无记录 = 默认全开、无免打扰。免打扰为用户本地时间 HH:MM + IANA 时区，start>end 表示跨午夜。
CREATE TABLE notification_preferences (
    user_id            UUID PRIMARY KEY,
    review_enabled     BOOLEAN NOT NULL DEFAULT TRUE,
    assignment_enabled BOOLEAN NOT NULL DEFAULT TRUE,
    system_enabled     BOOLEAN NOT NULL DEFAULT TRUE,
    quiet_start        VARCHAR(5),
    quiet_end          VARCHAR(5),
    quiet_timezone     VARCHAR(64),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT notification_preferences_quiet_all_or_none CHECK (
        (quiet_start IS NULL AND quiet_end IS NULL AND quiet_timezone IS NULL)
        OR (quiet_start ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
            AND quiet_end ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
            AND quiet_start <> quiet_end
            AND quiet_timezone IS NOT NULL AND quiet_timezone <> '')
    )
);

-- 免打扰期间被延后的推送：到 deliver_at 由 notification-svc 后台 worker 认领投递。
CREATE TABLE notification_deferred (
    id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id    UUID NOT NULL,
    category   VARCHAR(16) NOT NULL,
    title      TEXT NOT NULL,
    body       TEXT NOT NULL DEFAULT '',
    data       JSONB NOT NULL DEFAULT '{}',
    deliver_at TIMESTAMPTZ NOT NULL,
    expires_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_notification_deferred_due ON notification_deferred (deliver_at);
