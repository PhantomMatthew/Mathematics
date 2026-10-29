-- 000024: 班级/教师端（V4 toB，org-svc）——组织、班级、成员角色、邀请码、作业。
-- 角色全部落库（不进 JWT）：每次请求由 org-svc 查成员关系做 RBAC。
-- 这是「班级级 RBAC」，不是共享实例多租户隔离（ARCHITECTURE.md §12）；
-- 各表 tenant_id 仅占位。用户相关列不加 FK 到 users：注销清理走匿名化，
-- 且为日后物理清除 users 行留出余地。

CREATE TABLE orgs (
    id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name       VARCHAR(100) NOT NULL,
    org_type   TEXT NOT NULL DEFAULT 'SCHOOL' CHECK (org_type IN ('SCHOOL', 'INSTITUTION')),
    created_by UUID NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ,
    tenant_id  TEXT NOT NULL DEFAULT 'default'
);

-- 组织级成员：ORG_ADMIN / TEACHER / STUDENT（学生入班时自动落 STUDENT）
CREATE TABLE org_members (
    org_id    UUID NOT NULL REFERENCES orgs(id) ON DELETE CASCADE,
    user_id   UUID NOT NULL,
    role      TEXT NOT NULL CHECK (role IN ('ORG_ADMIN', 'TEACHER', 'STUDENT')),
    joined_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    tenant_id TEXT NOT NULL DEFAULT 'default',
    PRIMARY KEY (org_id, user_id)
);
CREATE INDEX idx_org_members_user ON org_members(user_id);

CREATE TABLE classes (
    id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id                UUID NOT NULL REFERENCES orgs(id) ON DELETE CASCADE,
    name                  VARCHAR(100) NOT NULL,
    grade                 SMALLINT CHECK (grade BETWEEN 1 AND 12),
    subject_id            SMALLINT REFERENCES subjects(id),
    -- 班级级开关：默认仅聚合统计；开启后仍需学生逐人同意才可看错题内容
    allow_mistake_detail  BOOLEAN NOT NULL DEFAULT false,
    created_by            UUID NOT NULL,
    created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
    archived_at           TIMESTAMPTZ,
    tenant_id             TEXT NOT NULL DEFAULT 'default'
);
CREATE INDEX idx_classes_org ON classes(org_id);

CREATE TABLE class_members (
    class_id             UUID NOT NULL REFERENCES classes(id) ON DELETE CASCADE,
    org_id               UUID NOT NULL REFERENCES orgs(id) ON DELETE CASCADE,
    user_id              UUID NOT NULL,
    role                 TEXT NOT NULL CHECK (role IN ('TEACHER', 'STUDENT')),
    joined_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- 入班即同意向老师共享学习统计（聚合 + 作业成绩）；STUDENT 必填，退班即撤销（行删除）
    stats_consent_at     TIMESTAMPTZ,
    -- 学生另行同意向老师开放错题内容（需班级 allow_mistake_detail 同时开启才生效）
    share_mistake_detail BOOLEAN NOT NULL DEFAULT false,
    invite_id            UUID,
    tenant_id            TEXT NOT NULL DEFAULT 'default',
    PRIMARY KEY (class_id, user_id),
    CHECK (role <> 'STUDENT' OR stats_consent_at IS NOT NULL)
);
CREATE INDEX idx_class_members_user ON class_members(user_id);

-- class_id 为空 = 组织级邀请（仅 TEACHER 角色）
CREATE TABLE invite_codes (
    id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    code       TEXT NOT NULL UNIQUE,
    org_id     UUID NOT NULL REFERENCES orgs(id) ON DELETE CASCADE,
    class_id   UUID REFERENCES classes(id) ON DELETE CASCADE,
    role       TEXT NOT NULL CHECK (role IN ('TEACHER', 'STUDENT')),
    max_uses   INT NOT NULL CHECK (max_uses > 0),
    use_count  INT NOT NULL DEFAULT 0,
    expires_at TIMESTAMPTZ NOT NULL,
    revoked_at TIMESTAMPTZ,
    created_by UUID NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    tenant_id  TEXT NOT NULL DEFAULT 'default',
    CHECK (class_id IS NOT NULL OR role = 'TEACHER')
);
CREATE INDEX idx_invite_codes_class ON invite_codes(class_id);
CREATE INDEX idx_invite_codes_org ON invite_codes(org_id);

CREATE TABLE invite_redemptions (
    invite_id   UUID NOT NULL REFERENCES invite_codes(id) ON DELETE CASCADE,
    user_id     UUID NOT NULL,
    redeemed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (invite_id, user_id)
);

CREATE TABLE assignments (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    class_id    UUID NOT NULL REFERENCES classes(id) ON DELETE CASCADE,
    org_id      UUID NOT NULL REFERENCES orgs(id) ON DELETE CASCADE,
    title       VARCHAR(100) NOT NULL,
    kp_id       BIGINT NOT NULL REFERENCES knowledge_points(id),
    per_mistake SMALLINT NOT NULL DEFAULT 2 CHECK (per_mistake BETWEEN 1 AND 5),
    time_limit_s INT,
    due_at      TIMESTAMPTZ,
    created_by  UUID NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    tenant_id   TEXT NOT NULL DEFAULT 'default'
);
CREATE INDEX idx_assignments_class ON assignments(class_id, created_at DESC);

-- 每个学生一行；practice_set_id 指向 practice-svc 为该学生建的套卷（完成度/得分只读
-- practice_sets）。学生退班/注销时匿名化：user_id、practice_set_id 置空，
-- 仅保留 status 供老师历史完成率统计。
CREATE TABLE assignment_students (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    assignment_id   UUID NOT NULL REFERENCES assignments(id) ON DELETE CASCADE,
    user_id         UUID,
    practice_set_id UUID,
    status          TEXT NOT NULL CHECK (status IN ('ASSIGNED', 'FAILED')),
    fail_code       TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    anonymized_at   TIMESTAMPTZ
);
CREATE UNIQUE INDEX idx_assignment_students_user ON assignment_students(assignment_id, user_id) WHERE user_id IS NOT NULL;
CREATE INDEX idx_assignment_students_user_only ON assignment_students(user_id) WHERE user_id IS NOT NULL;
