CREATE TABLE learning_report_subscriptions (
    user_id UUID PRIMARY KEY REFERENCES learning_analytics_preferences(user_id) ON DELETE CASCADE,
    weekly BOOLEAN NOT NULL DEFAULT false,
    monthly BOOLEAN NOT NULL DEFAULT false,
    time_zone TEXT NOT NULL DEFAULT 'UTC' CHECK (length(time_zone) BETWEEN 1 AND 100),
    revision BIGINT NOT NULL DEFAULT 0 CHECK (revision >= 0),
    weekly_next TIMESTAMPTZ,
    monthly_next TIMESTAMPTZ,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX learning_report_weekly_due ON learning_report_subscriptions(weekly_next) WHERE weekly;
CREATE INDEX learning_report_monthly_due ON learning_report_subscriptions(monthly_next) WHERE monthly;

-- Store windows, not copies of source answers or cached authorization decisions.
-- Payloads are rebuilt on every authorized read.
CREATE TABLE learning_reports (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES learning_analytics_preferences(user_id) ON DELETE CASCADE,
    period TEXT NOT NULL CHECK (period IN ('weekly','monthly')),
    time_zone TEXT NOT NULL,
    window_start TIMESTAMPTZ NOT NULL,
    window_end TIMESTAMPTZ NOT NULL CHECK (window_end > window_start),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    UNIQUE(user_id,period,window_start,window_end)
);
CREATE INDEX learning_reports_owner ON learning_reports(user_id,id);
CREATE INDEX learning_reports_retention ON learning_reports(created_at);
CREATE INDEX learning_analytics_feedback_retention ON learning_analytics_feedback(created_at);

CREATE TABLE learning_report_notifications (
    report_id UUID PRIMARY KEY REFERENCES learning_reports(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    deliver_after TIMESTAMPTZ NOT NULL,
    delivered_at TIMESTAMPTZ,
    dropped BOOLEAN NOT NULL DEFAULT false
);
CREATE INDEX learning_report_notifications_due ON learning_report_notifications(deliver_after)
    WHERE delivered_at IS NULL AND NOT dropped;
CREATE INDEX learning_report_notifications_frequency ON learning_report_notifications(user_id,delivered_at);

CREATE FUNCTION erase_optional_learning_reports() RETURNS trigger AS $$
BEGIN
    IF NOT NEW.enabled THEN
        DELETE FROM learning_reports WHERE user_id=NEW.user_id;
        DELETE FROM learning_analytics_feedback WHERE user_id=NEW.user_id;
        -- Materialize a tombstone even if a revision-0 subscription update was
        -- read/prepared but has not reached the server before withdrawal.
        INSERT INTO learning_report_subscriptions(user_id,revision) VALUES(NEW.user_id,1)
        ON CONFLICT(user_id) DO UPDATE SET weekly=false,monthly=false,time_zone='UTC',weekly_next=NULL,monthly_next=NULL,
            revision=learning_report_subscriptions.revision+1,updated_at=clock_timestamp();
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;
CREATE TRIGGER learning_analytics_disable AFTER INSERT OR UPDATE OF enabled ON learning_analytics_preferences
    FOR EACH ROW EXECUTE FUNCTION erase_optional_learning_reports();
