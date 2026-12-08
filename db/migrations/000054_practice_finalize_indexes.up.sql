-- 套卷收尾按 item 探查作答、按状态巡检未完结套卷；此前两者都只能全表扫描。
CREATE INDEX idx_practice_attempts_item ON practice_attempts(item_id);
CREATE INDEX idx_practice_sets_active ON practice_sets(created_at, id)
    WHERE status IN ('READY', 'IN_PROGRESS');
