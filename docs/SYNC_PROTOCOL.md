# 同步协议规格（Sync Protocol Specification）

> 版本：v1.0
> 上位文档：`ARCHITECTURE.md` §7。本文档是四端客户端与 mistake-svc / review-svc 的实现基准，协议字段变更必须走版本兼容流程（§10）。

## 目录

1. [设计原则](#1-设计原则)
2. [同步范围与实体分组](#2-同步范围与实体分组)
3. [标识、序号与时间](#3-标识序号与时间)
4. [上行：Push](#4-上行push)
5. [下行：Pull](#5-下行pull)
6. [冲突规则](#6-冲突规则)
7. [各实体同步行为矩阵](#7-各实体同步行为矩阵)
8. [首次同步与重建](#8-首次同步与重建)
9. [客户端状态机](#9-客户端状态机)
10. [版本兼容](#10-版本兼容)
11. [安全与配额](#11-安全与配额)
12. [错误码](#12-错误码)

---

## 1. 设计原则

1. **本地数据库是唯一事实来源（SSOT）**：UI 永远读写本地，同步引擎后台对账
2. **幂等**：任何报文重复投递不产生副作用
3. **增量优先**：以服务端单调序号（sync_seq）为游标，不用客户端时钟做同步依据
4. **逐条裁决**：一批变更中每条独立成功/失败/冲突，不整批回滚
5. **最终一致**：无分布式事务；冲突以明确规则收敛（§6）

## 2. 同步范围与实体分组

实体分为 4 个**同步域（scope）**，每个域独立游标、独立 push/pull，可并行：

| Scope | 实体 | 方向 | 属主服务 |
|---|---|---|---|
| `user_data` | mistakes、tags、mistake_kps、mistake_tags | 双向 | mistake-svc |
| `review_data` | review_plans（下行为主）、review_logs（上行 append-only） | 双向 | review-svc |
| `practice_data` | generated_problems、practice_sets、practice_items（服务端生成，下行）；practice_attempts（上行 append-only）。题库实体使用 `bank_problem`、`bank_practice_set`、`bank_practice_item`、`bank_practice_attempt` | 双向 | practice-svc |
| `catalog` | subjects、curricula、knowledge_points、knowledge_edges、kp_mappings、competition_tracks、competition_nodes、competition_edges | **仅下行** | knowledge-svc |

客户端为每个 scope 持久化一个 cursor（本地表 `sync_state(scope TEXT PRIMARY KEY, cursor BIGINT, last_synced_at)`）。

> 说明：同步入口统一挂在 API 网关 `/sync/*` 路径下，网关按 scope 路由到属主服务。客户端无需感知微服务拓扑。

## 3. 标识、序号与时间

### 3.1 实体 ID

- 客户端可创建的实体（mistake、tag、review_log、practice_attempt）：**客户端生成 UUID v4**，服务端不重新分配
- 服务端生成的实体（generated_problems、practice_sets…）：服务端 UUID，仅下行

### 3.2 同步序号（sync_seq）——游标的唯一依据

每个属主服务维护自己的变更序列：

```sql
-- mistake-svc 示例：每张可同步表带 sync_seq，由每服务一个 sequence 赋值
ALTER TABLE mistakes ADD COLUMN sync_seq BIGINT NOT NULL DEFAULT guarded_sync_seq('mistake_sync_seq');
CREATE INDEX idx_mistakes_sync_seq ON mistakes(user_id, sync_seq);
```

- 事务内每次 INSERT/UPDATE/DELETE（软删）都经 `guarded_sync_seq(...)` 刷新序号，同时持有该域的事务级共享 advisory lock。
- **序号分配顺序不等于提交顺序**。Pull 先获取同一域的排他 advisory lock，等待已分配序号的写事务提交/回滚，再在 **READ COMMITTED** 事务内读完所有实体。锁等待结束后使用新的语句快照；不能以锁等待前的快照或单纯 `max(sync_seq)` 代替此屏障。写事务之间共享锁，不全局串行化。
- 迁移 `000019_review_integrity` 必须先于依赖该屏障的服务部署；新增可同步表也必须使用同一分配器/触发器。
- **禁止用 `updated_at` 做游标**：时钟回拨、同毫秒并发都会漏数据
- 游标语义：`cursor = 已成功应用的最大 sync_seq`

### 3.3 时间字段

- `updated_at`：服务端写入时间（TIMESTAMPTZ），仅用于 LWW 裁决与展示，**不做游标**
- 客户端本地维护 `local_updated_at`，仅在冲突裁决时需要与本机时间比较时使用（允许时钟误差，见 §6.3）

## 4. 上行：Push

### 4.1 请求

```
POST /sync/push
Headers: Authorization, X-Protocol-Version: 1, X-Device-Id: <uuid>
```

```json
{
  "scope": "user_data",
  "mutations": [
    {
      "mutation_id": "018f3c2a-…",          // 客户端生成，幂等键
      "entity_type": "mistake",
      "entity_id":   "7c9e6679-…",
      "op":          "create",               // create | update | delete
      "base_seq":    0,                      // 客户端已知的该实体最大 sync_seq；新实体为 0
      "client_updated_at": "2026-10-09T08:30:00+08:00",
      "payload":     { "subject_id": 1, "content": {…}, "source": "期中试卷" }
    }
  ]
}
```

约束：
- 单批 ≤ 200 条，超出客户端自行分批
- 同一批内同一实体按时间顺序排列（客户端保证）
- `payload` 为**全量实体字段**（非字段级 diff）——简化合并逻辑，代价是带宽，可接受

### 4.2 响应（逐条裁决）

```json
{
  "scope": "user_data",
  "results": [
    { "mutation_id": "018f3c2a-…", "status": "applied",
      "entity_id": "7c9e6679-…", "sync_seq": 10231 },
    { "mutation_id": "018f3c2b-…", "status": "conflict",
      "entity_id": "…", "sync_seq": 10245,
      "server_version": { /* 服务端当前完整实体 */ } },
    { "mutation_id": "018f3c2c-…", "status": "error",
      "code": "VALIDATION_FAILED", "message": "content.stem_text too long" }
  ],
  "server_time": "2026-10-09T08:30:01.123+08:00"
}
```

| status | 含义 | 客户端动作 |
|---|---|---|
| `applied` | 已应用 | 删除本条 mutation，记录 sync_seq；没有后续本地 mutation 时才标记 SYNCED |
| `duplicate` | mutation_id 首次结果为 applied（幂等命中） | 同 applied |
| `conflict` | 与服务器版本冲突 | 按 §6 处理 |
| `error` | 校验失败等 | 标记 FAILED，进入死信列表，不阻塞后续 |

### 4.3 幂等实现（服务端）

```sql
CREATE TABLE processed_mutations (
    mutation_id UUID PRIMARY KEY,
    user_id     UUID NOT NULL,
    applied_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    result      JSONB                       -- 首次处理结果，重复时原样返回
);
-- 定期清理：按 SYNC_RETENTION_DAYS（默认 90 天）清理，见 §8.2
```

重放首次为 `conflict` 的 mutation 必须仍返回原 `conflict` 与完整 `server_version`，不得改成 `duplicate`。错题冲突版本包含知识点和标签，标签冲突包含完整标签字段。

文本错题 `create` 与 OCR 确认共用保守内容查重：本人、同学科、题干去空白并忽略大小写完全一致，排除变式、归档、软删和已合并来源。创建命中时返回 `status=duplicate`、`code=DUPLICATE_MISTAKE`，`entity_id` 为已有错题 ID，并携带其完整 `server_version` 和 `sync_seq`；候选不落库，也不产生确认事件。客户端确认当前 mutation，删除本地候选及其后续创建队列，保留已有实体的本地未上行覆盖层；普通幂等 `duplicate` 仍按原实体处理。OCR 命中时软删识别候选并直接返回已有错题。

## 5. 下行：Pull

### 5.1 请求

```
GET /sync/pull?scope=user_data&cursor=10231&limit=500
```

### 5.2 响应

```json
{
  "scope": "user_data",
  "changes": [
    {
      "sync_seq": 10232,
      "entity_type": "mistake",
      "entity_id": "7c9e6679-…",
      "op": "upsert",
      "updated_at": "2026-10-09T08:31:00+08:00",
      "payload": { /* 完整实体 */ }
    },
    {
      "sync_seq": 10233,
      "entity_type": "mistake",
      "entity_id": "a1b2c3d4-…",
      "op": "delete"
    }
  ],
  "next_cursor": 10233,
  "has_more": false,
  "server_time": "2026-10-09T08:31:02+08:00"
}
```

规则：
- 服务端查询：`WHERE user_id = $1 AND sync_seq > $cursor ORDER BY sync_seq LIMIT $limit`（变更与 tombstone 已合入同一序列：软删除实体更新 sync_seq 后以 `op=delete` 出现在序列里，**不再需要客户端单独拉 tombstone 表**）
- 同一实体在窗口内的多次变更**只下发最新一次**（查询去重：`DISTINCT ON (entity_id)` 取 max sync_seq）
- `has_more=true` 时客户端立即用 `next_cursor` 续拉
- 客户端**必须按 sync_seq 顺序应用**，全部成功后才提交 cursor 更新（单事务）

### 5.3 catalog 域特例

错题学习工作台的档案、作答历史、题本和考前计划目前使用独立在线接口，不属于本协议新增同步实体。客户端不得将成功保存在本地界面误报为服务端已同步；断网需明确提示并保留待提交输入。回收站恢复及合并涉及的既有错题/标签/知识点状态仍沿用 user_data 域的序列与删除口径。

完整试卷、分步骤作答、自测与补学材料的 `/learning/**` 同样使用独立接口。客户端持久草稿和待提交请求必须按账号及服务环境隔离，保持请求 UUID 与已排队载荷不变；成功响应前不能宣称已上传，版本冲突不能静默覆盖。恢复网络后的请求重放不等于加入 user_data 下行协议，也不自动将本地未提交草稿传到其他设备。试卷与材料更新携带 `base_updated_at`；自测提交和作答记录保持不可覆写。

- 全局共享数据，游标是全局版本号而非用户序列：`GET /sync/pull?scope=catalog&version=12`
- 响应带 `ETag`，配合客户端缓存；全量包也可走 CDN 下载（种子数据大版本更新时）
- **增量 diff**（迁移 000014 起）：seedctl apply 把每次 catalog 变更同事务记入 `catalog_changes`
  （按新版本号分组：version / entity_type / entity_id / op；一次 apply 的所有变更同号）。
  `pull(version=N)` 的下发决策：
  - `N >= 当前版本`：空变更（ETag/304 语义不变）
  - `N = 0`（新设备）：全量快照
  - `0 < N < 当前版本` 且日志**完整覆盖** `(N, 当前]`（区间内每个版本都有日志行）：
    只下发 diff——`full_snapshot=false`，`payload={"changes":[{entity_type,entity_id,op,payload?}]}`，
    语义与 user_data 域 changes 一致（upsert 带实体全量 JSON，与全量快照同形状；delete 无 payload）；
    同一实体多次变更只下发**最终态**（同版本取 id 大者，跨版本取版本高者；upsert 按当前库状态
    物化——已删除 / deprecated / 未审核的实体转为 delete，与全量快照可见性口径一致）
  - 日志被**裁剪或断层**（含 000014 前的旧版本区间无日志）：回退全量快照（正确性兜底，客户端零改动）
- **裁剪策略**：seedctl apply 提交后保留最近 50 个版本的日志（`SEEDCTL_CATALOG_LOG_KEEP_VERSIONS`
  可调）；被裁剪区间的旧客户端 pull 时覆盖检测失败，自动走全量回退，无需特殊处理
- **K12 教材元数据**（迁移 000033）：curriculum 实体新增嵌套 `metadata` 对象，包含 version、grade_min、grade_max、course_scope、review_status，以及可选 based_on/reviewed_by/reviewed_at。全量快照与 curriculum upsert 形状一致，不编码为 base64 字符串；旧包缺省字段由客户端按学段保守回退，不能视为已审核。元数据变更保留实体 ID 并推进版本，重复 apply 不产生空版本。教材筛选只影响展示，不移除已保存选择或历史错题关联。历史待审占位边重新导入后，因不再 reviewed，增量包将其转为 delete；这不删除知识点或错题。
- **竞赛目录**（迁移 000049）：全量快照在既有五类之外增加 `competition_tracks`、`competition_nodes`、`competition_edges` 三个数组。增量实体类型为 `competition_track`、`competition_node`、`competition_edge`，排在既有五类之后。课内知识点与竞赛节点同表，按 `track_id` 是否为空互斥下发：课内点只出现在 `knowledge_point`，轨道节点只出现在 `competition_node`。未审核或已弃用的竞赛边、已弃用节点、不存在的轨道在增量里转为 delete。

## 6. 冲突规则

### 6.1 裁决总表

| 实体类型 | 冲突场景 | 规则 |
|---|---|---|
| mistake / tag | 两端改同一实体 | **实体级 LWW**（比较 client_updated_at 与服务端 updated_at，取新者；服务端时间为权威，平局取服务端） |
| review_plans | 复习参数冲突 | **服务端权威**（复习引擎是服务端语义，客户端不推送 plan 参数，只推送 review_logs） |
| review_logs / practice_attempts | — | **append-only，永不冲突**（事件不可变） |
| mistake_kps / mistake_tags | 关联增删 | **集合语义**：关联存在性 LWW 不适用，按「并集 + 显式删除事件」合并（删关联也是一条带 sync_seq 的删除事件） |

### 6.2 LWW 判定细节

- `client_updated_at` 必须有效；只有**超前服务端超过 5 分钟**才视为异常。旧时间可以是合法离线编辑，不因离线时长被拒绝。
- 新实体允许旧时间创建；对已有实体，正数 `base_seq` 等于当前版本时接受变更，不再以离线时间与服务端写入时间比较。
- 版本不一致时比较：`mutation.client_updated_at > 服务端.updated_at` → 应用；否则返回 `conflict` + `server_version`，平局取服务端。服务端 tombstone 仍按现有复活规则裁决。
- 新实体或错题 tombstone 遇到异常未来时间返回逐条 `VALIDATION_FAILED`，不能尝试加载不存在的活动实体后返回 INTERNAL；已有标签可返回包含 deleted_at 的完整冲突版本。

### 6.3 客户端冲突处理

```
收到 conflict：
  1. 把本地被覆盖版本存入 local_snapshots（保留 7 天，用户可在「历史版本」找回）
  2. 只移除该响应对应的 mutation_id，不得删除整个实体的 mutation 队列
  3. 无后续本地变更时采用 server_version；否则保留后来编辑/删除的本地 overlay，并把其 mutation 基线更新为服务端版本
```

**字段级合并不做**（复杂度不值）；错题内容整体 LWW + 快照找回已覆盖真实场景。

Pull 同样不得覆盖仍有 PENDING/FAILED mutation 的本地实体或复活本地 tombstone；较早请求的确认也不能把后来编辑标为 SYNCED。

## 7. 各实体同步行为矩阵

| 实体 | 客户端可写 | op 集合 | 冲突规则 | 备注 |
|---|---|---|---|---|
| mistake | ✅ 全量 | create/update/delete | LWW | delete 为软删；下行含 `archived_at`，上行可选 `archived`（见 §7.1） |
| tag | ✅ 自定义部分 | create/update/delete | LWW | delete 为软删并摘除错题关联（见 §7.1）；系统预置标签只下行、拒写 |
| mistake_kps | ✅ | upsert/delete | 集合合并 | confirmed 字段随 upsert |
| review_plans | ❌ 只读 | （仅下行） | 服务端权威 | 客户端不 push |
| review_logs | ✅ 追加 | create | 无冲突 | append-only |
| generated_problems | ❌ | （仅下行） | — | status=FLAGGED 下行后客户端置灰 |
| practice_sets / items | ❌ | （仅下行） | — | 创建动作走 REST 而非 sync |
| practice_attempts | ✅ 追加 | create | 无冲突 | append-only |
| bank_problem | ❌ | （仅下行） | — | 题库题目。下行剥离 `answer`、`analysis`、`rubric` |
| bank_practice_set | ❌ | （仅下行） | — | 题库套卷，创建走 REST |
| bank_practice_item | ❌ | （仅下行） | — | 题库套卷中的小题 |
| bank_practice_attempt | ✅ 追加 | create | 无冲突 | 题库作答，append-only；可含 `provisional` |
| catalog 三表 | ❌ | （仅下行） | — | 全局版本号 |
| competition_track / competition_node / competition_edge | ❌ | （仅下行） | — | 见 §5.3；与课内知识点按 `track_id` 互斥 |

离线交卷须为套卷内**每道题**上行一条 `practice_attempt`，留空的题 `user_answer` 为空串、`mutation_id` 与在线交卷的 `attempt_id` 相同。服务端在每题都有作答且无待判作答时才完结套卷；空白作答直接判错。上行作答与 REST 交卷使用同一套判分规则，客观题不经 LLM。`item_id` 必须属于本人套卷且与 `problem_id` 对应，否则返回 `VALIDATION_FAILED`。

`practice_attempts.grading_comment` 不进入 sync 下行 payload（包括已完结套卷），以免判分中的简评提前泄露答案。判分简评只通过已完结套卷的 `GetResult` / REST 成绩单可选纯文本字段 `grading_comment` 获取，旧客户端和旧记录保持兼容。

> 注意：**「创建练习套卷」「请求生成变式题」不是同步行为**，是即时 REST 调用（需要网络，返回 task_id），结果经 sync 下行到本地。离线时这些入口置灰。

### 7.1 标签、归档与批量操作（迁移 000031，向后兼容）

无新增 entity_type；标签仍是 `tag` 实体，错题↔标签关系仍随 `mistake.tag_ids` 传递。新增内容全部为「只增」：

- **标签规则（服务端强制，sync 与 REST 同一套）**：每用户 ≤50 个自有标签；名称去首尾空白后 1..20 个字符，不含控制/零宽/双向控制字符；同一用户内大小写不敏感唯一；每条错题 ≤10 个不同标签。违反时条目级 `status=error`，`code` 见 §12（`TAG_NAME_INVALID`、`TAG_NAME_DUPLICATE`、`TAG_LIMIT_EXCEEDED`、`TAG_LIMIT_PER_MISTAKE`），客户端按死信处理；旧客户端不识别这些 code 时视为通用 `error`。客户端应在本地做同样校验以避免死信。已存在的、改名前就不合规的旧标签，只要名称不变仍可更新。
- **标签 create 复活**：对自己已软删的标签 id 再次 `create`，视作复活（而非主键冲突）。
- **标签 delete 级联**：服务端软删标签的同时软删其全部 `mistake_tags`，并推进受影响错题的 `sync_seq`。其他设备会先后收到 `tag` 的 delete 与对应 `mistake` 的 upsert（新的 `tag_ids` 不含该标签），无需客户端自行摘除；客户端本地仍可乐观摘除，LWW 下结果一致。
- **归档**：`mistakes.archived_at`。下行 payload（protojson）新增 `archived_at`（RFC3339，缺省/null = 未归档）；上行 payload 可选 `archived`（bool）。**缺省表示不改变**，因此旧客户端的全量 push 不会取消他人/其他设备已设的归档。归档不改变同步语义（plans/logs 照常下行，历史保留）；服务端 `GET /mistakes` 默认过滤，且 review 队列/提醒、practice 取样、导出、统计均排除归档错题（见 ARCHITECTURE.md §5.2.2）。**离线客户端**在本地构建复习队列/练习取样时也应排除 `archived_at` 非空的错题；取消归档后按原 `review_plans.next_review_at` 恢复，无需额外同步实体。归档/取消归档在状态真实变化时发出 outbox 事件 `mistake.archived` / `mistake.unarchived`。
- **出处**：`mistakes.provenance`。下行 payload 带 `provenance` 对象（没有出处时缺省）。上行与归档相同，按字段是否出现区分：不带 `provenance` 键不修改；显式 `null` 清空；对象必须通过服务端校验后才写入。因此旧客户端的全量 push 不会清掉题库出处。`type` 以 `COMP_` 开头的标签只由词表镜像写入，客户端 create/update 返回 `VALIDATION_FAILED`，消息为 `reserved tag type`。
- **批量操作（REST `POST /mistakes/batch`）** 不是同步行为，但其效果经 sync 下行：`delete` = 既有软删（下行为 delete 墓碑）；`add_tag/remove_tag/archive/unarchive` 推进错题 `sync_seq`，下行为 mistake upsert。批量结果里的 `sync_seq` 可用于客户端推进本地判断，但游标仍以 pull 的 `next_cursor` 为准。

## 8. 首次同步与重建

### 8.1 首次登录 / 换设备

```
cursor = 0 → 循环 pull（每批 500）→ 全部落库 → 进入增量模式
```
catalog 域先行（知识体系是其他数据的展示前提），user_data / review_data / practice_data 可并行。

### 8.2 游标失效（410）

保留窗口为 **90 天**（环境变量 `SYNC_RETENTION_DAYS`，默认 90；`SYNC_CLEANUP_INTERVAL` 默认 6h；`SYNC_CLEANUP_ENABLED=false` 关闭）。过期判定只依据该域显式记录的清理边界 `sync_retention.min_cursor`，**不能使用当前行的最小 sync_seq**。非零客户端 cursor 早于边界时，pull 返回：

清理任务（`pkg/syncretention`，各服务后台周期运行，多实例经 Postgres 咨询锁单实例执行）规则：

1. **检查点**：任务在同步屏障独占锁下定期（≥1h）记录各域序列 head 到 `sync_retention_checkpoints`。
2. **边界只取早于保留期的检查点**：边界 = 最新一个 `recorded_at ≤ now - 保留期` 的检查点的 head（单调不回退）。因此升级后头 90 天不会清理、不会推进边界。
3. **排空即推进 cursor**：user_data 的 pull 在 `has_more=false` 时把 `next_cursor` 推进到屏障下的序列 head（≤ head 的行均已提交且已返回）。保留期内拉取过一次的客户端 cursor ≥ 边界，**不会误报 410**；只有保留期以上未同步的客户端才会过期。
4. **先推进边界、再物理清理**：边界推进在屏障下提交后，才分批删除 `sync_seq ≤ 边界` 且 `deleted_at` 早于保留期的 tombstone，被删除的行始终在边界之内，中断重跑安全。
5. **只删历史，不删数据**：`processed_mutations`（push 幂等，三个域都清理，按 `applied_at`）；user_data 的 tombstone（`mistake_tags`/`mistake_kps`/`tags`/`mistakes` 软删行）。仍被复习计划、OCR 任务、生成任务引用的软删错题，以及仍被未删除关联引用的软删标签保留（物理删除会级联删除复习计划/违反外键）。`review_data`、`practice_data` 无 tombstone，不推进边界；`review_logs`/`practice_attempts` 等 append-only 业务记录不清理。
6. 幂等记录过期后，超过 90 天仍未送达的同一 `mutation_id` 重放将按新 mutation 处理（客户端 PENDING 队列按 §8.2 在重建中保留并重新推送）。



```
HTTP 410 Gone
{ "code": "CURSOR_EXPIRED", "min_available_seq": 88420 }
```

客户端动作：使用专门的保留式重建，清除该 scope 的已同步缓存、cursor 归 0，然后全量重拉。**保留 PENDING/FAILED mutation、对应脏实体/tombstone 和冲突快照**，不能仅依赖“先 push”保证安全。退出账号的破坏式清场接口不能用于游标重建。

### 8.3 本地库损坏

同上走全量重建；本地快照目录不参与重建。

## 9. 客户端状态机

### 9.1 同步循环伪代码

```
loop:
  waitUntil(networkAvailable && (foreground || scheduledBackground))
  for scope in [catalog, user_data, review_data, practice_data]:   // 可并行
    pushPending(scope)      // §4；失败条目不阻塞
    pullLoop(scope):        // §5
      do:
        resp = GET /sync/pull?scope&cursor&limit=500
        applyInSingleTransaction(resp.changes)   // 按 sync_seq 顺序
        cursor = resp.next_cursor
      while resp.has_more
  scheduleNext(normalInterval=5min foreground / 系统后台约束)
```

触发时机：App 启动、前台切回、数据变更后 30s 防抖、推送到达、系统后台任务（WorkManager / BGTaskScheduler / 桌面协程定时器）。

### 9.2 本地记录状态

```
sync_status: SYNCED | PENDING | FAILED
PENDING → push 成功 → SYNCED
PENDING → push 返回 error → FAILED（UI 角标提示，支持手动重试/丢弃）
任何本地编辑：SYNCED → PENDING（更新 client_updated_at）
```

### 9.3 断网行为

- 全部读写正常落本地（PENDING 堆积）
- 依赖服务端的功能置灰：OCR 识别结果等待、生成变式题、创建套卷、主观题判分

## 10. 版本兼容

- 请求头 `X-Protocol-Version: 1`；破坏性变更升级版本号，服务端同时支持 N 与 N-1 两个大版本至少 90 天
- 新增实体字段：**只增不改不删**；旧客户端忽略未知字段（两端 JSON 解码都配置为宽松模式）
- 新增 entity_type：旧客户端忽略并继续（游标照常前进），升级后生效
- op 枚举不允许新增破坏性取值

## 11. 安全与配额

- 全程 TLS；JWT 鉴权；服务端强制按 token 中的 user_id 过滤，**忽略请求体里的任何 user_id**
- `X-Device-Id` 用于：冲突诊断、同时在线设备数限制（免费账户 5 台）
- 限流（APISIX）：push 30 次/分钟/用户，pull 60 次/分钟/用户；超限 429 + `Retry-After`
- 单批 200 条 / pull 单页 500 条为硬上限
- 响应 gzip；图片永远不走 sync（§3 之外的对象存储直传通道）

## 12. 错误码

| HTTP | code | 含义 | 客户端动作 |
|---|---|---|---|
| 200 | — | 正常（push 逐条结果在 body） | — |
| 400 | `MALFORMED_BATCH` | 报文结构非法 | 上报日志，不重试 |
| 401 | `TOKEN_EXPIRED` | 令牌失效 | 刷新 token 后重试 |
| 409 | （push 内条目级）`VALIDATION_FAILED` | 字段校验失败 | 标 FAILED 进死信 |
| 409 | （push 内条目级）`TAG_NAME_INVALID` / `TAG_NAME_DUPLICATE` / `TAG_LIMIT_EXCEEDED` / `TAG_LIMIT_PER_MISTAKE` | 标签名非法 / 同名 / 用户标签超 50 / 单题标签超 10（§7.1） | 标 FAILED 进死信，提示用户修改 |
| 410 | `CURSOR_EXPIRED` | 游标过期 | 全量重建（§8.2） |
| 413 | `BATCH_TOO_LARGE` | 超 200 条 | 分批重发 |
| 429 | `RATE_LIMITED` | 限流 | 按 Retry-After 退避 |
| 500/502/503 | — | 服务端故障 | 指数退避（1s→2s→…→max 5min，抖动 ±20%） |

---

## 13. 在线学习与家庭协作域

错题工作台、试卷／步骤作答、自测、个人补学材料、家庭关系、计划协商与教师反馈使用各自已鉴权的在线接口，不新增本协议的 `entity_type`。每日任务和诊断是实时查询结果，不能把本地草稿当作服务端已执行的操作。

客户端学习草稿与待提交队列独立持久化；家庭页草稿及稳定请求 ID 还须按孩子隔离。家庭授权操作只在线执行，不离线排队或在恢复草稿时自动重放；密码及明文邀请码不持久化。切换账号／环境／孩子后须丢弃过期界面结果，重新检查当前授权。

服务端个人备份保留学习记录，但恢复的协作记录标记为 `backup_unverified`，不能恢复实时教师共享或自动接受计划。公开讲义与内容审核历史使用独立分页接口，不属于 catalog 同步或个人错题备份；作者注销停止公开，恢复账号不自动重新发布。

额外站内分析及周期报告同样是在线域，不增加点击流或新的同步实体。设置与订阅必须本人在线确认、携带当前版本，不离线排队；关闭分析不停止核心学习记录的正常同步。分析输出不自动持久化到客户端离线库，账号／环境切换后须清除过期结果。报告与建议反馈不属于原错题备份，备份恢复不能开启分析或订阅；本人通过独立分页接口显式读取或导出。

本人主动会话通过 `/learning/sessions/**` 在线管理，计时与额外分析开关独立，不引入通用行为采集或旧同步实体。心跳与控制命令按真实登录设备、会话 ID 和版本串行处理，后台停止工作心跳，失去租约保守暂停，不把离线间隔补传为工作时间。状态命令沿用原请求 ID，不能排入离线自动执行队列；账号／环境切换或应用恢复后重新读取，继续与跨设备接管必须由本人决定。旧备份不包含会话状态，也不能通过恢复重新启动计时。

必要资料打开事件使用独立 `/learning/analytics/events` 接口，不是本协议的新实体。本人明确确认 `material-open-v1` 用途后，最多保存 100 条、24 小时有效的待传元数据，绑定账号、环境、真实设备和当时同意修订号；服务器每批最多接收 20 条。开关关闭、清理、用途撤回或账号／环境切换时丢弃队列；遇到同意冲突不能用新修订号重标旧事件。资料 ID 与当前所有权由服务器校验，客户端时间不认证顺序或有效学习。备份不能恢复事件或其授权。

恢复码、人工案件、多轮辅导和过程评估同样使用独立在线接口，不新增本协议实体。密码、恢复码和模型预览不保存为普通草稿或同步内容；恢复操作不排队，成功后必须使用新会话，网关检查旧访问凭据截止线。案件版本与请求 ID 用于明确重试，不自动接受裁决、恢复共享或扩大权限。

辅导和评估仅在本人确认当前精确预览后发送模型请求；账号／环境变化清除旧预览，不能复用过期上下文指纹。结果未知的稳定请求不自动重发；删除内容不恢复同一作答的独立资格，备份不恢复模型同意、会话或共享。朗读无后台录音，切换账号／环境或后台时停止。

## 附：与服务端实现的对应关系

- push/pull 处理器：mistake-svc（user_data）、review-svc（review_data）、practice-svc（practice_data）、knowledge-svc（catalog）
- `processed_mutations`、`sync_state`（服务端侧无需）、各表 `sync_seq` 列与 sequence：**需要在迁移脚本中新增**（v1.1 DDL 待补：`mistake_sync_seq` 等 4 个 sequence + 各表列 + processed_mutations 表）
- outbox 事件（服务间，§5.3 of ARCHITECTURE）与本协议（客户端↔服务端）是**两层不同的机制**，不要复用同一张表
