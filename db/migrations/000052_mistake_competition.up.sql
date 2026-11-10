-- 000052: 错题侧竞赛标签与出处。
-- tags.vocab_code：由 mistake-svc 从 knowledge-svc 竞赛标签词表镜像出的系统标签（user_id IS NULL）的词表 code；
-- tags.stages：该标签适用的学段，客户端按学习者学段过滤；
-- mistakes.provenance：题库出处（赛事、年份、轮次、题号、来源题目修订等），≤4KB；
-- competition_tag_sync_state：镜像任务检查点（单行）。
ALTER TABLE tags
    ADD COLUMN vocab_code VARCHAR(60),
    ADD COLUMN stages TEXT[]
        CHECK (stages IS NULL OR stages <@ ARRAY['primary','junior','senior']::TEXT[]);
CREATE UNIQUE INDEX tags_system_vocab_code ON tags(vocab_code)
    WHERE user_id IS NULL AND vocab_code IS NOT NULL;

ALTER TABLE mistakes
    ADD COLUMN provenance JSONB
        CHECK (provenance IS NULL OR (jsonb_typeof(provenance) = 'object' AND octet_length(provenance::text) <= 4096));

CREATE TABLE competition_tag_sync_state (
    id              SMALLINT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    last_updated_at TIMESTAMPTZ,
    last_id         INTEGER NOT NULL DEFAULT 0,
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    tenant_id       TEXT NOT NULL DEFAULT 'default'
);
INSERT INTO competition_tag_sync_state (id) VALUES (1);
