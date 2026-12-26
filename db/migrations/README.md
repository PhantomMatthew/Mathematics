# db/migrations 迁移约定

迁移文件命名 `NNNNNN_<name>.up.sql` / `.down.sql`，编号从 000001 起按序递增。

## 应用顺序与 down 迁移的隐式契约

- **up 迁移按文件名字典序重放**。`scripts/devstack.sh` 的 dev 迁移用
  `schema_migrations` 表（`version text PRIMARY KEY`，取文件名去掉 `.up.sql`）
  逐版本记录已应用的迁移：新文件对存量 dev 库也会被检出并应用，不再以
  「表已存在」整体跳过。新增迁移只需放入本目录，无需改脚本。
- **down 迁移依赖同一字典序契约**：回滚按字典序**逆序**逐个执行 down 文件，
  每个 down 必须与对应 up 严格互逆（含 `CREATE TYPE` / 枚举值等不可重复对象）。
  这是隐式契约——没有迁移框架强约束，靠评审把关；不要跨迁移复用对象定义。
- 迁移脚本要求可单独以 `psql -v ON_ERROR_STOP=1` 应用；devstack 在无 pgvector
  扩展的镜像上会以 sed 降级（`VECTOR(1024)`→`bytea`）应用，新增迁移若引入
  vector 相关语句须同步考虑降级路径（见 scripts/devstack.sh 迁移段的醒目注释）。

## 租户预留（toB 化债务，ARCHITECTURE.md §12）

- **新表必须带 `tenant_id text NOT NULL DEFAULT 'default'`**（现阶段恒为
  `'default'` 常量，不建索引、不做隔离校验——仅占位，避免 toB 化时全表
  回填）。存量表暂不补列，记入 §12 债务清单，待租户模型定稿后统一迁移。
- 000023 引入 `curricula`/`kp_mappings`/`user_curricula` 与 `knowledge_points.curriculum_id`（可空，存量按学科回填 `junior-rjb`）；down 迁移会删除这些表与列。
- 000049–000053 引入竞赛轨道与标签词表、内容平台（lesson/problem/paper、已发布索引、审核资格）、
  题库练习、错题竞赛标签与出处、试卷作业。down 迁移会删除旧结构无法表示的数据：题目与试卷文档、
  题库套卷与快照题、镜像的竞赛系统标签、试卷作业；轨道节点摘除边并标记弃用。
- 000054 只增加练习收尾所需的两个索引（`practice_attempts(item_id)`、未完结套卷的部分索引），不改数据；
  大表上线前可改用 `CREATE INDEX CONCURRENTLY` 手工预建同名索引。
- 000055 增加系统预置的“竞赛”自定义标签；down 迁移按固定 UUID 删除该系统标签及其关联。
- 000056 将内容治理扩展为 `lesson/problem/paper/mnemonic`；助记复用知识点归属、独立审核和发布索引，down 迁移删除助记文档及助记专用审核授权并恢复原约束。
- 000057 将学习 AI 请求账本扩展为 `learning_mnemonic_v1`，用于预览、授权和幂等生成；down 迁移删除该用途账本并恢复原约束。
- 000058 增加独立同意的最小助记回忆事件与 `mnemonic-recall-v1`，不保存答案正文，90 天保留；down 迁移删除事件表、触发器和用途列。
- JWT claims 已预留 `tid` 字段透传（pkg/auth/jwt.go，现阶段恒空）；
  同步协议与客户端本地库的租户维度同样缺失，均为既定债务。
