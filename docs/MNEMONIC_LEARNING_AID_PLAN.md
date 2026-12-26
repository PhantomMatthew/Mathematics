# 知识点助记功能实施设计

> 日期：2026-12-26
>
> 状态：已实施 P0–P3 及 P4 评估基础；独立复习排程仍按 §9 P4 的证据门槛评审。
>
> 参考项目：[bcefghj/math-education-agent](https://github.com/bcefghj/math-education-agent)
>
> 上位文档：`ARCHITECTURE.md`、`K12_LEARNING_ASSISTANT_PLAN.md`、`SYNC_PROTOCOL.md`、`SEED_FORMAT.md`。

## 1. 背景与结论

参考项目的口诀助记由预设主题或自由文本、单次 LLM 调用和 Markdown 展示组成。实现入口为：

- `core/memory_aid.py`：拼接年级和内容，要求模型返回口诀、释义、应用举例和其他记忆技巧。
- `pages/7_🎵_口诀助记.py`：提供预设主题、自定义输入和结果展示。
- `core/llm_client.py`：以 `temperature=0.8` 调用 OpenAI 兼容接口。

该链路未包含结构化输出、数学正确性校验、出处核验、持久化、缓存、内容纠错或复习闭环。模型生成“经典口诀”或来源描述，不等于出处已经核实。

Exercitare 建议将功能定位为**知识点助记**：已审核内容直接复用，AI 生成个人草稿，学习过程采用“主动回忆 → 分级提示 → 数学释义 → 应用验证”。口诀是助记策略之一，其他策略包括分块、对比、故事和联想。

首版复用现有服务、内容治理和知识点练习，不新增微服务，不修改复习算法，也不增加新的离线同步 scope。

## 2. 目标与边界

### 2.1 功能目标

- 从知识点详情进入助记，不要求学生重新粘贴公式。
- 优先展示当前教材和学段下已审核的内容。
- 支持 AI 生成个人草稿，明确展示模型来源和 AI 辅助状态。
- 每句口诀都能展开对应的数学含义、公式和适用条件。
- 支持遮挡、补全、重建和应用练习，区分“看过”与“能够独立回忆”。
- 支持保存、纠错、审核、发布、回滚和撤回。
- 控制模型调用次数、成本、数据外发范围和未成年人学习证据边界。

### 2.2 首版边界

- 生成、保存、投稿和审核均为在线操作，沿用 `/learning/**` 与内容治理的边界。
- 不将助记内容伪装成错题，不为它复用 `review_plans.mistake_id`。
- 不用“我记得了”的自评直接晋升知识点掌握度。
- 不让模型自行声明内容已经教师审核、来自官方教材或具有已核验出处。
- 不将 AI 生成的全部结果自动发布给其他学习者。
- 已发布内容的离线缓存如需持久化，另行评审账号隔离、失效和删除语义，不直接并入现有四个同步 scope。

## 3. 总体架构

```text
知识点详情
  → knowledge-svc 查询已发布助记
  → 无合适内容时，学生选择助记策略
  → mistake-svc /learning 生成预览
  → 学生确认精确外发文本与 Provider 范围
  → llm-gateway GENERATE_MNEMONIC
  → 严格 JSON 解析与程序化校验
  → 返回带 provenance 的 AI 草稿
  → 学生保存为本人内容草稿
  → 遮挡回忆 / 公式重建 / practice-svc 应用练习
  → 可选投稿，由独立审核者审核后发布
```

服务职责：

| 模块 | 职责 |
|---|---|
| `knowledge-svc` | 知识点与教材上下文、已审核助记、个人内容草稿、审核、发布、修订、回滚和纠错 |
| `mistake-svc /learning` | 助记生成编排、预览与授权、请求幂等、模型结果校验和个人学习上下文 |
| `llm-gateway` | 独立任务路由、白名单候选、配额、fallback、熔断、计量和模型来源 |
| `practice-svc` | 按知识点生成应用练习、判分和保留独立作答证据 |
| `review-svc` | 首版保持现有错题复习；后续经评审再支持通用复习目标 |
| 三套客户端 | 知识点入口、主动回忆、分级揭示、释义、练习、保存和错误反馈 |

`knowledge-svc` 继续拥有内容数据。`mistake-svc` 通过内部 gRPC 获取生成所需上下文，不直接查询或写入知识内容表。

## 4. 内容模型

### 4.1 内容归属

在现有内容平台增加 `kind=mnemonic`，复用：

- `knowledge_content_documents`
- `knowledge_content_revisions`
- `knowledge_content_events`
- `knowledge_content_issues`
- `knowledge_content_published_meta`
- `content_reviewer_grants`

助记必须绑定 `kp_id`，学科由知识点确定。公开读取继续只返回已发布修订；作者读取自己的草稿；审核者只能处理部署授权和授予范围内的内容。

新增迁移时，同步调整所有 `kind` CHECK、知识点／学科归属约束、发布索引和审核权限约束。down 迁移只删除本次新增的助记内容并恢复原约束，必须可独立执行且不破坏既有 `lesson/problem/paper`。

### 4.2 建议 payload

```json
{
  "title": "诱导公式助记",
  "strategy": "rhyme",
  "lines": [
    {
      "text": "奇变偶不变",
      "meaning": "这里说明角中 π/2 的倍数奇偶与函数名变化的关系。",
      "formula_anchors": ["\\sin(\\frac{\\pi}{2}+\\alpha)=\\cos\\alpha"]
    }
  ],
  "cautions": [
    "口诀不能替代对角所在象限和原函数符号的判断。"
  ],
  "recall_cards": [
    {
      "kind": "reconstruct",
      "cue": "根据口诀补全 sin(π/2+α)。",
      "answer": "\\sin(\\frac{\\pi}{2}+\\alpha)=\\cos\\alpha"
    }
  ],
  "source_title": "原创整理",
  "source_url": "",
  "license": "original",
  "change_note": "初版",
  "source_context": {
    "catalog_version": 123,
    "kp_code": "math.senior.example",
    "formulas": ["\\sin(\\frac{\\pi}{2}+\\alpha)=\\cos\\alpha"]
  },
  "ai_assistance": {
    "purpose_version": "learning_mnemonic_v1",
    "provider": "example-provider",
    "model": "example-model",
    "degraded": false,
    "mock": false
  }
}
```

字段约束：

- `strategy`：`rhyme / chunking / comparison / story / association`。
- `lines`：建议 1–8 条；每条包含非空 `text` 和 `meaning`。
- `formula_anchors`：保存生成时权威公式的精确 LaTeX 字符串，必须属于 `source_context.formulas`。
- `cautions`：记录适用范围、常见误用和必要前提。
- `recall_cards.kind`：`cue / complete / reconstruct / apply`。
- `source_context`：保留生成时的知识点和目录版本，供审核和后续纠错定位。
- `ai_assistance`：人工内容可省略；存在时只说明生成来源，不代表审核状态。
- 公开经典口诀必须填写真实来源和权利声明；无法确认时使用原创表述并说明来源不确定。

知识点公式后续变化时，保留历史修订中的快照，不静默改写已发布内容；新的生成请求使用最新权威上下文。

## 5. 契约与服务改造

### 5.1 Protobuf 与 llm-gateway

在 `proto/llmgateway/v1/llmgateway.proto` 增加：

```text
GENERATE_MNEMONIC = 9
```

同步完成：

- `make proto` 并提交生成结果。
- `services/llmgateway/internal/server/grpc.go` 映射 `generate_mnemonic` 路由。
- 默认配置、示例配置和 mock 支持该任务。
- 路由只允许部署侧配置 Provider、模型和 alternatives；客户端不能传 API 地址或密钥。
- 结构化输出使用 `response_json_schema`，不支持 JSON mode 的 Provider 仍须经过服务端严格解析。
- 创作温度由服务端任务配置管理，可从较保守值开始评测，不沿用参考项目的固定 `0.8` 作为跨模型标准。

在 `knowledge-svc` 增加面向 `mistake-svc` 的内部上下文 RPC，例如 `GetMnemonicContext`，返回：

- 知识点、稳定 `code`、名称和完整路径。
- 摘要、公式、示例、适用年级和教材信息。
- 当前 `catalog_version`。
- 可选的已发布助记引用。

配置方法级 internal token audience 和权限闸门，不开放给终端用户令牌。

### 5.2 内容 API

读取和治理尽量复用现有接口：

```text
GET /knowledge/content?kind=mnemonic&kp_id={id}&scope=published
GET /knowledge/content?kind=mnemonic&kp_id={id}&scope=mine
POST /knowledge/content
PUT /knowledge/content/{id}
POST /knowledge/content/{id}/submit
POST /knowledge/content/{id}/review
POST /knowledge/content/{id}/publish
POST /knowledge/content/{id}/rollback
POST /knowledge/content/{id}/withdraw
POST /knowledge/content/issues
```

`openapi.yaml` 增加助记 payload schema、kind 枚举、错误码和安全说明。`services/gateway` 增加显式转译，并校验作者、审核者和学习者可见范围。

### 5.3 生成 API

在 `/learning` 在线域增加两步接口：

```text
POST /learning/mnemonics/preview
POST /learning/mnemonics/generate
```

预览请求建议包含：

```json
{
  "kp_id": 123,
  "strategy": "rhyme",
  "route_id": ""
}
```

服务端根据当前用户、知识点和教材解析上下文，不接受客户端伪造公式、年级、审核状态或模型身份。预览返回：

- 将发送给模型的精确 `messages`。
- `preview_token` 和上下文哈希。
- 外发说明、`external_consent` 要求。
- 白名单 `route_id`、首选模型标签和来源说明。
- 当前是否存在可复用的已发布内容或生成结果。

生成请求包含：

```json
{
  "request_id": "客户端生成的 UUID",
  "preview_token": "预览接口返回的令牌",
  "external_consent": true
}
```

复用 `learning_ai_requests` 的预留、持久化和防重复扣费模式，新增 `purpose=learning_mnemonic_v1`。同一 `request_id` 只能绑定同一上下文；Provider 结果未知时不自动重发。成功结果先持久化，再返回和保存业务草稿。

## 6. 生成与质量控制

### 6.1 上下文组装

优先级如下：

1. 当前知识点在当前教材下已发布且适用的助记。
2. 同一内容修订、学段、语言、策略和提示词版本下的已校验结果。
3. 使用权威知识点上下文生成新草稿。

模型上下文只包含必要的知识点摘要、公式、示例和年级信息。题目、讲义、用户输入和模型历史均视为不可信数据，不能覆盖系统规则或扩大查询权限。

### 6.2 严格结构校验

沿用 `services/mistake/internal/learningai/structured.go` 的严格解析方式：

- 只接受一个 JSON 对象，拒绝重复字段、未知字段、缺失必填字段和额外文档。
- 限制总字节数、行数、卡片数和文本长度。
- 校验 UTF-8、LaTeX 定界符和公式冒烟解析。
- `formula_anchors` 必须命中服务端提供的公式快照。
- 引用只能指向服务端提供的知识点和内容，不接受模型编造 ID。
- 没有真实来源时，拒绝“官方”“经典出处已确认”“教师审核”等声明。
- 结构或证据校验失败时，不记录为成功生成，也不进入公开内容。

### 6.3 数学与教学校验

分为三层：

1. **强制程序校验**：结构、公式锚点、长度、来源、重复行和示例字段。
2. **按需独立验证**：对应用例题、公式重建答案或低置信结果，复用练习验证或独立验证任务。
3. **公开发布前人工审核**：检查数学含义、适龄性、口诀歧义、来源和权利声明。

审核优先级为数学正确性和适用条件，其次才是押韵和趣味性。不适合口诀的知识点可返回分块、对比或故事策略。

## 7. 学习交互

### 7.1 知识点详情入口

在 Apple、Android/Desktop、Flutter 的知识点详情增加“助记”区块：

- 展示已发布内容和审核来源。
- 支持选择助记策略和生成个人草稿。
- AI 草稿显示“AI 辅助生成”、实际 Provider／模型和降级状态。
- 提供保存、复制、反馈和投稿入口。
- 模型不可用时仍可阅读已发布内容和原始公式。

Flutter 入口可落在 `clients/flutter/lib/features/knowledge/knowledge_point_detail_page.dart`；Apple 和 Kotlin 在对应知识点详情实现相同状态与契约。

### 7.2 回忆状态机

```text
recall（先独立回想）
  → hint（只显示一条提示）
  → revealed（显示完整口诀和逐句释义）
  → reconstruct（补全或重建公式）
  → apply（完成一道知识点应用题）
```

交互要求：

- 初始状态不直接展示完整答案。
- 每句口诀可单独展开数学释义和公式锚点。
- `cautions` 与口诀同时可见，避免只记住顺口表述。
- 学生可以切换策略，但历史保存内容保留各自修订和来源。
- 提示展开、答案揭示和后续作答保留辅助标记。

### 7.3 应用验证

“练一道”复用现有按知识点组卷能力：

- `practice-svc` 生成或选择一道适合当前学段的应用题。
- 客户端记录是否先查看口诀、提示或答案。
- 判分结果保留真实来源。
- 看过助记后的答对可以说明“在辅助下完成”，不能单独认证独立掌握。

## 8. 复习与证据策略

当前 `ReviewPlan` 绑定 `mistake_id`，复习算法由 `pkg/reviewengine` 和 `review_algorithm_test_cases.json` 统一约束。

首版采用：

- 助记负责提示和回忆。
- `practice-svc` 负责应用验证。
- `FORGOT / FUZZY / REMEMBERED` 自评只影响当次提示或后续推荐，不直接晋升掌握度。
- 独立作答、提示使用和答案揭示继续按现有学习证据规则处理。

后续确需助记卡片独立排程时，单独评审 `ReviewPlan` 的通用目标模型，例如 `target_type + target_id`，并同步完成：

- 数据库迁移和兼容读取。
- `SYNC_PROTOCOL.md` 版本流程。
- Go、Swift、Kotlin、Dart 契约和测试资源。
- 旧客户端只处理错题计划的兼容策略。
- `syncguard`、保留清理、冲突和账号删除规则。

该扩展不修改 SM-2 数值规格；如算法本身变化，须先更新权威测试规格。

## 9. 分阶段实施任务

### P0：契约与样例

- 审核本文并更新 `ARCHITECTURE.md` 的对应设计。
- 定义 `MnemonicPayload`、JSON Schema、内部上下文 RPC 和 REST 契约。
- 准备小学、初中、高中及非数学学科的正反样例。
- 准备无可靠出处、错误公式、歧义口诀和提示词注入样例。

### P1：内容治理与生成后端

- 新增可逆迁移，支持 `kind=mnemonic`。
- 扩展 knowledge 内容 CRUD、发布索引、审核权限和纠错。
- 增加内部知识点上下文 RPC 及权限闸门。
- 增加 `GENERATE_MNEMONIC` 路由、配置和 mock。
- 实现预览、授权、请求预留、严格校验、来源记录和缓存。
- 接入 gateway 和 `openapi.yaml`。

### P2：三端基础体验

- 在知识点详情展示已发布助记。
- 实现策略选择、预览确认、生成、AI 标识和保存草稿。
- 实现逐句释义、适用条件、复制、反馈和投稿。
- 处理加载、空内容、模型不可用、请求冲突和结果未知状态。

### P3：主动回忆与应用练习

- 实现 `recall → hint → revealed → reconstruct → apply`。
- 接入知识点 mini 练习。
- 保存提示和答案揭示的辅助标记。
- 增加内容质量与延迟独立回忆的评测事件，遵循最小采集和可选分析边界。

### P4：按证据决定独立排程

- 评估助记使用频率、遗忘反馈和独立再测需求。
- 确有需求时设计通用复习目标和协议升级。
- 不预设必须新增同步实体或微服务。

## 10. 测试与验收

### 10.1 后端测试

- payload 严格解析、字段边界、公式锚点和来源声明单测。
- 空数据库上的内容创建、审核、发布、回滚、撤回和权限测试。
- 作者不能自审，普通学习者不能读取他人草稿或未发布修订。
- 预览文本变化后旧 `preview_token` 失效。
- 同一 `request_id` 重试不重复调用模型；不同上下文复用 ID 返回冲突。
- Provider 失败、超时、未知结果和无效 JSON 不保存为成功结果。
- mock、fallback、配额和 provenance 测试。
- gateway REST／gRPC 契约和错误映射测试。

常规验证：

```bash
go test ./...
go vet ./...
make seed-validate
```

真实基础设施测试按 CI 和 `AGENTS.md` 配置独立 PostgreSQL、Redis、Kafka 环境；跨服务链路使用 devstack e2e。

### 10.2 客户端测试

- Apple：`swift test`，以及 App 的 iOS／macOS typecheck 或平台测试。
- Android/Desktop：`:shared:jvmTest` 和对应编译任务。
- Flutter：`dart format`、`flutter analyze`、`flutter test`。
- 三端覆盖加载、空态、预览、生成、失败、保存、揭示和练习跳转。
- 验证账号切换和 API 环境切换不会混用个人草稿或缓存。

### 10.3 功能验收

- 学生能从知识点详情获得与当前公式一致的助记。
- 每句口诀均可查看释义和适用条件。
- 已发布内容、个人 AI 草稿和待审内容有清晰区分。
- 无效公式、伪造出处和越权引用被服务端拒绝。
- 学生能先回忆再揭示，并进入真实应用练习。
- 辅助下完成不自动变成独立掌握证据。
- 真实模型的数学质量和适龄性由专业人员另行验收，mock 测试通过不代表内容质量已认证。

## 11. 评估指标

- 内容质量：教师采纳率、纠错率、错误公式率、无依据来源声明数。
- 学习效果：延迟独立回忆率、公式重建正确率、应用题独立正确率。
- 使用过程：提示展开层级、辅助下完成比例、主动重试比例。
- 系统成本：缓存命中率、每人生成次数、fallback 比例、延迟和配额消耗。

指标解释保留证据来源。生成点击率、自评“记住”或页面停留时间不能单独作为掌握或学习效果认证。

## 12. 实施记录

### 12.1 已交付

- 迁移 `000056`：内容平台增加 `mnemonic`，沿用知识点归属、独立审核和发布索引。
- 迁移 `000057`：学习 AI 账本增加 `learning_mnemonic_v1`，用于预览、授权和幂等生成。
- 迁移 `000058`：增加独立同意的最小助记回忆事件及聚合，撤回立即清理，90 天保留。
- `MnemonicBody` 使用嵌套 `mnemonic` 字段；来源与权利信息沿用 `source_title/source_url/license/change_note`。
- `GetMnemonicContext` 仅允许 mistake-svc 内部调用，返回权威知识点、公式、示例、路径和目录版本。
- llm-gateway 增加 `GENERATE_MNEMONIC=9` 和 `generate_mnemonic` 路由；devstack 提供确定性 `mock-mnemonic`。
- 生成结果先通过 `learningai.ParseMnemonic` 校验，再由用户显式保存为个人草稿；模型来源在 `ai_assistance` 中记录。
- Apple、Android/Desktop、Flutter 均提供知识点助记入口、策略选择、预览授权、草稿保存、主动回忆和知识点练习。
- 回忆分析使用独立 `mnemonic-recall-v1` 同意，按内容、策略、延迟区间、自报结果和提示聚合，不保存答案正文，不修改掌握度。

### 12.2 关键实现位置

- 内容模型与校验：`services/knowledge/internal/content/mnemonic.go`
- 内容治理复用：`services/knowledge/internal/content/lesson.go`
- 权威上下文：`services/knowledge/internal/server/mnemonic.go`
- 生成契约：`services/mistake/internal/learningai/mnemonic.go`
- 生成编排：`services/mistake/internal/server/learning_mnemonic.go`
- 回忆证据：`services/mistake/internal/server/learning_mnemonic_recalls.go`
- REST：`services/gateway/internal/server/handlers_learning_coordination.go`
- Flutter：`clients/flutter/lib/features/knowledge/mnemonic_page.dart`
- Apple：`clients/ios/App/SharedApp/MnemonicView.swift`
- Compose：`clients/android/shared/src/commonMain/kotlin/com/exercitare/shared/ui/MnemonicSection.kt`

### 12.3 保留决策

独立复习排程没有随首版自动扩张。先通过真实使用频率、延迟回忆和应用练习证据评估需求；若后续需要通用复习目标，再按 §8 完成协议、迁移和四端兼容性评审。

### 12.4 验证记录

- `go test ./... -count=1` 与 `go vet ./...` 通过。
- 真实 PostgreSQL 空库应用全部迁移，并按 `000058 → 000057 → 000056` 回滚后重建通过；knowledge 与 mistake 全量数据库测试通过。
- Flutter 格式检查、静态分析和全量测试通过；Android/Desktop `:shared:jvmTest` 通过。
- Swift 237 项核心测试通过；macOS App 构建通过；iPhone 17 模拟器 6 项 App 测试通过，1 项按既有条件跳过。
- devstack 真实 HTTP 联调完成：知识点上下文、预览、mock 生成、个人草稿、独立审核发布和回忆聚合全部通过，标记 `MNEMONIC_E2E_OK`。
- 真实模型的数学质量、适龄性和专业审核仍需单独验收，mock 结果不作为内容质量认证。
