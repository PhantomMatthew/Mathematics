# 错题整理 App 架构设计文档

> 版本：v1.9（新增并行 Flutter 跨平台客户端首版；保留 Swift/Kotlin 原生实现；v1.8 全仓审核与可靠性修复；v1.5 REST 边缘网关/devstack；v1.2 消息队列改用 Kafka；v1.1 微服务架构定稿）
> 本文档是后续开发的架构基准，所有实现决策应与此对齐；变更需先更新本文档。

## 目录

1. [产品定位与核心价值链](#1-产品定位与核心价值链)
2. [技术选型决策](#2-技术选型决策)
3. [整体架构全景](#3-整体架构全景)
4. [客户端架构（四个目标平台，三套实现）](#4-客户端架构四个目标平台三套实现)
5. [后端架构（Go）](#5-后端架构)
6. [数据库设计（PostgreSQL）](#6-数据库设计)
7. [离线优先与同步协议](#7-离线优先与同步协议)
8. [复习引擎](#8-复习引擎)
9. [变式题生成（LLM）](#9-变式题生成)
10. [多学科知识体系](#10-多学科知识体系)
11. [非功能性设计](#11-非功能性设计)
12. [toB 扩展预留](#12-tob-扩展预留)
13. [演进路线](#13-演进路线)

---

## 1. 产品定位与核心价值链

面向学生的错题整理工具，核心价值链：

**录入（拍照/OCR）→ 归类（学科/知识点/错因）→ 复习（间隔重复）→ 举一反三（LLM 变式题）→ 诊断（知识体系 + 薄弱分析）**

四个功能模块通过「知识点」实体互相咬合：

```
                    ┌─────────────┐
        枢纽         │  知识体系     │ ← 种子数据 + LLM 辅助标注
               ┌───→│  树 + 脉络图  │←──┐
               │    └──────┬──────┘   │ 薄弱前置诊断
               │ 打标/跳转  │ 染色      │
   ┌───────────┴──┐  ┌─────▼─────┐  ┌─┴───────────┐
   │ 错题本(录入/OCR)│→│  复习引擎   │→│ 举一反三(LLM生成)│
   └──────────────┘  └───────────┘  └─────────────┘
        错因/知识点标签    间隔重复      交叉验证 + 判分回灌
```

---

## 2. 技术选型决策

| 层 | 决策 | 理由 |
|---|---|---|
| iOS + macOS | Swift + SwiftUI **单工程双 target**，MVVM，GRDB（本地库），BGTaskScheduler | Apple 生态复用率最高：Domain/Data/Sync 全复用，UI 复用 70%+；相机/Vision 文档检测、本地通知、打印等系统能力体验最好 |
| Android + Windows | Kotlin + **Compose Multiplatform**（KMP 模块结构），MVVM，Room（Android）/ Room KMP 或 SQLDelight（Desktop），WorkManager / JVM 调度，CameraX + ML Kit（Android） | Compose Desktop 覆盖 Windows：domain/data/sync 层双端复用，仅桌面 UI 新写，团队零新增语言 |
| Flutter 并行客户端（iOS / Android / macOS / Windows） | Flutter + Dart，Riverpod 依赖、Drift/SQLite、Dio、flutter_secure_storage；首版 UI 以 Controller + Repository 驱动 | 与原生端并行而非替换；复用 REST/同步协议与共享算法规格，端内代码独立，降低一套跨端 UI 同时阻塞全部平台的风险 |
| 后端 | **Go 微服务**：Kratos 框架 + gRPC（服务间同步调用）+ pgx + sqlc + golang-migrate | 国内云厂商 SDK 齐全；Kratos 集成注册发现/配置/链路追踪，微服务样板代码少 |
| API 网关 | APISIX | JWT 校验、限流、路由、灰度，云原生生态成熟 |
| 注册/配置中心 | Nacos | 服务发现 + 配置热更新（LLM 路由规则、配额开关都走配置中心） |
| 数据库 | **PostgreSQL 15+**（每服务独立 schema，逻辑隔离） | JSONB、tsvector、物化视图、pgvector、递归 CTE 特性沿用 |
| 消息队列 | **Kafka**（KRaft 模式） | 服务间事件驱动协作的骨干：mistake.created / ocr.completed / generation.completed 等。变更记录：v1.1 曾选 RocketMQ（事务消息+延迟消息有吸引力），v1.2 应决策改用 Kafka——**失去的能力及补偿**：无事务消息 → 保留 outbox relay 组件；无延迟消息 → 复习提醒/超时兜底用 Redis ZSET 延迟队列（pkg/delayqueue，后续实现） |
| 缓存 | **Redis** | 微服务化后有正当理由：登录态、网关限流、知识体系缓存、分布式锁 |
| 对象存储 | 阿里 OSS / 腾讯 COS，客户端 STS 直传 | 图片不经过业务服务器 |
| LLM | **DeepSeek + Qwen**（均为 OpenAI 兼容 API），由独立 llm-gateway 服务承载；Kimi/Kimi Coding Plan/GLM 可配置接入 | 生成用性价比模型，交叉验证换厂商，仲裁用 deepseek-reasoner |
| OCR | Mathpix（公式）+ 云厂商通用 OCR；自托管 **PaddleOCR** sidecar；Kimi/Kimi Coding Plan/GLM 视觉模型 | 异步识别 + 用户确认闭环 |
| 可观测性 | OpenTelemetry + Jaeger（链路）、Prometheus + Grafana（指标）、Loki（日志） | 微服务排障的前提条件 |
| 部署 | Kubernetes（初期用托管 ACK）+ Harbor 镜像仓库 | 服务独立伸缩、滚动发布 |

**Flutter 决策变更（v1.9）**：保留现有 Swift/Kotlin 原生端，新增独立 `clients/flutter/` 并行客户端；只统一后端契约、同步协议与算法测试规格，不宣称三套端侧实现功能已经完全对齐，也不引入 RN。

**明确否决项**：初期不引入 ES，初版不做 Python SymPy 验算 sidecar（交叉模型验证替代，后续作为可插拔层加回）。

> **架构变更记录**：v1.0 为模块化单体（单代码库三进程）；v1.1 应需求改为**微服务架构**（见 §5）。已记录的代价：运维体系（k8s/链路追踪/CI 流水线数量）显著变重，私有化交付需 all-in-one 打包方案兜底（§12）；换取的是服务独立伸缩、独立发布与团队并行开发边界。

---

## 3. 整体架构全景

```
┌─ 客户端（iOS / macOS / Android / Windows）───────────────────┐
│  Swift / Kotlin / Flutter 三套实现；功能范围按客户端版本裁剪     │
│  错题本 │ 复习 │ 练习 │ 知识体系 │ 统计 │ 导出                  │
│  离线优先：本地 DB 驱动界面，按同步协议增量 push/pull            │
│  移动端拍照录入；桌面端图片导入/截图粘贴（按实现裁剪）           │
└──────────────┬─────────────────────────────────────────────┘
               │ HTTPS + JWT
┌──────────────▼─────────────────────────────────────────────┐
│  API 网关（APISIX）：鉴权 / 限流 / 路由 / 灰度                 │
└──────────────┬─────────────────────────────────────────────┘
               │
┌──────────────▼─────────────── 微服务集群（K8s）─────────────┐
│  user-svc      mistake-svc    review-svc    knowledge-svc    │
│  practice-svc  ocr-svc        stats-svc     export-svc       │
│  llm-gateway   notification-svc                              │
│                                                              │
│  同步调用：gRPC（protobuf 契约）                              │
│  异步协作：Kafka 事件（mistake.created / ocr.completed /       │
│            generation.completed / practice.graded ...）       │
├─────────────────────────────────────────────────────────────┤
│  PostgreSQL 15+（每服务独立 schema）│ Redis │ 对象存储（STS 直传）│
│  Nacos（注册/配置）│ OTel + Jaeger + Prometheus + Loki        │
└─────────────────────────────────────────────────────────────┘
```

模块依赖规则：
- 服务间只允许两种通信：**gRPC 同步调用**（查询/命令）与 **MQ 事件**（状态变更通知）；禁止跨服务直连数据库
- llm-gateway 只被 practice-svc 内部调用（gRPC 不暴露到 API 网关），防 LLM 能力被当免费代理
- 每个服务独立部署、独立伸缩、独立 CI 流水线

---

## 4. 客户端架构（四个目标平台，三套实现）

### 4.0 平台矩阵

| 客户端实现 | 目标平台 | 技术栈与复用关系 |
|---|---|---|
| Swift 原生 | iOS / macOS | Swift + SwiftUI 单工程双 target；Domain/Data/Sync 复用，macOS 桌面交互单独适配，不使用 Mac Catalyst |
| Kotlin 原生 | Android / Windows | Compose Multiplatform；`:shared` 复用 domain/data/network/sync，桌面 UI 与平台适配层独立 |
| Flutter 并行 | iOS / Android / macOS / Windows | 独立 `clients/flutter/`；Flutter + Dart + Drift/SQLite，复用 REST、同步协议和算法测试规格，不与原生端共享端内代码 |

桌面端功能定位：**管理 + 学习 + 统计 + 导出**场景（错题整理、复习、练习、知识体系浏览、学习统计、PDF 导出打印），无相机——录入降级为图片导入 / 截图粘贴（OCR 流程不变）。移动端仍是拍照录入的主战场。

Flutter 当前覆盖登录/会话恢复、catalog 同步、错题离线 CRUD 与完整详情/关联编辑、自定义标签管理、本地搜索与组合筛选、冲突快照、死信原因/重试/丢弃、push/pull、今日复习与离线评分、知识树/详情/lineage/diagnosis 权威 overlay 与本地近似降级、MANUAL/KP/SMART 练习与 practice_data 只读缓存、统计与薄弱分析、PDF 在线导出（组合筛选、历史分页、有界轮询与预签名链接打开）、题干及知识点公式渲染、设置与登出清场、窄/宽屏响应式，以及移动端拍照/相册、macOS/Windows 文件图片录入、STS 上传、有界 OCR 轮询与确认/放弃。iOS/Android 另接 Firebase 推送、令牌注册刷新、前后台本地通知和 Workmanager 周期同步；后台 isolate 使用独立 Drift 连接并在完成后关闭。

原生 iOS/macOS 与 Android/Windows 均支持错题离线新建、编辑、删除，以及题干/解析搜索和学科、知识点、标签、掌握度组合筛选。手动新建与拍照录入共用本地 create mutation；删除经确认后写 tombstone 与 delete mutation，均经既有防抖同步上行，不依赖在线搜索。

iOS 已接 APNs 权限、令牌上报与通知触发同步；Android 已接 FCM 令牌上报、Android 13+ 通知权限和系统通知。FCM 使用 data-only 载荷，前后台消息均经客户端 Service 统一展示并触发同步；Android 周期 WorkManager 继续作为同步兜底。macOS/Windows 不使用移动推送。

三套客户端的专用 LaTeX 字段均使用端内原生渲染，不依赖 WebView 或 CDN：Apple 使用 SwiftMath，Kotlin 使用 Compose Latex + KaTeX 字体，Flutter 使用 flutter_math_fork；覆盖错题详情、今日复习、练习作答、成绩单与知识点公式。

原生 iOS/macOS 与 Android/Windows 的知识树及本地染色继续离线可读，知识点详情、前后置脉络和薄弱诊断接入 `/knowledge/points/*` 在线权威接口；支持关联知识点跳转、公式渲染和失败重试，不把本地近似结果伪装成服务端诊断。薄弱统计项也可进入知识点详情。

原生 iOS/macOS 与 Android/Windows 均有独立统计页，复用 `/stats/overview`、`/stats/weakness`、`/stats/trend`：展示六项总览、薄弱知识点与新增/复习/掌握趋势，支持学科及近 7/30/90 天筛选。总览保持全局口径，学科只筛选薄弱与趋势；图表分别由 SwiftUI Canvas、Compose Canvas 绘制，无额外图表依赖。统计为在线功能，不提供伪造的离线数据。

### 4.1 分层（各客户端一致）

```
UI 层        Screen/View/Widget + ViewModel/Controller（SwiftUI / Compose / Flutter）
Domain 层    UseCase / 领域模型 / 复习算法（纯逻辑，不依赖框架，可单测）
Data 层      Repository（单一数据源门面）
             ├─ LocalDataSource（GRDB / Room / Drift）
             └─ RemoteDataSource（API）
Infrastructure  网络 / 数据库 / 相机 / 推送 / 日志
```

依赖方向严格单向：UI → Domain → Data。Repository 对上层屏蔽数据来自本地还是云端。

### 4.2 功能模块

```
Capture     拍照录入（移动端：Vision / ML Kit 文档检测、裁切校正、压缩 ≤500KB；
            桌面端：图片文件导入 / 截图粘贴，复用同一 OCR 上传管线）
Mistake     错题列表/详情/编辑、知识点树选择器
Review      今日复习队列、遮挡答案自评、结果记录
Practice    举一反三套卷（创建/答题/计时/成绩单）
Knowledge   知识地图、知识点详情、脉络图
Stats       薄弱知识点雷达图、趋势图表
Export      组卷 + PDF 生成/预览/打印
Sync        同步引擎（横切）
```

### 4.3 工程结构

**Apple 平台（iOS + macOS，单 Xcode 工程双 target）：**

```
Targets:   Exercitare(iOS) / ExercitareMac(macOS)
Packages:  Features/*（跨平台 UI，平台差异用 #if os(macOS) 隔离）
           Domain / Data / Core(Networking, Persistence, Sync, ImagePipeline) / DesignSystem
```

**Kotlin 平台（Android + Windows，Gradle KMP 多模块）：**

```
:shared               # KMP 共享层：domain / data / network / sync / database 抽象
:shared:androidMain   # Android 实现（Room、WorkManager、DataStore）
:shared:desktopMain   # Desktop 实现（Room KMP 或 SQLDelight JVM、协程调度器）
:app                  # Android 应用（:feature:* UI 模块）
:desktop              # Windows 桌面应用（Compose Desktop UI，快捷键/窗口管理/系统托盘）
:core:designsystem    # Compose 设计系统，两端共用
```

**Flutter 并行客户端（四个目标平台同码，`clients/flutter/`）：**

```
lib/core/             # 平台无关模型、复习算法、同步引擎与调度
lib/data/             # Dio API、安全会话、Drift 本地库、Repository
lib/features/         # auth / capture / mistakes / review / knowledge / settings / shell
lib/shared/           # AppController、作用域与共享 UI
test/                 # 核心、数据层与 Widget 测试
tool/                 # 真实 devstack 冒烟、Gradle 镜像 init 脚本
```

### 4.4 桌面端专项

- **本地库**：SQLite（GRDB / Room KMP / Drift）的逻辑实体与同步语义一致，物理 schema 可随端内持久化库独立演进——桌面端只是又一个同步节点
- **录入降级**：原生桌面端使用图片导入（文件选择/拖拽）+ 截图粘贴（监听剪贴板），图像预处理简化为压缩，透视校正跳过；Flutter macOS/Windows 提供文件选择和同一 OCR 上传管线，不声明截图粘贴能力
- **分发与自动更新**：
  - macOS：开发者签名 + 公证（notarization），分发走 dmg + Sparkle 自动更新（或 Mac App Store，二选一）
  - Windows：MSIX 打包签名（或 MSI + WinSparkle），自动更新内置
- **桌面独有交互**：原生端支持全局快捷键（如截图快捷键唤起录入）、多窗口（错题详情独立窗口）、菜单栏/系统托盘常驻；Flutter 首版不声明这些能力
- **推送降级**：桌面端不用 APNs/FCM，异步任务完成靠「下次同步拉到 + 应用内轮询」

### 4.5 脉络图渲染策略

- MVP：纵向分层时间线式（前置链按深度分层，层内均分坐标），SwiftUI Canvas / Compose Canvas 原生绘制
- V2：自由缩放网状图用 WebView 内嵌 ECharts（局部 WebView 的合理例外，JSBridge 注入数据）

### 4.6 跨端一致性保障

- 复习算法、同步合并规则写成平台无关规格文档 + 共享测试用例 JSON，Swift（iOS/macOS）、Kotlin（Android/Windows）、Dart（Flutter 四目标平台）三套端侧实现分别用同一规格验证
- API 契约先行（OpenAPI），传输 snake_case，端内转驼峰
- CI：SwiftLint / ktlint+detekt / flutter analyze，以及各端 Domain 层单测（覆盖率目标 80%+）；Flutter 还需 Widget 测试与 devstack 真实后端冒烟

---

## 5. 后端架构（微服务）

### 5.1 服务清单与数据归属

| 服务 | 职责 | 拥有的表（schema） | 伸缩特征 |
|---|---|---|---|
| **edge-gateway**（services/gateway） | **REST 边缘**：openapi.yaml 契约 → gRPC 转译（统一错误包络/ETag/协议版本头）；dev 对象存储（/uploads/sts + 本地盘直传）；llm-gateway 不暴露 | 无 | 按流量 |
| **api-gateway**（APISIX） | 生产前置：JWT 校验、限流、灰度（HTTP 转发 edge-gateway；本地联调可省略，客户端直连 9080） | 无 | 按流量 |
| **user-svc** | 注册登录、用户资料、JWT 签发/刷新 | users | 低 |
| **mistake-svc** | 错题 CRUD、标签、知识点关联、全文检索、同步 push/pull | mistakes, tags, mistake_kps, mistake_tags, sync_tombstones | 高（核心读写） |
| **ocr-svc** | OCR 任务调度、调供应商、AI 知识点推荐 | ocr_tasks | 按任务量弹性 |
| **review-svc** | 复习计划、复习记录、间隔重复算法、掌握度状态机 | review_plans, review_logs | 中 |
| **practice-svc** | 变式生成管线编排、交叉验证、练习套卷、判分 | generation_tasks, generated_problems, practice_sets, practice_items, practice_attempts, prompt_templates | 高（LLM 任务，HPA 弹性） |
| **llm-gateway** | LLM 统一接入：Provider 适配、路由、熔断、计量、配额 | llm_usage_logs | 按 LLM 调用量 |
| **knowledge-svc** | 知识点树、脉络边、溯源/诊断查询、种子数据运营 | knowledge_points, knowledge_edges, subjects | 低（读多缓存） |
| **stats-svc** | 统计报表、物化视图刷新调度、雷达图数据 | mv_kp_weakness（只读各服务明细） | 低 |
| **export-svc** | PDF 组卷导出、打印排版 | 无（gRPC 拉取数据） | 按任务量 |
| **notification-svc** | APNs/FCM 推送、推送令牌管理 | push_tokens | 低 |

粒度说明：export-svc 与 stats-svc 体量小，若团队人少可并入 practice-svc / knowledge-svc，表归属不变，后续再拆——**服务粒度以「独立伸缩需求」和「团队并行边界」为准，不为拆而拆**。

**REST 边缘决策（v1.5）**：客户端按 openapi.yaml 说 REST/JSON，服务间是 gRPC。曾评估 APISIX grpc-transcode 插件，因其要求 proto 携带 google.api.http 注解（侵入契约）且错误语义是 gRPC status JSON（与 openapi 的扁平错误包络冲突）而否决；最终落地为独立 Go 服务 **services/gateway**（纯标准库 net/http，零新增依赖）：REST 路径 → 上游 gRPC 转译，`"CODE: 消息"` 前缀约定映射 HTTP 状态码，sync 的 bytes payload 以内嵌 JSON 对象直传（禁止 protojson base64），catalog 域按 §5.3 of SYNC_PROTOCOL 用 version 参数 + ETag/304。

**头像上传（安全）**：`POST /uploads/sts {purpose:"avatar", file_ext:jpg|png|webp}` → key `avatars/{user_id}/{uuid}.{ext}`（响应附 `max_bytes=1048576`/`content_type`）；客户端直传后 `PATCH /users/me {avatar_key}`，**user-svc**（持 `pkg/storage`，`OBJECT_STORAGE=s3`）校验 key 严格归属调用者前缀（拒绝他人 key/路径穿越/非白名单扩展名）并 Stat+读头 12 字节复核对象存在、≤1MB（预签名 PUT 无法在签名层限长，故服务端复核，违规对象删除）、Content-Type 不为非图片、魔数与扩展名一致。`users.avatar_key`（迁移 000028）存 key，`avatar_url` 列仅作遗留只读；`avatar_url` 新写入一律 400 `AVATAR_URL_DEPRECATED`。读（GetMe/UpdateMe/Login）返回 `avatar_url` = key 派生的 1 小时预签名 GET（`response-content-type` 按扩展名覆盖，不信任元数据），无 key 老账号透传遗留 URL，另附 `avatar_key`。替换/清除/注销时旧对象 best-effort 删除（注销同事务清 key，避免冷静期恢复后悬空）。local 模式不做对象 Stat，`avatar_url` 为 `GATEWAY_PUBLIC_BASE/uploads/dev/{key}`（需 Bearer 读取）。

**对象存储（v1.5）**：统一 S3 兼容 API（pkg/storage，`OBJECT_STORAGE=local|s3`）。s3 模式下 `/uploads/sts` 签发**预签名 PUT**（15 分钟，客户端对含 `X-Amz-Signature` 的 URL 免 Bearer——双鉴权会被 S3 拒绝）；导出产物入桶 `exports/{job_id}.pdf`，DB 存 `s3://bucket/key` 标记，`GetExport` 时换发 1 小时预签名 GET。local 模式保留网关本地盘直传（零依赖开发）。dev 用 **SeaweedFS**（Apache-2.0；MinIO 官方 2025 年起限制公开分发——Docker Hub 需登录、dl.min.io 二进制下线，dev 拉取不可靠；且 Apache-2.0 对 toB 私有化分发更友好）；生产可换 MinIO / 阿里 OSS / AWS S3，仅换 endpoint 与凭证。注意 SeaweedFS 对带签名请求强制要求配置 S3 身份文件（匿名仅放行未签名请求）。

### 5.2 服务间通信

**同步调用：gRPC + protobuf**。proto 契约集中管理（monorepo `/proto`），CI 做 breaking-change 检测（buf）。典型调用：

```
api-gateway → mistake-svc / review-svc / practice-svc / knowledge-svc（客户端请求路由）
practice-svc → llm-gateway（生成/验证/判分）
practice-svc → mistake-svc（取错题内容组装生成上下文）
stats-svc → mistake-svc / review-svc（报表数据，优先走事件冗余而非实时调用）
export-svc → mistake-svc / practice-svc（组卷数据）
```

**异步事件：Kafka**。事件信封统一 `{event_id, event_type, occurred_at, trace_id, payload}`，消费方按 `event_id` 幂等去重。同一用户的事件按 `user_id` 作 key 分区保证顺序。**新消费组起始位点为 FirstOffset**（v1.5 修复：LastOffset 会丢失「事件发布 → 消费组首次订阅建立」窗口内的事件，outbox 已标 published 不会重投，事件就此丢失；重放历史由 processed_events 幂等兜底，是安全噪声）。**消费失败语义（v1.7 修复钉死）**：handler 失败原地退避重试（200ms 起翻倍封顶 5s ×8 次 ≈40s，消费方幂等故安全）→ 超限投 `{topic}.dlq` 死信主题并提交 offset（日志关键字「消费死信」，不阻塞分区）→ 死信不可用时 Subscribe 返回错误、offset 不提交，进程退出由重启重投。旧实现「失败不提交继续 fetch」在 offset 累积提交语义下会丢事件（后续消息的成功提交覆盖失败位点），已由失败重投/死信冒烟测试钉死。**环境隔离：`KAFKA_TOPIC_PREFIX`**（v1.7 末批）——多套环境共享同一 broker 时给物理 topic 名统一加前缀（devstack 固定 `dev.`，冒烟测试与生产默认空前缀）；逻辑名（代码常量与 outbox_events.event_type）不变，前缀只在 pkg/eventbus 的 publish/subscribe/EnsureTopics/死信投递四处经 `resolveTopic` 统一解析，relay 投递时由 publisher 包装层加前缀，存量 outbox 行无需迁移。Topic 清单：

| Topic | 生产者 | 消费者 | 用途 |
|---|---|---|---|
| mistake.created | mistake-svc | ocr-svc | 触发识别（含图片 URL） |
| mistake.recognized | ocr-svc | mistake-svc, notification-svc | 回写识别结果 + 推送确认提醒 |
| review.completed | review-svc | stats-svc | 统计聚合数据源 |
| generation.completed | practice-svc | notification-svc | 「练习卷已备好」推送 |
| assignment.assigned | org-svc | notification-svc | 「新作业」推送（学生；创建/重新派发成功后，每人一次） |
| assignment.due_soon | org-svc | notification-svc | 截止前按 `reminder_offsets_hours`（缺省 24h）仍未完成的学生提醒 |
| assignment.nudge | org-svc | notification-svc | 教师「一键催交」给未完成学生的推送（`assignment` 类别） |
| assignment.due_summary | org-svc | notification-svc | 截止后给布置教师的「X/Y 人已完成」汇总（仅聚合计数，每作业一次） |
| practice.graded | practice-svc | review-svc, stats-svc | 判分回灌掌握度（§8.4） |

### 5.2.1 通知偏好与免打扰（notification-svc，迁移 000029）

- **数据**：`notification_preferences`（每用户一行，无记录 = 默认全开、无免打扰；类别列 `review/assignment/system_enabled`，免打扰 `quiet_start/quiet_end`（HH:MM 本地时间）+ `quiet_timezone`（IANA），`start > end` 表示跨午夜，`start = end` 非法）与 `notification_deferred`（免打扰延后队列）。
- **接口**（gateway REST）：`GET/PUT /notifications/preferences`，PUT 为整体替换（缺失类别重置为开、缺失/`null` 的 `quiet_hours` = 取消免打扰）；严格校验，400 错误码 `INVALID_NOTIFICATION_CATEGORY` / `INVALID_CATEGORY_VALUE` / `INVALID_QUIET_TIME` / `INVALID_TIMEZONE` / `INVALID_QUIET_HOURS`，详见 openapi.yaml。
- **类别映射**：复习提醒（延迟队列 worker）→ `review`；`assignment.assigned/due_soon/due_summary` → `assignment`；`mistake.recognized`、`generation.completed` 及任何未知类型（含 SendPush 补偿通道未带 `data.type`）→ `system`。
- **发送前决策**（`internal/policy`）：① 类别关闭 → 丢弃（日志记原因，不重试，事件仍记 `processed_events`）；② 处于免打扰：`system` 丢弃，`review`/`assignment` 延后到免打扰结束的本地时刻（取 now 之后最近一次 `quiet_end`，按 IANA 时区含夏令时）；若延后后时刻不早于事件 `expires_at`（作业事件携带；复习提醒无过期）则丢弃；③ 否则立即发送。
- **幂等**：Kafka 事件的「去重标记 + 偏好决策 + 延后记录」在同一事务，重复事件不会重复入延后队列。延后推送由 `DeferredWorker` 轮询 PG 认领（`SKIP LOCKED`，认领即删，at-most-once；DB 故障时放回 1 分钟后重试），到点**重新套用偏好**（期间改了偏好则按新偏好丢弃/再延后）并再次检查 `expires_at`。
- **环境变量**：`NOTIFICATION_DEFERRED_POLL_INTERVAL`（Go duration，默认 `30s`）。
- **账号注销生命周期**（与 org-svc 同套路，无新迁移）：以 `users.deleted_at` 为唯一事实源，notification-svc 订阅 `user.deleted` / `user.restored`（`processed_events` 幂等；标记 event_id 由 `consumer|event_id` 派生 UUIDv5，避免多服务共库时被 org-svc 的同一事件标记误判重复），并每 10 分钟 sweeper 对账（覆盖事件丢失 / 冷静期自然届满）。
  - 冷静期内：清空该用户 `notification_deferred`；之后任何发送路径（Kafka 事件、复习提醒、延后 worker、SendPush）发送前检查 `deleted_at`，**一律丢弃**（原因 `account_deleted`，不重试）；偏好与设备令牌保留。
  - 冷静期内恢复（`user.restored`）：不删任何数据，偏好原样保留，推送自动恢复。
  - 冷静期届满：删除偏好、延后队列与设备令牌（不可逆）。冷静期取 `NOTIFICATION_USER_DELETE_COOLING_DAYS`，其次 `USER_DELETE_COOLING_DAYS`，缺省 15（须与 user-svc 一致；≤0 表示注销即清除）。
- **取舍**：偏好读取失败时事件返回错误由 Kafka 重投（不 fail-open 以免违反用户的关闭意愿）；教师的 `due_summary` 同属 `assignment` 类，随教师本人的偏好处理。

### 5.2.2 错题搜索、标签与批量操作（mistake-svc，迁移 000031）

- **标签**：`GET/POST /tags`、`PATCH/DELETE /tags/{id}`、`PUT/DELETE /mistakes/{id}/tags/{tag_id}`（经 gateway → mistake-svc gRPC）。规则：每用户 ≤50 个自有标签（系统预置不计）、名称 trim 后 1..20 字符、无控制/零宽字符、同用户内大小写不敏感唯一、每题 ≤10 标签。唯一性/上限不建唯一索引（历史数据可能已有重名，会使迁移失败），改由「每用户 `pg_advisory_xact_lock` + 事务内校验」串行保证，REST 与 sync push 走同一套 `checkTagWrite`；`lower(name)` 部分索引加速查重。删除标签＝软删 + 摘除 `mistake_tags` + 推进受影响错题 `sync_seq`（其他设备经 pull 收敛，见 SYNC_PROTOCOL §7.1）。
- **搜索**（`GET /mistakes?q=`）：选用 **`pg_trgm` + `ILIKE '%q%' ESCAPE '\'`**，不用 tsvector/zhparser（中文分词扩展非托管库通用，且用户期望是子串匹配）。覆盖 `content->>'stem_text'`、`stem_latex`、`analysis`、`my_answer`（笔记）与关联知识点名称（SQL 内 EXISTS 读 `mistake_kps`/`knowledge_points`）。`q` trim 后 ≤50 字符、无控制字符，`% _ \` 先转义再拼接，且始终参数化。迁移内 `CREATE EXTENSION IF NOT EXISTS pg_trgm`（000001 已创建，幂等；需超级用户或受信扩展）并新增 GIN trgm 索引。取舍：trgm 对 <3 字符的词无法用索引（回退为按用户 + 时间索引扫描后过滤）；多列 OR + EXISTS 使规划器不走 BitmapOr，实际靠 `idx_mistakes_user_created` 先按用户缩小范围——对单用户数千～数万条错题足够；代价是写放大与索引体积（新增 4 个 trgm GIN 索引）。筛选还支持 `tag_ids`（AND 语义，≤10）、`subject_id`、`kp_id`、`mastery`、`created_from/created_to`（[from, to)）、`archived=exclude|only|include`，沿用 keyset 游标分页，只返回本人且未软删的错题。
- **归档**：`mistakes.archived_at`，默认列表隐藏；经 sync 下行 `archived_at`、上行可选 `archived`。
- **归档语义（迁移 000032）**：归档 = 移出「活跃学习集」，复习计划与历史（`review_plans`/`review_logs`）原样保留，取消归档后立即恢复且按原 `next_review_at` 到期。各服务口径：
  - review：今日队列 `GetTodayQueue` 与 catch-up（用户批量/逾期计划/日负载）排除归档错题，归档计划不被改期；归档错题仍可提交复习（作历史）。
  - notification：提醒到点触发时检查错题是否已归档/软删，是则不推送（Redis 延迟队列为至多一次，被抑制的提醒不补发，取消归档后由今日队列/catch-up 接管；检查查询失败时放行）。
  - practice：KP/SMART 取样（`ListMistakes` 显式 `archived=exclude`、SMART 经 review 队列）排除归档；MANUAL 与「生成相似题」由用户显式指定 ids，予以保留。export 仅按学科/筛选取样（无 ids 路径），默认排除。
  - stats/knowledge/org：总览、趋势 new/mastered、`mv_kp_weakness`（000032 重建，下次刷新生效，约 15 分钟）、knowledge `GetKpStats`、班级错题/逾期/薄弱点统计均排除归档；基于复习日志的统计属历史，不变。
  - 取舍：跨服务沿用既有 `deleted_at` 的**查询时 JOIN**（强一致、无回填、无事件延迟），而非「事件 + 冗余列」。`mistake.archived` / `mistake.unarchived` 仍经 outbox 在状态真实变化时发出（payload `mistake_id,user_id,archived`；幂等重复操作不发），目前无订阅者，供后续异步消费者使用。
- **批量**（`POST /mistakes/batch`）：`ids` 1..100 去重，`action` ∈ add_tag/remove_tag/archive/unarchive/delete；每项独立事务、逐项 `ok|not_found|error` + `changed`（false＝幂等空操作），部分成功整体 200；他人/不存在的错题统一 `not_found`；delete 复用软删语义（sync 墓碑）。
- **新增环境变量**：无（上限为代码常量：50/20/10/100/50）。

### 5.3 数据一致性

- **Outbox 模式**：业务写库与事件写 outbox 表在同一事务，relay 组件投递 MQ，保证「状态变更必发事件」
- **最终一致 + 幂等**：消费方落 `processed_events(event_id)` 去重表；不引入 TCC/分布式事务框架
- **跨服务数据冗余**：宁冗余不 join。先例：`practice_items.mistake_id`、`review_logs.user_id`；冗余字段以事件保持同步
- **禁止跨服务直连数据库**，schema 级账号权限强制隔离

**审查修正（2026-10-28，迁移 000019）**：同步写入在分配序号时持有域级共享事务锁，Pull 持排他事务锁跨越全部查询，并使用锁等待后的 READ COMMITTED 快照，避免提交乱序永久漏同步；游标过期仅依据显式清理边界。客户端冲突只确认单条 mutation，重建/Pull 保留未提交与失败变更，详见 `SYNC_PROTOCOL.md`。

### 5.4 关键链路示例：拍照录入（事件编排，v1.5 已端到端打通）

```
客户端 → POST /uploads/sts（edge-gateway 签发凭证）→ PUT 直传图片（dev：网关本地盘）
      → 错题创建走 sync push（离线优先；mistake-svc 写库，同事务 outbox 落 mistake.created）
  → ocr-svc 消费：建 ocr_tasks → worker 认领识别（mock/Mathpix/PaddleOCR/Kimi/Kimi Coding Plan/GLM）→ 调 llm-gateway 推荐知识点
       → gRPC 回写 mistake-svc（ApplyOcrResult，内部令牌）+ 发 mistake.recognized
  → mistake-svc：content / ocr_status=DONE（经 sync 下行到客户端）
  → notification-svc 消费：推送「识别完成」
  → 用户确认页（原图 | 识别文本 对照修正）→ POST /mistakes/{id}/confirm-ocr
       → review-svc 消费 mistake.confirmed 创建复习计划（初始间隔 1 天）
```

变式生成链路同理：practice-svc 编排「生成 → llm-gateway 验证 → 去重 → 入库」内部状态机，完成后发 `generation.completed`。

**生命周期修正（2026-10-28）**：无图片的手动创建和跨服务 `CreateMistake` 均在创建事务内发 `mistake.confirmed`，无需等待不存在的 OCR 任务。OCR 的 RPC 与事件携带同一个稳定 `result_id/event_id`，完整识别载荷保留原图；mistake-svc 只接受尚未应用且未被用户编辑/确认的识别结果，迟到事件不能改写人工内容或恢复被拒知识点。旧 DONE 数据在迁移时保护性回填。

视觉 OCR 还在 `ProblemContent.mistake_marks` 返回清晰可见的 `circle` / `cross` / `red_pen` 标记，并用 `question_count` 记录独立题目数；`questions` 可选承载逐题题干、答案、解析和各自标记，旧结果缺省时保留整图兼容路径。可选 `llm_incorrect` 三态字段表示 LLM 对学生作答的判断，仅 `true` 表示有明确证据的答错，`false/null` 不作为判错依据，`incorrect_reason` 保存一句判错证据；未作答或无法可靠判断不得猜测。原生文件夹批量录入允许单题图片直接导入；多题图片展开为独立题项，按每道题自己的标记与用户所选条件筛选，也可启用「LLM 判断错题」作为任一命中条件，不符合条件的题项和父 OCR 候选经既有删除同步清理。符合项由用户逐题勾选，多题拆分项分别创建错题并生成复习计划，未拆分的旧结果继续调用 confirm-ocr。批量识别支持暂停/继续，切换页面保留任务与进度，取消仅清理未导入候选。原生录入页提供本次运行内的拍照、手动和批量录入历史，可恢复待校对/待导入状态并仅重试未成功项；已成功错题不重复确认，登出或换号时清空历史。文本错题 `create` 与 `confirm-ocr` 在最终导入时按本人、同学科、题干去空白并忽略大小写查重，排除变式、归档、软删和已合并来源。OCR 命中后软删本次候选并返回既有错题（响应 ID 可不同于路径 ID）；文本创建命中返回 `DUPLICATE_MISTAKE` 和既有完整实体。两条路径均不重复创建复习计划，三端清理本地候选及其待上行创建队列。

OCR PROCESSING 与导出 RENDERING 任务使用 **10 分钟租约 + 唯一 claim_token**；worker 工作上下文限制为 9 分钟，轮询回收过期租约，所有终态/回队写入校验 token。OCR 的过期重试计入既有重试预算；导出按 claim 隔离产物路径，避免旧 worker 覆盖新产物。导出先扫描筛选候选，再对匹配结果应用 500 题上限，不再在筛选前丢弃较旧匹配项。

原生「错题组卷」复用 `RETEST_PAPER` 导出，支持全部错题、未掌握和知识点范围及顺序控制。A4 整卷包含姓名、班级、日期栏，每题独立留白作答区且不附答案解析；客户端轮询任务后可预览、打印、分享或保存 PDF。

### 5.5 工程结构（monorepo）

```
mistake-server/
├─ proto/                  # protobuf 契约（buf 管理，CI 查 breaking change）
├─ services/
│   ├─ user/               # 每服务标准结构：cmd/ internal/{domain,repo,server}/
│   ├─ mistake/
│   ├─ review/
│   ├─ practice/
│   ├─ llmgateway/
│   ├─ ocr/ knowledge/ stats/ export/ notification/
├─ pkg/                    # 共享：proto 生成码、中间件（鉴权/日志/trace）、错误码、outbox relay
├─ deploy/
│   ├─ helm/               # 每服务 chart
│   └─ compose/            # 本地开发一键起依赖（PG/Redis/Kafka/Nacos）
└─ migrations/             # 按 schema 分目录，各服务只管自己的迁移
```

每个服务：`Kratos 骨架 + sqlc + golang-migrate`，独立 Dockerfile、独立 CI 流水线、独立滚动发布。

### 5.6 服务治理与可观测

- **注册发现/配置**：Nacos；LLM 路由规则、配额、降级开关放配置中心热更新
- **链路追踪**：OTel SDK 全服务埋点，trace_id 贯穿 gRPC 与 MQ 事件信封——异步链路也能完整还原
- **指标**：每服务 RED（Rate/Error/Duration）+ 业务指标（OCR 成功率、生成验证通过率、LLM 成本/小时）进 Prometheus
- **熔断限流**：gRPC 客户端侧熔断（llm-gateway 对下游 LLM 供应商的熔断规则见 §9.2）；入口限流在 APISIX
- **本地开发**：`scripts/devstack.sh up|e2e|status|down` 一键全栈（复用 docker 中间件容器 mistake-pg:55432 / mistakes-dev-kafka:9092 / mistake-redis:56379，独立 mistakes_dev 库，迁移降级应用 + seedctl 灌种子 + 编译起全部服务 + gateway:9080）；`e2e` 子命令跑通「登录 → catalog 同步（ETag/304）→ STS 上传 → OCR mock → confirm-ocr → 同步下行 → 复习计划/评分 → 练习生成/判分（mock LLM）→ PDF 导出 → 知识树/统计」；随后跑扩展步骤 9-15（多教材/头像/班级作业催交/部分得分/通知偏好/标签搜索批量/K12 学段与跨学段错题，`e2e-extra` 可单跑；为可测 devstack 放宽 `ORG_MIN_COHORT=1`、`ORG_STATS_MIN_TENURE_DAYS=0` 与网关认证档限流，仅限本地）。compose 栈（deploy/compose）仍可用于隔离中间件

---

## 6. 数据库设计

### 6.1 Postgres 特性映射

| 需求 | 方案 |
|---|---|
| 错题内容（题干/公式/选项混排） | JSONB + GIN 索引 |
| 全文检索 | tsvector + GIN（中文用 zhparser/pg_jieba 扩展） |
| 服务间事件可靠性 | 每服务 `outbox_events` 表（业务写库 + 事件同事务），relay 投递 Kafka |
| 服务内轻量任务 | 队列表 + `FOR UPDATE SKIP LOCKED`（仅限服务内部使用，不跨服务） |
| 统计报表 | 物化视图 + pg_cron 定时刷新（CONCURRENTLY），stats-svc 负责调度 |
| 变式题去重 | pgvector（embedding）+ SimHash |
| 知识脉络 | 边表 + 递归 CTE |
| 同步 tombstone | 软删除字段 + 独立 tombstone 表 |

**数据归属规则**：每张表有且仅有一个属主服务（见 §5.1）；各服务使用独立 schema + 独立数据库账号，权限只覆盖本服务 schema，从数据库层面强制「禁止跨服务 join」。初期所有 schema 共用同一 Postgres 集群降低成本，任一服务数据量超标时可物理迁出独立实例。

### 6.2 核心表清单

| 表 | 用途 | 关键索引 |
|---|---|---|
| `users` | 用户（预留 `org_id`，见 §12） | phone 活跃行 UNIQUE（部分索引 users_phone_active_key，迁移 000015） |
| `subjects` | 学科 | — |
| `knowledge_points` | 知识点树（parent_id 层级，全局共享预置） | parent_id |
| `knowledge_edges` | 知识脉络 DAG（PREREQUISITE/RELATED/EXTENDS） | from_kp / to_kp |
| `tags` | 错因标签（user_id NULL = 系统预置，软删除） | — |
| `mistakes` | 错题（id 客户端生成 UUID，content JSONB，软删除） | (user_id, subject_id, created_at DESC) 部分索引；(user_id, updated_at) 同步索引；search_vector GIN |
| `mistake_kps` | 错题↔知识点（confirmed 区分 AI 推荐/用户确认） | kp_id 反查 |
| `mistake_tags` | 错题↔标签 | — |
| `review_plans` | 复习计划（interval/ease/next_review_at） | (user_id, next_review_at) 部分索引 |
| `review_logs` | 复习记录（FORGOT/FUZZY/REMEMBERED） | (user_id, reviewed_at) |
| `ocr_tasks` | OCR 队列 | status=PENDING 部分索引 |
| `generation_tasks` | 变式生成队列（记录生成 provider，验证路由排除用） | status=PENDING 部分索引 |
| `generated_problems` | 生成的变式题（content 结构与 mistakes 相同，confidence_score，embedding VECTOR） | mistake_id 部分索引；embedding HNSW |
| `practice_sets` | 举一反三套卷（MANUAL/SMART/KP 三种来源） | (user_id, created_at DESC) |
| `practice_items` | 套卷内题目（快照，冗余 mistake_id 供回灌） | (set_id, seq) UNIQUE |
| `practice_attempts` | 作答记录（graded_by: AUTO/LLM，reported 反馈通道） | — |
| `prompt_templates` | Prompt 模板（id+version 版本化） | — |
| `llm_usage_logs` | LLM 计量（token、成本微美元、耗时、成功率） | (user_id, created_at) |
| `sync_tombstones` | 删除标记（同步协议下行） | (user_id, deleted_at) |
| `mv_kp_weakness` | 物化视图：知识点薄弱度（错题数 × 未掌握 × 遗忘次数） | (user_id, kp_id) UNIQUE |

### 6.3 自动维护

- 触发器 `touch_updated_at`：UPDATE 时刷新 `updated_at`（同步游标依赖）
- 触发器 `mistakes_fts_update`：content/source 变更时重建 search_vector
- `knowledge_edges` PREREQUISITE 边插入时防环检测（递归 CTE），另有定期巡检

### 6.4 运维

- 备份：基础备份 + WAL 归档（PITR）
- 迁移：golang-migrate，DDL 全部入库管理
- 连接池：pgxpool 控制上限，量大后加 PgBouncer
- 扩展预案：`ENABLE ROW LEVEL SECURITY` 作为多租户纵深防御（当前不启用）
- 容量：10 万用户亿级行以内，单实例 + 只读副本足够；远期按 user_id 分片（Citus 或应用层）

---

## 7. 离线优先与同步协议

> **详细规格见 `SYNC_PROTOCOL.md`（v1.0）**——报文格式、sync_seq 游标、逐条裁决、冲突矩阵、错误码均以该文档为准。本章只保留原则性决策。

### 7.1 原则

**本地数据库是唯一事实来源**。UI 永远读写本地；同步引擎后台负责与云端对齐。

### 7.2 写入与读取路径

```
写入：UI → Repository → 本地 DB（sync_status=PENDING）→ SyncEngine 择机上传 → SYNCED
读取：UI ← Repository ← 本地 DB（即时响应，不依赖网络）
```

### 7.3 关键规则

- 记录 ID 由客户端生成 UUID（离线创建无主键冲突）
- 同步游标用**服务端单调序号 sync_seq**，不用 updated_at（时钟回拨/同毫秒并发会漏数据）
- 冲突策略：实体级 last-write-wins；append-only 事件（review_logs / practice_attempts）永不冲突；被覆盖版本本地保留 7 天快照
- 实体按 4 个同步域（user_data / review_data / practice_data / catalog）分组，独立游标并行同步
- 图片与数据分离同步：先传对象存储拿 URL 再同步记录，失败独立重试
- 推送幂等：`mutation_id` 去重，服务端 processed_mutations 表按 `SYNC_RETENTION_DAYS`（默认 90 天）留存，由后台任务清理（规则见 SYNC_PROTOCOL.md §8.2，迁移 000022）

### 7.4 接口约定

```
POST /sync/push                        批量上传 PENDING 变更（逐条裁决，≤200 条/批）
GET  /sync/pull?scope=&cursor=&limit=  拉取增量变更（含 delete 事件，≤500 条/页）
POST /uploads/sts                      获取对象存储直传凭证
```

原生 Android 同步由 WorkManager 驱动（有网约束 + 指数退避）；iOS/macOS 用 BGTaskScheduler + 前台触发补充；原生 Windows 桌面端在应用运行期间由协程定时器驱动。Flutter 首版只用应用内本地变更防抖、恢复前台与手动同步，不声明 OS 后台能力；应用关闭即停，下次启动补同步。

---

## 8. 复习引擎

### 8.1 算法（SM-2 简化版）

纯函数，位于各端 Domain 层，同一规格四方实现（Swift / Kotlin / Dart / Go），共享测试用例 JSON 校验一致性：

```
输入：ReviewState{interval_days, ease_factor, review_count, lapse_count} + 自评 Grade
Grade=REMEMBERED: interval ×= ease（初始 2.5）→ 1→3→7→15→30 天
Grade=FUZZY:      interval ×= 1.2，上限 7 天
Grade=FORGOT:     interval 重置 1 天，lapse_count+1，掌握度状态回退
首次录入：next_review_at = 次日
```

### 8.2 状态机

掌握度：`UNMASTERED → REVIEWING → MASTERED`，FORGOT 时回退。

### 8.3 队列生成与提醒

今日队列 = 本地查询 `next_review_at <= now`（到期错题 + 新错题配额），本地通知每日提醒，不依赖服务端推送也能闭环。

**漏复习补偿**（review-svc `internal/server/catchup.go`，后台周期任务，咨询锁保证多实例只跑一个）：计划逾期超过 `REVIEW_CATCHUP_GRACE_DAYS`（默认 3）天视为漏复习，按逾期从久到近分摊进「每日补课窗口」——每用户每天（含自然到期计划）最多 `REVIEW_CATCHUP_DAILY_CAP`（默认 10）条，窗口 `REVIEW_CATCHUP_WINDOW_DAYS`（默认 7）天，今天的槽为「立即到期」，其后为各天 UTC 零点；窗口放满则剩余计划保持原状待后续轮次，保证有界。只改 `next_review_at`，不动间隔/难度系数/遗忘次数、不写复习日志；UPDATE 触发 `sync_seq` 刷新，经 review_data 下行，并重排复习提醒。幂等：被改期的计划不再逾期，重复运行无变化；与 SubmitReviewLog/判分回灌共用行锁（`SKIP LOCKED` 跳过正被写的计划）。已软删错题的计划不处理。`REVIEW_CATCHUP_ENABLED=false` 关闭，`REVIEW_CATCHUP_INTERVAL` 默认 1h。

### 8.4 与变式题联动

- 变式题连续答对 2 次 → 掌握度从「自评」升级为「实测验证」
- 变式题答错 → 等效 FORGOT，重置源错题复习间隔；可一键转为新错题进入复习循环

---

## 9. 变式题生成

### 9.1 生成形态（按实现顺序）

| 形态 | 说明 | 优先级 |
|---|---|---|
| 同题变式 | 保留题型知识点，改数值/情境 | P0 |
| 同知识点新题 | 同知识点，题型可变 | P1 |
| 错因针对性出题 | 按错因设计陷阱 | P2（后期） |

### 9.2 LLM 网关

统一内部请求/响应模型，Provider 接口：

```go
type Provider interface {
    Chat(ctx context.Context, req ChatRequest) (*ChatResponse, error)
    Name() string
    SupportsStructuredOutput() bool
    Models() []ModelInfo
}
```

DeepSeek、Qwen 均为 OpenAI 兼容 API → **一个 `OpenAICompatibleProvider` 实现 + 两组配置实例**。本地模型（Ollama/vLLM）同样兼容，为 toB 私有化天然留口。

**MockProvider（v1.5）**：配置 `type: mock` 即启用确定性罐头响应（按 model id 区分路由：mock-generate/mock-verify/mock-arbitrate/mock-grade/mock-tag/mock-suggest-edges），罐头结构与各消费方解析器有契约测试；generate/verify 罐头答案刻意一致，使交叉验证在无真实 key 的联调/CI 环境完整走通。devstack 默认用 mock（`.devstack/llm-mock.yaml`），真实联调换成 config.example.yaml 的 DeepSeek/Qwen 配置即可。

路由配置（本地 YAML 启动；设置 `LLM_GATEWAY_CONFIG_DATA_ID` 后由 Nacos 拉取并热更新）：

```yaml
routes:
  generate_variant:  { primary: deepseek/deepseek-chat,  fallback: qwen/qwen-plus }
  verify_answer:     { primary: qwen/qwen-plus,          fallback: deepseek/deepseek-chat }
  tag_knowledge_point: { primary: deepseek/deepseek-chat }
  grade_answer:      { primary: deepseek/deepseek-chat }   # 主观题判分
  suggest_edges:     { primary: deepseek/deepseek-chat }   # 知识体系运营用
```

规则：
- **验证 provider 必须 ≠ 生成 provider**（generation_tasks 记录生成方，路由时排除）
- 熔断（sony/gobreaker）：连续失败切 fallback，半开探测恢复
- 重试仅限幂等错误（429/5xx/超时），优先换 provider 重试
- 不支持结构化输出的模型：prompt 约定格式 + 提取校验 + 失败重试
- 每次调用落 `llm_usage_logs`（配额、成本看板、供应商效果对比数据源）

### 9.3 生成管线与质量控制

```
错题 → ①特征提取（本地，不用 LLM）
     → ②生成（版本化 Prompt 模板，要求输出题干+选项+答案+完整解答，JSON Schema 约束）
     → ③验证管线
        第1层 格式校验（程序化）
        第2层 交叉模型验证：另一厂商模型独立求解，比对答案
              一致 → confidence=0.9 入库
              不一致 → deepseek-reasoner 仲裁；仍不一致丢弃重生成（≤2 次）
        第3层 用户反馈闭环（「题目有误」按钮 → 审核队列 → 反哺模板迭代）
     → ④去重（SimHash + pgvector embedding 相似度，防与原题/已有变式雷同）
     → ⑤入库（verify_method 标记）→ 推送
```

**决策记录**：初版不做 Python SymPy 验算 sidecar（避免多语言组件运维成本），交叉模型验证替代；若数学类误题反馈集中，作为可插拔的第 2.5 层加回，管线分层设计不变。

低置信度的题标 `NEEDS_REVIEW`，不直接推送或带「AI 生成，谨慎参考」标识。

#### 多学科基础（第一阶段）

- `subjects` / catalog 是学科 ID 与名称的唯一来源，ID 不代表固定学科；知识点、错题、练习继续使用现有结构，不新增科目专属服务。
- `knowledge-svc` 通过 `GetSubjectProfile(subject_id)` 返回学科策略。`pkg/subjectprofile/defaults.yaml` 内置数学、语文、英语、物理、化学；以 catalog 名称、配置 code 或 aliases 匹配，不依赖 `subject_id=1`。未配置的学科使用本学科名称和通用严格策略，绝不回退为数学。
- `SUBJECT_PROFILES_FILE` 可指定完整 YAML 配置，**替换**内置配置；只需在 knowledge-svc 配置并重启，非法/重复配置拒绝启动。文件格式见 `pkg/subjectprofile/README.md`（含可选 `partial_credit`，见下文「过程分/部分分判分」）。这只配置教学策略，不创建学科记录或补齐教材内容。
- 生成、独立验证、仲裁、异步判分均取实际学科策略；科目策略补充生成/验证/判分指令，LLM provider/model 仍按既有任务类型路由，验证排除生成方 provider 的硬约束不变。学科查询失败重试/报错，不用数学提示词兜底。
- 新任务使用通用 `subject_variant` 模板，填充 `SubjectName`。同一模板 ID 优先匹配本学科的 enabled `VARIANT` 版本，再取全学科模板；禁止取其他科目的版本。旧 `math_variant` 任务保持数学兼容，非数学任务自动改走通用模板。
- `generated_problems.subject_id` 保存生成时的学科；混合套卷按**每道题**路由判分，不能依赖可空的套卷学科。数学保留原有短答案即时判分；其他学科只有明确的单选项字母可即时判分，其余交给学科感知 LLM。非数学答案比较保留大小写、内部空格、标点及科学符号，避免把 `Co` 与 `CO`、`Polish` 与 `polish` 视为等价；严格比较可能保守拒绝同义表述，并不等于已实现语义等价引擎。
- OCR 推荐先取错题的实际科目及该科目候选知识点，仅向模型提供本学科目录，返回后再过滤不存在、跨科和重复 ID；目录为空或调用失败时降级为空推荐，不阻断识别。
- 发布先应用迁移 `000021`（历史生成题学科回填不改变同步序号），再更新 knowledge-svc、practice-svc 与 OCR worker。缺少来源元数据的孤立历史题需人工补正，不能猜测为数学。客户端只能从实际 catalog 选择学科，空目录、已删除/过期选择均不得默认为 ID 1。

本阶段不新增复合题结构、作文/听力专用能力、过程分/部分分或 UI 国际化；其他科目的教材目录与真实模型效果仍需内容建设及验收。

### 9.4 练习模式（独立模块）

套卷三来源：

| 来源 | 逻辑 |
|---|---|
| MANUAL 手选错题 | 勾选错题 → 每题生成 N 道变式组卷 |
| KP 按知识点 | 该知识点下掌握度低的错题 → 变式组卷 |
| SMART 智能推荐 | 高频错因 × 到期未掌握 Top N，本地规则引擎（不用 LLM 决策），首页「今日举一反三」 |

判分：客观题字符串比对即时出分；主观题留 `is_correct=NULL`，由判分 worker（practice-svc `internal/worker/grader.go`）轮询捞取，经 `grade_answer` 任务 LLM 判分（输出 is_correct + 简评），回写、`practice.graded` 事件、套卷完结算分同一事务；并发安全靠条件回写（`WHERE is_correct IS NULL`），重复判分不重复发事件。判分结果回灌 `review_plans`（见 §8.4）。

判分与收尾的一致性约束：

- **同一套判分规则**：REST 交卷与 `practice_data` 同步上行的作答共用 `grading.Objective`。同步上行的作答先入队，判分 worker 对客观题（选择、数值、程序输出等）直接比对并记 `graded_by='AUTO'`，不调用 LLM；只有主观题才进入 LLM。交给 LLM 的题面包含题干与小问的文字、LaTeX 以及代码块。
- **按套卷串行收尾**：交卷、同步上行、判分回写、死信、人工评分与死信重排队都先对 `practice_sets` 行加 `FOR UPDATE`，再改作答并判断是否完结；并发判完最后几道题不会互相看不到对方而漏掉收尾。
- **完结条件看库内状态**：套卷每道题都有作答且没有待判作答才完结。`SubmitAnswersResponse.pending_llm` 是整套卷当前仍待判的作答数，不是本次请求新增的数量，因此重试交卷不会把仍有待判主观题的套卷提前完结；`graded_auto` 仍只计本次新判的客观题。
- **留空即交卷**：客户端交卷时为留空的题也提交一条空作答并带稳定 `attempt_id`（Flutter 同时写入离线队列），服务端据此得知整卷已交；空白作答任何题型都直接判错（`AUTO`），不送 LLM。仍在同步途中的套卷不会被提前完结。
- **巡检兜底**：判分 worker 至多每 5 分钟巡检一次已满足完结条件却仍未完结的套卷并补收尾（迁移 `000054` 提供所需索引）。
- **生成失败可见**：`PracticeSetStatus.FAILED` 经 gRPC、REST 与同步下行透传，客户端据此停止等待并提示重新创建。

判分简评持久化到 `practice_attempts.grading_comment`（可空文本），与 `is_correct` / `graded_by` 同次条件回写，重复 grader 不得覆盖首个结果或简评。仅套卷 `FINISHED` 且作答实际已判分时，通过 `GetResult` / REST 成绩单的可选 `grading_comment` 纯文本字段返回；客户端应按文本展示，不作为 HTML。空简评、旧记录、客观题与未判作答兼容字段缺省。简评刻意不进入 attempt sync payload，避免在套卷完结前泄露解答；成绩单须从结果接口获取。

#### 过程分/部分分判分（迁移 `000026`）

- **开关**：学科策略 `partial_credit`（`pkg/subjectprofile`，经 `knowledge.SubjectProfile.partial_credit` 下发 practice-svc）。内置默认：语文/英语/物理/化学 `true`，数学与未配置学科 `false`；自定义 `SUBJECT_PROFILES_FILE` 缺省该字段即 `false`（旧文件兼容）。**仅 LLM 主观题**受影响；单选与确定性精确比对（`graded_by=AUTO`）恒为全对/全错。
- **LLM 输出**：`partial_credit=true` 的主观题用 `BuildPartialGradeMessages`，要求 `{score_ratio, is_correct, rubric:[{point, awarded, reason}], comment}`。学生作答置于 `<<<STUDENT_ANSWER_BEGIN/END>>>` 定界符内，system 声明其为数据非指令，作答/题面中的 `<<<`、`>>>` 被拆散防伪造定界符（二值 prompt 同）。
- **严格校验**（`ParsePartialGradeResult`）：`score_ratio` 必须是 JSON 数字；NaN/Inf/非数字拒绝；±0.05 内越界钳到 [0,1]，更大偏差（如 85 的百分制）拒绝而非钳成满分；`rubric` 1~12 条（超限拒绝，不截断），每条 `point` 非空且 `awarded` 为布尔；`point`≤120、`reason`≤200、`comment`≤500 个字符（rune）截断。
- **降级**：部分分输出畸形时，若同一响应含合法 `is_correct` 则降级为二值判分（`score_ratio`/`rubric` 存 NULL，记日志）；二者都不可用则按既有失败计数/死信路径处理（`grade_retry_count`，达 3 次转 `REVIEW` 死信，ops 重排队后重判）。
- **落库**：`practice_attempts.score_ratio`（double，CHECK 0..1，可空）与 `rubric`（jsonb，可空），与 `is_correct`/`grading_comment` 同一条件回写（`WHERE is_correct IS NULL`），重复判分不覆盖、不重发事件。`is_correct = score_ratio >= 0.999`（满分），旧客户端只读 `is_correct` 行为不变。
- **成绩**：`CountSetAttemptsGraded` 返回 `earned`（得分率之和：部分分取 `score_ratio`，其余全对 1/全错 0）与 `graded`；`score = earned/graded*100`（等权加权得分率；死信不计分母）。完结与 ops 重排队后的 `RescoreFinishedSet` 校正沿用同一口径。`GetResult` 额外返回 `earned`、`total`（= graded）；每题 `score_ratio`（已判分即返回，客观题/旧记录为 1 或 0）与 `rubric[]`（仅 `FINISHED` 套卷，与简评同属成绩单、不进 sync）。`practice_attempt` sync payload 增加 `score_ratio`（不含 rubric）。
- **掌握度/复习**：`practice.graded` 事件新增可选 `score_ratio`（仅部分分判分携带），`is_correct` 仍为满分标志。review-svc 在 `ApplyPracticeResult` RPC（可选 `score_ratio`）与事件消费共用 `passedForReview`：无 `score_ratio` 沿用 `is_correct`；有则 `is_correct || score_ratio >= PARTIAL_CORRECT_THRESHOLD`（review-svc 环境变量，(0,1]，默认 `0.6`，非法值回落默认）算过关 → `REMEMBERED`，否则 `FORGOT`。幂等仍由 `processed_events(attempt_id)` 保证；人工裁定回灌（`MANUAL`）无 ratio，按 `is_correct`。注意：阈值只决定复习调度，不改 `is_correct`，也不改变成绩。

**判分持久故障出口（死信）**：失败计数 DB 持久化（`practice_attempts.grade_retry_count` / `grade_last_error`，多实例与重启安全），连失败 3 次转死信 `graded_by='REVIEW'`——判分队列与待判计数排除死信，套卷不再卡死，分数按实际判分题数计（死信不计分母）；死信不发 `practice.graded`（未判定不回灌掌握度）。`graded_by` 取值：`AUTO` 客观即时 / `LLM` 主观模型 / `REVIEW` 死信待人工 / `MANUAL` 人工裁定，经 sync 下行客户端展示。死信告警：worker 日志关键字「判分死信」；处置见下方 ops 面。

运维处置 runbook（internal-only ops RPC，`proto/practice/v1/ops.proto` 的 `PracticeOpsService`；无网关/REST 路由，四个方法均在 `server.OpsMethods` 中经 `auth.RequireInternalMethods` 限定为 internal 服务令牌——终端用户 access token 一律 `PermissionDenied`，令牌 aud 须为 practice）：

| RPC | 用途 | 语义 |
|---|---|---|
| `ListFlaggedProblems{limit,offset}` | 举报待审核题（`status=FLAGGED`） | 按举报时间升序分页（默认 50、上限 200），返回题目 JSON |
| `ResolveFlaggedProblem{problem_id,resolution}` | 审核处置 | `DISABLE`→`REMOVED`（下架，不再组卷）；`DISMISS`→`ACTIVE`（举报不成立恢复）。仅处理 FLAGGED；已是目标状态幂等成功，其他状态 `FailedPrecondition`，不存在 `NotFound`。状态变更刷新 sync_seq 经 practice_data 下行 |
| `ListGradingDeadLetters{limit,offset}` | 判分死信（`graded_by='REVIEW'`） | 分页返回作答、失败次数、最近错误、题目 JSON |
| `RequeueGrading{attempt_id}` | 故障修复后重排队 | 条件更新：仅仍未判分的死信，清 `graded_by`/`grade_retry_count`/`grade_last_error`，grader 下轮自动重判；已在队列幂等成功，已判分 `FailedPrecondition`。套卷已完结后才重判成功时，grader 会校正套卷成绩（`RescoreFinishedSet`） |

操作者用 internal 令牌（`auth.Manager.IssueInternal`，aud=practice）直连 practice-svc gRPC 调用；处置写入服务端日志（「举报题已处置」「判分死信已重排队」）。人工裁定判对/判错（`graded_by='MANUAL'`）不在本面范围，仍属 V2 管理端；死信也可直接重排队后由 LLM 重判。

### 9.5 成本控制

- 用户配额：免费用户每日限次（如 3 次生成）
- 同用户重复请求复用已有生成结果
- 一次调用批量生成 3 题摊薄 prompt 成本
- 分层模型：验证/判分/打标用便宜模型，仅仲裁用 reasoner
- 全局降级开关：超预算时关闭交叉验证层 / 切更便宜 provider / 限流非会员

---

## 10. 多学科知识体系

### 10.1 双结构建模

- **树**（knowledge_points.parent_id）：包含关系，导航浏览
- **图**（knowledge_edges）：PREREQUISITE 前置依赖 DAG + RELATED/EXTENDS 弱关系，脉络展示

### 10.2 核心查询（递归 CTE）

- 前置链溯源：从知识点沿 PREREQUISITE 向上递归（depth ≤ 6，路径防环）
- 后继应用：反向递归
- **薄弱前置诊断**：前置链 JOIN mv_kp_weakness → 「你不是学不会这个，是前面的 XXX 没过关」——错题数据 × 知识体系的核心增值点

### 10.3 四个客户端界面

1. **知识地图**：章节树分层展开 + 个人状态染色（绿已掌握/黄有错题/红薄弱/灰未涉及）+ 学科覆盖率
2. **知识点详情页**：定义/公式（LaTeX）、前置/后继入口、我的错题数、举一反三入口——连接四大功能的枢纽页
3. **脉络图**：渲染策略见 §4.4
4. **错题知识溯源**：错题详情一键展示该题完整前置链，标注链上历史错题分布

### 10.4 内容冷启动

知识体系是内容工程：

- 种子数据：以教材目录（如人教版初中数学）为骨架，人工整理 SQL seed（一个学段约 300~500 知识点）
- 边关系：LLM 批量起草前置关系建议（`suggest_edges` 任务）→ **人工审核**后入库；边表 `source` 字段标记来源，未审核不上 C 端
- 摘要/公式/例题：LLM 起草 + 审核
- 多教材版本见 §10.6（`curricula` 表 + `knowledge_points.curriculum_id`）

### 10.5 缓存

知识点全局共享、少变更：接口加 ETag + 客户端缓存；服务端进程内缓存（如需 Redis，这是第一个正当理由）。

### 10.6 多教材版本知识体系（迁移 000023）

- **`curricula`**（id, subject_id, code 如 `junior-rjb`/`junior-bsd`, name, publisher, stage, sort_order, deprecated；unique(subject_id, code)）；`knowledge_points.curriculum_id` 引用之（可空，存量按学科回填 `junior-rjb`=人教版初中）。同一学科下各版本是各自独立的知识树，code 全局唯一（非 rjb 版本 code 含版本段，见 SEED_FORMAT.md §5）。
- **跨版本等价** `kp_mappings(from_kp, to_kp, relation EQUIVALENT|PARTIAL, weight (0,1])`：每对只存一行，查询时按对称处理（`GET /knowledge/points/{id}/mappings`，已弃用的对端过滤，EQUIVALENT 优先、weight 降序）。
- **用户选择** `user_curricula(user_id, subject_id, curriculum_id)`，由 knowledge-svc 持有（同库，免跨服务调用）：`GET /knowledge/curricula`（列表+我的选择）、`PUT /knowledge/curricula/selection`（curriculum_id=0 清除）。变更/清除选择只改该表，**不影响**错题已有的 kp 关联。
- **优先选中版本、无选择回退全部**：`GET /knowledge/tree`（`curriculum_id` 缺省=用户选择，否则全部；>0 显式；-1 强制全部；选中版本无知识点时回退全部）；诊断 `GetDiagnosis` 把根 KP 映射到所选版本的等价 KP（返回 `resolved_kp_id`；无映射/无选择沿用原 KP）；OCR 打标候选走 GetTree，自动受益。任何情况不报错、不默认 subject_id=1。
- **同步**：catalog scope 新增实体类型 `curriculum`、`kp_mapping`（向后兼容，旧客户端忽略未知字段/类型），`knowledge_point` 载荷含 `curriculum_id`。
- **种子**：`meta.yaml`（name/publisher/stage）→ `curricula`；可选 `mappings.yaml` → `kp_mappings`；seedctl validate/diff/apply 全支持，apply 幂等。

---

### 10.7 K12 学段与课程框架

- 错题、练习和复习面向整个 K12，不以初中为产品边界。当前默认学制映射为 `primary`（1–6）、`junior`（7–9）、`senior`（10–12）；这是一套课程目录约定，不是跨年级学习的访问限制，其他学制需后续配置扩展。
- 保留现有 `junior-rjb`、`junior-bsd` 和知识点编码，不改历史错题、教材 ID 或用户选择，不重新组织现有种子路径。新增 `primary-framework`、`junior-framework`、`senior-framework` 是原创课程框架草稿，名称明确包含“待审核”，不冒充任何出版社教材或已审核的完整课程。
- 教材列表与知识树接受可选 `stage`（小学/初中/高中）。不传参数保持旧行为；教材列表的 `selections` 不随 stage 过滤。知识树在显式版本与 stage 不符时拒绝请求；隐式保存版本不符时只在本次查询回退到目标学段，不修改保存的偏好。不同 stage 的树具有不同 ETag。
- 三端教材页提供学段筛选，并保持已有选择可见。用户年级仍为 1–12，允许主动切换到其他学段；切换筛选不会删除原有错题关联。
- `seedctl validate` 校验学段与 code 前缀、叶子年级闭区间及所属学段边界，600 节点性能提示按“学科 × 教材版本”计算，不限制整个 K12 内容库。新课程边标记为 `LLM_SUGGESTED`，未经人工审核不进入已审核脉络查询。
- 学科画像新增生物、历史、地理、道德与法治/思想政治、科学，并补小学学科别名。knowledge-svc 以当前所选教材学段为先、个人年级为后添加出题与判分的学段提示；无学习者上下文时保留中性提示，不改变确定性比较或数学全对/全错策略。
- 内容覆盖：小学语文/数学/英语/科学/道德与法治，高中九门主要学科，初中补生物/历史/地理/道德与法治；音乐、美术、体育与健康、信息科技、劳动、综合实践覆盖三个学段，通用技术覆盖高中。小学英语与信息科技从三年级起；初中生物/地理九年级为复习拓展。年级编排是明确声明的草稿范围，不代表全国统一课时或必修/选修安排。
- 迁移 `000033` 添加 `curricula.metadata JSONB`：版本、适用年级、课程范围（core/required/elective/mixed）、审核状态（draft/unreviewed/reviewed）、依据与审核证据。只有非草稿版本且有审核人和 RFC3339 审核时间才接受 reviewed；旧教材缺失元数据时保守标为 unreviewed。元数据变更同事务推进 catalog 版本，全量与增量均为嵌套 JSON 对象，三端保留并展示。
- `seed/coverage.yaml` 声明 43 个课程版本及各年级的最低概念数；`seedctl coverage ./seed` 输出可机读报告，`validate` 同样校验声明。小学主科学段草稿每年级至少 18 个概念，新增初高中主科每年级至少 24 个，综合课程每年级至少 9 个。跨学段建议边存于 `seed/bridges`，未经人工审核仍不进入权威诊断。历史 `ai-draft-pending-teacher-review` 占位符不再被导入为审核通过；下一次 apply 撤销其旧可见状态。
- 体育、艺术、劳动等画像只支持知识、文字推理和反思，不从书面答案认定身体/艺术/实践表现，不提供危险活动处方。本次不宣称完成全部出版社教材、教师审核或全题型评测；后续分析规划以站内业务记录和必要学习事件为基础，不纳入电脑观察、跨应用或屏幕采集，详见 `K12_LEARNING_ASSISTANT_PLAN.md`，不代表新增分析已实现。

### 10.8 错题学习闭环与在线工作台

- `mistake-svc` 持有原始档案、重做/订正、确认后的错因、手动/智能题本、重复题合并与回收站。迁移 `000034` 将原始快照和作答记录与可编辑题目分离；同一作答 UUID 重试不得重复计数，不同内容复用 UUID 必须冲突。原始快照不能还原迁移前未保存的历史。
- 新增 domain-scoped `MistakeService.Notebook` RPC，网关仅映射明确列出的操作与路由；服务端逐操作验证 JSON、UUID、大小、账户和实体所有权。它不提供任意 SQL/任意实体访问，不替换已有同步协议。新增工作台暂为在线功能，旧的题目与复习离线能力不变。
- `POST /captures/segment` 在网关内做受限图片处理：旋转、手动纠偏、留白建议和多区域裁剪；限制输入尺寸、像素、区域数及并发，不拉取任意外部 URL。建议置信度仅表示版式，不代表 OCR 正确率；确认后由客户端复用上传/OCR 流程，并按裁剪图、原图顺序保存。
- 迁移 `000036` 保存 `notebook_study_plans`。按截止日期、IANA 时区、每日时间预算与题本/学科/知识点范围安排活跃错题；反复错、订正后复发和久未复习优先。无法排入的题目必须显式返回，不无限加重当天负担。完成任务不是答对证明，不修改掌握度。
- `/study/report` 分开呈现重做、独立作答、自报答对、反复错与订正后复发；证据标为 self_reported，数据不足时不编造准确率或能力分。提示分三级，前两级采用已保存提示或学习支架，用户明确请求第三级才返回已记录答案/解析。
- `/backups/notebook` 输出版本化 JSON，包括记录、关系和嵌入图片。网关只读取本人授权存储，不请求任意外链；恢复先校验全部图片与 SHA-256，再写入本人存储并提交服务端数据事务。相同已存图片复用，冲突字节拒绝覆盖。对象存储与数据库不是分布式事务：数据恢复失败时新写的内容寻址图片可留作重试，不会因此提交半份数据库恢复。
- 备份文件不加密，须由用户安全保存；48 MiB 文件、3 MiB 元数据、20,000 条数据行、单图 10 MiB、总图 24 MiB、512 引用为当前资源边界。任何超限、图片缺失或所有权冲突均返回错误，不宣称不完整文件为完整备份。JSON 不替代账号授权，不恢复他人的数据，也不导出屏幕活动。

### 10.9 完整作业、分步骤作答与学习证据

- 迁移 `000037` 在 `mistake-svc` 增加 `priority_learning_documents`，按所有者保存 paper/work/check/material 四类有明确结构的记录；复用白名单 Notebook RPC，既有题目、复习和同步实体不变。试卷保存完整题目集合与材料、来源位置、遗漏情况及分值；缺少得分不等于零分。稳定 UUID 用于创建和作答重试，编辑版本冲突必须提示而非覆盖。
- 作答状态与正确性分离，允许猜对、不确定、不会和耗时题；步骤、反馈和复核历史不覆盖原始作答。`self_reported` 与 `imported_feedback` 不得被当作认证教师或模型判定；本期不宣称实现自动手写逐步判卷或远程教师复核服务。
- 自测只选择本人来源的活跃、经过交叉模型验证或仲裁的变式，排除原题、重复题干和已知使用记录。题池不足由网关调用既有 practice 生成管线；迁移 `000038` 保存生成请求幂等键与练习首次打开时间，同一自测重试不重复消耗生成配额。生成中与失败是显式状态，不用假题填充。
- 延迟自测到期前隐藏题面；提交或主动揭晓前隐藏答案。选项键和有界纯数字／分数可作精确客观比较，其他文本保持待复核或明确自评。有提示、先揭晓、非独立作答或失效来源不进入独立证据；先前从练习套卷看到题目也应排除。此证据只针对已知活动，不证明未在系统外看过题目，也不自动改变掌握度。
- 补学入口仅使用本人已确认的知识点、已审核的先修边、现有概念内容与个人材料；明确标注课程审核状态和内容缺口。个人讲解、例题和短练习是 personal_note，不冒充教师认证。完成补学与检查答对是不同事件。
- 服务端备份包含四类新记录并沿用大小、图片与所有权校验；缺少原变式来源的恢复记录不据此认证掌握度。客户端本地草稿和待提交队列另行保存、按账号／环境隔离，不属于该服务端备份或旧的增量同步实体集。

### 10.10 家庭关系与家长委托（迁移 000039）

- 家庭资料和关系属于 user-svc，经 `Family` RPC 和 `/family/**` REST 暴露；不新增全局 `PARENT` JWT 或 org 成员权限。已登录的学习者主动接受一次性邀请并选择 `read_summary`、`assist_capture`、`manage_plans`、`read_progress`、`read_feedback`、`companion_work` 子集，家长不能自行扩大独立账号的授权。邀请码 24 小时、数据库仅存哈希，明文只在创建时返回。
- 受管理孩子为免手机号的独立 users 档案；迁移 `000040` 增加一次性、15 分钟交接，学习者设置私有用户名及 Argon2id 密码并确认授权后，以原 UUID 独立登录。接管后原创建者不能重新交接、恢复受管理状态、代改密码或扩大授权。家庭角色是自声明／双方确认，不是法定监护身份核验。
- 每次委托先调用 `action.begin`，重新校验双方活跃、家长资料、关系与授权；随后网关以孩子 UUID、固定目标服务 audience 签发内部调用凭证，明确移除家长 outgoing Authorization。此凭证不下发客户端，也不存在任意孩子通用代理。协作后端同时核验签名服务身份、实际家长 actor 与数据库中的当前范围；委托不授予学习者专属的接受计划、分享教师或确认独立完成权限。
- 稳定请求 UUID 与 SHA-256 请求指纹绑定目标和动作；失败后同内容重试递增 attempt，保留失败历史；完成必须携带当前 attempt，拒绝旧尝试覆盖新结果。成功重试仍重新检查授权；审计确认失败明确提示“可能已生效”，不能冒充已确认成功。
- 代录可手工录入，或复制家长自己的已有题目；强制 `PARENT_ASSISTED`，不复制家长作答、个人笔记、掌握状态或历史作答。题目图片只读本人受信存储引用，实际写入孩子的内容寻址路径；最多 20 个引用、单图 10 MiB、总量 24 MiB，并限制并发。失败可能留下安全的内容寻址孤立对象，不承诺存储与数据库分布式事务。
- 摘要仅聚合统计和既有 30 天自报报告；不泄露原始题面、作答或图片，也不将自报升级为客观认证。双方可查看委托审计。家庭变更和代录必须在线，不进入学习工作台的持久离线队列；账号／环境／孩子切换须丢弃过期界面结果。
- 注销禁用家庭资料、撤销关系与邀请；恢复账号不会自动恢复共享同意。受管理学习档案独立保留，原创建者只能显式重新启用未被接管的原档案。家庭外键不阻止用户硬清理。解绑停止后续请求，但已经通过授权、正在跨服务执行的操作可能完成；已录入孩子的学习数据不转归家长。

### 10.11 独立账号与内容治理

- 学习者凭据登录与交接使用公共 `LearnerAuth` RPC，网关 `/auth/learner/**` 与原有登录共享严格 IP 认证限流；服务端另有限制 KDF 并发和登录失败冷却。交接码只存哈希、一次消费，不持久化进草稿；丢失成功响应后改用私有凭据登录，不重新发放旧令牌。密码修改要求当前私有密码并撤销刷新会话，既有 access JWT 保留正常到期窗口；没有家长密码重置或未核验的找回后门。
- 家庭争议必须由实际关系参与方报告；原子撤销共享、阻止自行重新激活并保存审计。软件不伪造法定监护核验、资质审核或人工争议裁决。新增授权范围保持显式选择，旧的独立关系不自动扩大。
- 迁移 `000042` 增加 knowledge-svc 所属的讲义文档、不可覆写正文版本、审核事件和纠错记录。贡献者提供来源、权利声明、讲解、例题和短练习；`reference_only` 只记录来源链接，不存复制正文。所有权声明不是版权核验，来源 URL 不抓取且禁止嵌入凭据。
- 审核账号由部署侧 `KNOWLEDGE_CONTENT_REVIEWER_IDS` 明确配置，默认无人有权审核，且作者不能自行批准或发布。新草稿与最后发布版本分开，普通学习者只能读取发布版本；送审、退回、批准、发布、回滚和停止公开均保留记录。回滚只选择先前已审核发布的版本；下架后重新发布须重新审核。使用版本号乐观锁，保护并发编辑及丢失应答的相同请求重试。
- 课程／年级矩阵统计实际的活跃叶子概念与已有发布讲义，保留未分配年级和内容缺口，不提升框架元数据的审核状态。发布讲义通过在线内容接口及错题补学入口加载，与 personal_note 分开。补学附加读取有总时限和知识点数量上限，审核服务不可用不阻塞原有个人材料。
- 内容治理是独立在线域，不伪装成 catalog 增量实体或原错题服务端备份的一部分；作者可以分页读取本人贡献和完整版本历史。正式教材逐章对齐、全题型评测、实际教师审核、权利核验及真机验收仍需要真实外部工作，不能由数据库状态或测试替代。
- 作者软删除触发停止公开并记录事件，读取和发布同时要求作者活跃；恢复账号不会自动恢复发布。作者硬清理级联删除本人贡献与关联版本，避免孤立的公共正文继续公开。

### 10.12 学习协作与每日入口（迁移 000041）

- `mistake-svc` 保存计划提议、陪伴作答和选定作答的教师共享。计划提议支持新建与调整，必须由学习者接受或拒绝；乐观版本及稳定请求 ID 防止重试重复建计划，调整保留原完成历史。家庭代建旧计划入口保留，家长不能替孩子完成任务。
- 陪伴作答保留实际操作者、步骤与协助来源，固定为非独立证据。共享只针对学习者选定的作答，要求真实班级成员与教师权限，持续重查并支持撤销；不把组织角色当作专业资质。`read_feedback` 返回反馈摘要而非完整原始作答。
- 每日入口聚合实际复习、计划、作业与相关学习任务，按分钟预算给出有目标的操作；进度与诊断区分来源、时间窗、提示辅助、自报和证据不足，不制造客观能力分或自动晋升掌握度。
- 家庭草稿与请求 ID 在客户端按账号／环境／孩子隔离持久化；不保存密码或邀请码，不离线重放授权操作。直接拍照仍先进入家长本人上传／OCR／复核流程，再通过既有安全复制交付孩子。
- 协作备份恢复保留为 `backup_unverified` 历史审计，不重建实时教师授权或重新触发计划接受。账号删除、关系撤销和备份恢复不能成为越过新授权的旁路。

### 10.13 可选已有记录分析与周期报告（迁移 000043／000044）

- 设计依据见 `K12_LEARNING_ASSISTANT_PLAN.md` §7.1。分析以现有业务记录为事实源，不新增点击流、会话时长或屏幕采集；自报、陪伴来源与有资格的独立自测分开，分析不写回掌握度、错因或计划接受。
- 分析设置和周期订阅由本人在线、带版本修改，默认关闭；拒绝 `gateway-family` 委托，不扩大旧的 `read_progress`。旧进度／诊断／每日任务继续保持原有语义，不能因额外分析关闭而不可用。
- 业务 ID、来源类型和有界证据摘要支撑建议；反馈使用稳定 ID，不能引用他人的记录或覆盖原作答。原答案、题面、图片不重复进入分析报告或通知。
- 派生报告与反馈按 90 天上限管理，启停与清理包含订阅及待发送通知；注销和源数据删除不能通过缓存报告绕过，恢复不重新授权。设置版本不得因清理而回退，防止延迟旧请求重新开启订阅。
- 周报／月报按订阅的 IANA 时区和已结束的自然周期排期，处理夏令时；mistake-svc 的周期工作器通过 `LEARNING_REPORT_INTERVAL` 控制检查间隔，默认五分钟。有界批次和幂等生成避免重复或补发洪流。本人站内通知沿用 `review` 偏好及免打扰，每人 24 小时最多一条，发送时重新检查开关与报告有效性；不冒充操作系统推送。
- 分析最多采样 200 个来源、返回 30 条建议，显式标注覆盖与截断；周期报告按当前权限和有效来源重新计算，删除后不保留旧证据或伪造历史改善。没有会话时长或专注度数据，不据此推断休息／任务切换。
- `/learning/analytics/**` 与 `/learning/reports/**` 为独立在线域，报告分页用于本人显式导出；不扩展旧同步实体或个人错题备份，不引入恢复授权的旁路。

### 10.14 主动学习会话与站内休息提醒

- 会话是本人明确请求的业务计时，与可选分析开关独立；分析关闭不阻止使用计时，计时不自动开启分析或将时长输入画像。无通用点击采集或系统观察，协议见规划 §7.2。
- 前台心跳以真实登录设备和版本核验，建议每 15 秒一次、45 秒工作租约；只累计连续确认的有界间隔，过期保守暂停。读取不能延长工作租约，后台／崩溃不补时，恢复前台不自动继续。
- 每人最多一个可继续会话；本人可暂停、继续、主动休息、延后、跳过、调整及结束。跨设备继续是显式接管，旧设备自动心跳不得抢回；休息截止只产生继续提示，不自动恢复工作。
- 提醒为站内提示，复用 `review` 偏好及免打扰，配合会话独立开关、稳定到期 ID 和频率限制；不复用周期报告的 24 小时通知上限，也不声称具备系统推送或专注度检测。
- 状态命令具有稳定请求 ID、内容指纹和乐观版本，不能离线自动重放。只保存有界业务计时和重试数据，7 天保留／清理；独立清理和注销停止计时，恢复账号与备份不重启会话，不影响其他学习记录。

### 10.15 必要资料事件（迁移 000048）

- 只补充本人主动打开个人补学材料的 `material.opened`，其余作答／提示／协助优先复用业务记录；不建设点击流或系统观察。打开声明不能解释为读完、专注或掌握。
- 分析总开关之外须明确确认 `material-open-v1` 新用途，旧版分析开启不自动授权事件。真实设备 JWT、当前同意修订号及当前材料所有权都须匹配；关闭或撤回新用途清理事件，不能把旧队列换新修订号重传。
- 每批 20 条、每人 1000 条、最长保留 90 天；客户端待传最多 100 条且 24 小时过期。稳定 ID 与内容指纹去重，发生／接收时间分离，未来时钟异常可见，分析只使用接收时间；仅本人在线分页读取。
- 来源材料硬删除级联清理，注销经分析关闭触发清理，周期工作器清理不活跃账号的到期事件。读取同意行加锁，防止撤回与延迟补传的旧快照竞争；上传故障不阻止学习。真实 PostgreSQL race、三端队列及 HTTP 生命周期回归已通过，仍须真机验收。

### 10.16 本人恢复码与人工案件（迁移 000046）

- 本人当前密码验证后生成 8 个独立随机 256 位恢复码，服务端仅保存摘要、客户端只显示一次；管理有冷却，连续失败有锁定及提交后的必要审计。公开恢复严格解码、统一无效账号／恢复码错误，走网关认证档限流，不发送虚构邮件或短信。
- 成功恢复在事务中撤销整个旧码批次和全部刷新会话，保存账号的访问凭据签发时间截止线；替换凭据严格在截止线之后。网关受保护 Bearer 请求调用 `User.Family session.check`，保留原始签名凭据并在拒绝／不可用时停止；同一设备重新登录也不能复活旧访问凭据。普通匿名设备账号不增加虚构身份要求。
- 网关恢复检查覆盖 REST 及上传入口，user-svc 自身的受保护用户接口也检查。其他服务直连必须保持内部网络隔离；恢复前已经授权的在途请求不能追溯取消。恢复正文、码与密码不进请求日志、分析、备份或草稿。
- 人工案件复用已有争议与停止共享，具有稳定请求 ID、修订号、参与者范围、处理人员受理／补充／裁决、申诉及有界审计；最小文本与外部短编号保留至多 365 天，不上传原始证件。`FAMILY_CASE_OPERATOR_IDS` 默认无人员，错配关闭处理入口；配置授权不是法律身份、资质或真实运营能力证明。
- 案件裁决和申诉不会恢复家庭权限或重置孩子凭据，重新共享仍需学习者授权。详细接口及约束见 `services/user/README.md`。

### 10.17 引导辅导与过程评估（迁移 000047）

- mistake-svc 的本人在线域管理有界对话与评估，拒绝家庭委托；每次重查选定错题、作答、试卷题目或已发布讲义的有效权限。默认引导而非揭晓，不执行授权、计划接受或掌握写入。
- 先生成精确文字预览与上下文指纹，再由本人明确同意处理；只发送选定片段，不自动附图片、隐藏答案或整个账号。`LLM_GATEWAY_ADDR` 默认 `localhost:9100`，经内部服务令牌调用统一模型网关，保留真实模型／MOCK／降级来源。外部模型的数据处理条件仍需部署前审查。
- 辅导使用独立的 `learning_tutor` 任务路由，不再与变式出题共享路由；旧配置缺少该路由时，仅系统默认选择兼容回退到 `generate_variant`。`routes.learning_tutor.alternatives` 声明有名称、有白名单 ID 的候选路由，客户端通过 `GET /learning/tutor/models` 发现已配置选项，只能提交路由 ID，不能提交 Provider、模型、地址或密钥。空 ID 表示跟随系统默认；选择按会话保存，新对话继承端内上次选择，且该选择按账号与 API 环境隔离并跨启动持久化，历史会话仍以服务端路由为准。预览与持久请求指纹同时绑定消息和路由，切换后必须重新预览。候选仍可使用各自 fallback，消息来源始终显示实际 Provider／模型及降级状态。
- 每功能最多 100 条有效记录、辅导最多 20 轮、每人每日最多 40 次模型预留，模型超时 90 秒。持久请求账本在外部调用前独立提交，明确成功可复用；结果未知的请求不自动重发。该机制需要数据库池至少 2 个连接，并在有界外部调用期间持有本人事务锁。
- 评估只复用已有本人 OCR 原始结果，否则要求人工转写；先确认转写和自定评分依据再给暂定逐步得分，人工决定与模型成绩分离。口语、实验、实践拒绝自动评分，只保留证据化人工清单；不声明专家手写准确率或专业评分已完成。
- 辅导和评估内容 90 天保留，独立删除与注销清理；辅助来源标记及无内容幂等墓碑有界保留，删除对话不把同一受辅助作答变回独立记录。新的独立迁移／延迟自测仍由既有资格规则判断，不把关联来源永久封为不可学习。
- 三端主动朗读只读明确选择的可见文字，支持停止、语速和文字替代；后台／账号切换停止，无麦克风和后台录音。无可用引擎或不支持的平台明确回退文字，实际声音与无障碍交互仍需真机验收。

### 10.18 知识点助记与主动回忆（迁移 000056–000058）

- `knowledge_content_documents.kind=mnemonic` 复用现有贡献、独立审核、发布、修订、回滚、撤回和纠错流程。结构化 `mnemonic` payload 包含策略、逐句释义、公式锚点、注意事项、回忆卡片、权威来源快照和 AI 来源；公式锚点必须命中知识点快照，个人 AI 草稿不自动公开。
- mistake-svc 经内部 `GetMnemonicContext` 获取权威知识点，使用独立 `generate_mnemonic` 路由。`POST /learning/mnemonics/preview` 只展示精确外发文本，`generate` 在明确同意后通过 `learning_mnemonic_v1` 幂等账本调用模型；严格 JSON 校验、来源匹配和真实模型 provenance 先于成功落账。保存草稿另走 knowledge 内容接口。
- 三端知识点详情提供已审核助记、策略选择、个人草稿保存及 `回想 → 提示 → 完整释义 → 重建 → 应用练习`。练习沿用 practice-svc；提示后完成保留辅助语义，不直接认证独立掌握。
- 可选助记分析使用独立的 `mnemonic-recall-v1` 同意，最小记录内容 ID、策略、延迟区间、自报结果、提示与时间，不保存学生答案正文。每人最多 1000 条、90 天保留，设备／同意版本／稳定 ID 幂等校验及撤回清理与现有资料事件一致；聚合只用于效果评估，不修改掌握度。独立复习排程仍在取得使用证据后评审，不扩张现有错题复习协议。

### 10.19 本地教材导入与阅读

- 用户导入的 PDF、Markdown、纯文本和图片教材是**按 API 环境及账号隔离的本机资料**，不加入四个同步 scope，不自动跨设备上传或恢复。登出、注销和换号时取消旧导入/OCR 任务并清理本机教材目录；账号切换不能读取上一账号的教材、OCR 文本或原图。
- 每个账号在端内只有一个教材 Repository/Store 写入口。清单更新采用串行与跨进程锁、临时文件原子替换和损坏恢复；保存或删除失败必须可见，不能以成功提示掩盖未落盘或敏感原文件残留。
- 单文件上限 200 MiB、单图片上限 25 MiB、单 PDF 上限 500 页。PDF 阅读按页懒加载，不预先光栅化整本教材；外部 `pdftotext`/`tesseract` 调用限 60 秒并支持取消，超时终止进程且并发消费 stdout/stderr。
- 教材正文和 OCR 文本只用于本机阅读与检索。AI 导师仅接收本人显式选择的段落或问题，经既有完整预览与确认后发送，不因导入而自动外发整份教材。

## 11. 非功能性设计

### 11.1 隐私合规（未成年人场景）

- 最小化收集、家长同意机制、数据可导出可删除（符合《个人信息保护法》《未成年人保护法》）
- 用户注销 = 软删除 + 定期清除任务；注销冷静期 15 天（`USER_DELETE_COOLING_DAYS` 可调）内可确认恢复原账号（Login + confirm_restore），超期手机号放号、重注册为新 user_id（迁移 000015 部分唯一索引，软删行不占号）

### 11.2 安全

- JWT 鉴权 + Refresh Token 轮换；**fail-closed 密钥治理**：开发模式必须显式开 `AUTH_DEV_MODE=true` 才允许 x-user-id 回退（本地联调/冒烟）；非 dev 模式 `JWT_SECRET` 缺失、不足 32 字节或命中已知 dev 值（如 `devstack-local-secret`）时各服务与网关拒绝启动（`pkg/auth.NewServerManager`），空密钥不参与验签（`parse` 直接报错）
- 对象存储仅 STS 临时凭证直传，凭证按用户隔离路径；网关 uploads 端点（STS 签发/PUT/GET 代理）持有 `JWT_SECRET` 用 `pkg/auth` **验签后取 sub**（不再是不验签解析），非 dev 模式剥离入站 `X-User-Id` 头防伪造身份透传上游
- LLM 网关不暴露给客户端，防当免费代理；且仅接受 internal 服务间令牌（`auth.UnaryInternalInterceptor`，终端用户 access token 直连被拒）；notification `SendPush` 补偿通道同闸门（`RequireInternalMethods`，防伪造 target user 推送）；OCR sidecar 共享令牌（`OCR_SIDECAR_TOKEN` 头校验，`/healthz` 豁免，空值仅同机回环调试用）
- 接口限流（网关层，已落地 v1.6：自研令牌桶零依赖，认证端点按 IP 2rps/burst5、其余按用户 20rps/burst40，`GATEWAY_RATE_LIMIT_*` env 可调，429 走扁平错误包络 + Retry-After）。**桶键防绕过**：用户维度取验签后 JWT sub（无/无效 token 回退真实 IP，伪造身份拿不到独立桶）；客户端 IP 采信 XFF 以 `GATEWAY_TRUSTED_PROXIES`（CIDR 列表，缺省空 = 不信任任何 XFF）为前提，RemoteAddr 命中可信代理时取 XFF 右起第一个不可信跳（左侧客户端可伪造段不生效）

### 11.3 测试策略

- Domain 层（复习算法、同步合并）单测覆盖率 80%+，Swift / Kotlin / Dart / Go 共享测试用例 JSON
- Repository 层集成测试（testcontainers 真 Postgres）
- 客户端关键路径 UI 测试按各自功能范围覆盖；原生端为录入 → 识别确认 → 复习闭环，Flutter 覆盖登录 → 离线错题/同步 → 复习，以及图片选择/上传 → OCR 轮询 → 确认或放弃

### 11.4 部署形态

Kubernetes 集群（初期托管 ACK）+ Helm 部署各服务，依赖组件 PostgreSQL / Redis / Kafka / Nacos 可先用云托管版。每服务独立 Deployment + HPA（practice-svc、ocr-svc 按任务量弹性伸缩），APISIX 作为 Ingress 后的 API 网关。本地开发用 docker-compose 起全部依赖，单服务可独立运行调试。

---

## 12. toB 扩展预留

**当前 toC 先行，仅保留低成本扩展点：**

现在做（便宜）：
- `users.org_id UUID NULL` 字段就位
- 数据表全部带 user_id，查询层不假设单租户
- LLM Provider 接口兼容本地模型（Ollama/vLLM，OpenAI 兼容协议）
- OSS 访问走 `BlobStore` 接口（可换 MinIO）
- Provider/路由/配额全配置驱动（Nacos，私有化时换文件配置即可）
- 微服务私有化兜底：`deploy/compose` 维护一份 all-in-one docker-compose（全部服务 + 中间件单节点编排），保证学校场景无 K8s 也能交付；Kafka 可降级为服务内 SKIP LOCKED 队列（事件接口已抽象）

已做（v4，`services/org`，端口 9109）：**班级级 RBAC**（学校/机构 → 班级 → 成员），见 §12.2。

明确不做（避免过度设计）：
- 不做共享实例多租户隔离（见 §12.1：RLS 不启用、claims 无租户维度、同步协议不变）
- 不把角色放进 JWT（角色存 DB，每次请求按成员关系鉴权）

### 12.1 toB 化债务清单（已知缺口，刻意不现在做）

> v4 更新：**班级 RBAC 已落地（§12.2），租户隔离仍未做**。班级/教师端是"同一实例内按成员关系授权"，
> 不提供租户间数据隔离：所有学校仍在同一 schema、同一 Postgres 实例，`tenant_id` 仍恒为 `'default'`。
> 学校级强隔离依旧走独立部署实例。

既定路径：**先 toC，toB 隔离靠独立部署实例**（私有化 all-in-one，见上），
多租户共享实例是更后面的选项。以下缺口均已记录、暂不还：

- **共享单 schema**：所有租户数据在同一 Postgres schema，无租户维度索引
  与隔离校验；新表约定带 `tenant_id text NOT NULL DEFAULT 'default'`
  占位（db/migrations/README.md），存量表待租户模型定稿后统一回填。
- **claims 租户维度缺失**：`pkg/auth` 的 Claims 已预留 `tid` 透传字段
  （现阶段恒空、不校验），签发侧无租户来源，鉴权链路透传即全部。
- **同步协议无租户维度**：SYNC_PROTOCOL 的 scope/cursor 均按用户维度，
  无租户命名空间；toB 共享实例化时需协议版本升级。
- **客户端本地库无租户维度**：Swift / Kotlin / Flutter 各实现的本地存储均以 user_id 为最粗粒度，
  切换租户依赖重新登录 + 全量重同步。

### 12.2 班级/教师端（org-svc，V4 toB）

- **模型**：`orgs`（SCHOOL/INSTITUTION）→ `classes` → `class_members`；`org_members.role ∈ ORG_ADMIN/TEACHER/STUDENT`，
  `class_members.role ∈ TEACHER/STUDENT`；`invite_codes`（班级码/组织级教师码，可过期、可撤销、有次数上限）；
  `assignments` + `assignment_students`（KP 练习作业，逐学生记录派发结果）。迁移 000024，新表均带 `tenant_id` 占位。
- **授权**：成员关系 RBAC，由 `services/org/internal/rbac` 纯函数矩阵判定，角色只在 DB。
  班级可见 = 班级成员或所属组织的 ORG_ADMIN；其余一律 NOT_FOUND（不泄露存在性），成员但角色不足 PERMISSION_DENIED。
  学生看不到成员列表/统计/他人作业进度；班级教师不能发教师邀请、不能移除其他教师（需 ORG_ADMIN）。
- **同意模型**：学生凭班级码入班必须 `consent=true`（= 明确同意向老师共享聚合学习统计，记 `stats_consent_at`）；
  退班/被移出即删成员行 = 撤销共享。错题**内容**默认不可见：需班级开关 `allow_mistake_detail` **且**学生单独
  `share_mistake_detail`，缺一不可；统计接口恒为聚合（`aggregate_only=true`）。
- **统计**：只读聚合 SQL，读取共享库中 mistakes/review_*/knowledge_points（与 stats-svc 同一"只读跨服务表"例外，§5.1）；
  错题明细通过 mistake-svc 内部调用（internal token + 代学生身份）。
  **最小群体阈值** `ORG_MIN_COHORT`（缺省 5）：计入统计（满任期）的在册同意学生数 < 阈值时仅返回班级总量，`weak_kps` 与参与率置空/0，并返回
  `suppressed=true`、`min_cohort`；未被抑制时受影响学生数 < 阈值的 KP 也被剔除。作业的学生级结果属教师功能，不受此限。
- **差分防护（迁移 000027）**：仅靠最小群体阈值挡不住「统计快照前后加/退一人 → 作差还原个体」。分层缓解：
  ① **任期门槛** `ORG_STATS_MIN_TENURE_DAYS`（缺省 7）：入班不满该天数的学生不计入任何聚合（含 `student_count`），响应带 `min_tenure_days`；
  ② **退班冷却** `ORG_REJOIN_COOLDOWN_DAYS`（缺省 7，0=关闭）：学生退班/被移出/退组织均记 `class_departures`，冷却内再用班级码入班返回
  `409 REJOIN_COOLDOWN`（错误体带 `retry_after_s`，同时设 `Retry-After` 头）；教师移出不能绕过；注销清除时一并删除；sweeper 清理过期记录；
  ③ **按日冻结快照**：统计从 `class_stats_snapshots`（班级×窗口×学科）读，TTL `ORG_STATS_SNAPSHOT_TTL_HOURS`（缺省 24）内同一份结果、成员集合冻结，
  响应新增 `snapshot_at`；重算在 advisory lock 下进行，快照只存已发布（已取整/抑制）的数字，配置变更（指纹不符）自动重算；
  ④ **小群体取整**：计入学生数 < `ORG_STATS_ROUND_BELOW`（缺省 30）时，各 KP 的 `students_affected` 与 `students_reviewed` 就近取整到 `ORG_STATS_ROUND_STEP`（缺省 5）的倍数，
  取整为 0 的 KP 不展示，参与率按取整后计算（≤1），响应带 `counts_rounded`/`rounding_step`；最小群体抑制（`ORG_MIN_COHORT`，按原始计数判定）保持不变。
  **残余风险（诚实声明）**：a) 这是「提高差分成本」而非「杜绝」：教师本就能看到名册（谁在班），且可跨快照对比 `total_mistakes`/`unmastered_mistakes`/`mistake_count` 等**未取整**的总量指标，
  在小班（5~29 人）里仍可能推断某学生满任期后的贡献；b) 取整对「某 KP 仅 1 人变化」的差分有噪声但无随机性，长期多次快照 + 已知名册变化的攻击者可缩小范围；
  c) 离班学生的数据最长仍留在已发布快照中 ≤ TTL（不为退班失效快照，否则退班本身成为差分探针）；d) 冷却/任期只限制探测频率，一个班级内 7 天周期仍可被耐心的教师利用；
  e) 作业的逐生进度属教师功能，不在聚合防护范围内。更强保证需差分隐私噪声或更大最小群体，属后续产品决策。
- **作业提醒推送（迁移 000027）**：org-svc 掌握成员/作业事实，决定「该不该推、推给谁」并经 outbox 发 `assignment.*` 事件，notification-svc 消费后推送（`processed_events` 恰好一次）。
  ① 新作业：派发成功（`CreateKPSet` OK）的每位学生一条，派发失败者无推送、重新派发成功后补发；② 即将截止：`pkg/delayqueue`（前缀 `dq:assignment_reminder`，`REDIS_ADDR` 配置时）在 `due_at-24h` 到期，
  处理时**复核**资格（作业未撤回、班级/组织未归档、成员在册未挂起、练习集未 FINISHED/FAILED、未过截止），不符则静默跳过；未配 Redis 或队列丢消息由每 10 分钟的 DB sweeper（`ListDueSoonCandidates`）兜底；
  ③ 截止后教师汇总：延迟到 `due_at`（同样 sweeper 兜底，只补 3 天内），收件人=布置教师（须仍是未挂起的 ORG_ADMIN/TEACHER），正文只含 `finished/total` 聚合计数，total=0 不发。
  幂等：`assignment_reminders(assignment_id,user_id,kind)` 抢占行与 outbox 同事务写入 + 确定性 `event_id`（UUIDv5(topic|assignment|recipient)）。事件带 `expires_at`，notification-svc 过期即丢弃（积压/重投不推过期提醒）。
  **多偏移提醒与催交（迁移 000030）**：Assignment 增加 `reminder_offsets_hours`（教师视图可见；每项 1..168 整数、最多 3 个、缺省 `[24]`、`[]`=不提醒，须有 `due_at`）。每个偏移在 `due_at-偏移` 触发 `assignment.due_soon`，
  去重键 `assignment_reminders(assignment_id,user_id,kind,offset_hours)`，事件 ID 含偏移，payload 带 `offset_hours`；触发时复核资格，偏移已不在配置/时间未到/已过去则跳过；多个偏移同时到期仅发最近的一个，其余静默占位。sweeper 只补「偏移时间已过、且晚于学生入班与提醒（重新）安排时间」的候选。
  `PATCH /assignments/{id}`（教师）修改 `due_at`/`reminder_offsets_hours` 后重新安排，已发出的偏移不重发；撤回的作业 409 `ASSIGNMENT_WITHDRAWN`；`due_at` 变更会重置教师汇总占位。
  `POST /assignments/{id}/nudge`（仅作业所属班级教师）向未完成学生各推一条 `assignment.nudge`（事件 ID 含 `nudge_seq`，notification-svc 按 `assignment` 类别处理），响应仅 `{notified:n}`，不含逐生信息；
  同一作业冷却 `ORG_NUDGE_COOLDOWN_HOURS`（缺省 6）内最多 1 次，超出 `429 NUDGE_TOO_SOON` 含 `retry_after_s`（并带 `Retry-After` 头）；无未完成学生返回 0 且不占用额度；已撤回 / 已过期超 7 天 409。
  撤回：`POST /assignments/{id}/withdraw`（教师）置 `withdrawn_at`，此后不再提醒/汇总、不可重新派发（`409 ASSIGNMENT_WITHDRAWN`）、学生列表不再展示。
  **notification-svc 现状**：只有设备令牌（`push_tokens`），**没有**用户通知偏好/免打扰时段模型，故这些推送与既有推送一致按「用户所有已注册设备」投递，无设备则按既有语义处理；偏好/免打扰需另行设计。
  **推送 data 契约**（字符串键值，客户端据 `type`/`route` 跳转）：

  | type | 收件人 | route | 其他 data 键 |
  |---|---|---|---|
  | `assignment.assigned` | 学生 | `/practice/sets/<practice_set_id>` | `assignment_id`、`class_id`、`practice_set_id`、`due_at`（RFC3339，可缺省） |
  | `assignment.due_soon` | 学生 | `/practice/sets/<practice_set_id>` | 同上 |
  | `assignment.nudge` | 学生（未完成者） | `/practice/sets/<practice_set_id>` | 同 assigned（`due_at` 可缺省） |
  | `assignment.due_summary` | 布置教师 | `/classes/<class_id>/assignments/<assignment_id>` | `assignment_id`、`class_id`、`due_at`、`finished`、`total` |

  标题：新作业=`新作业：<title>`；即将截止=`作业即将截止：<title>`；汇总=`作业已截止：<title>`，正文=`X/Y 人已完成`。载荷只含收件人自己的作业/练习集信息，不含其他学生标识或成绩。
- **作业**：org-svc 以学生身份调用 practice-svc `CreatePracticeSet(KP)` 为每个学生建练习集；
  完成状态/得分从 `practice_sets` 只读 JOIN，不写 practice 表。学生在该 KP 无错题 → `NO_SOURCE_MISTAKES`，可教师侧重新派发。
- **账号注销（可逆）**（迁移 000025）：user-svc `DeleteAccount` 同事务经 outbox 发布 `user.deleted`，冷静期内 Login 确认恢复同事务发布
  `user.restored`。org-svc 以 `users.deleted_at` 为唯一事实源：删除 → 成员/作业行 `suspended_at` 挂起（不可见、不计统计，
  教师视角作业行匿名）；恢复 → 解除挂起；冷静期届满（`ORG_USER_DELETE_COOLING_DAYS`，回退 `USER_DELETE_COOLING_DAYS`，缺省 15，须与 user-svc 一致）
  才不可逆清除：删成员行、作业行 `user_id`/`practice_set_id` 置空。事件乱序/重复/丢失由 `processed_events` 幂等 + 每 10 分钟 sweeper 对账收敛；
  内部 RPC `PurgeUserMemberships` 强制清除。
- **孤儿组织**：唯一在任 ORG_ADMIN 注销时（组织行加锁串行）：晋升入组最早的 TEACHER 为 ORG_ADMIN（原管理员 `restore_role=TEACHER`）；
  无教师则归档组织（`archive_reason=NO_ADMIN`）及其班级（`ORG_NO_ADMIN`，手工归档的班级不动），归档组织只读（写操作返回 `ORG_ARCHIVED` 409）。
  恢复：已晋升则原管理员以 TEACHER 回归；已归档则自动反归档。`LAST_ADMIN` 只计在任（未挂起）管理员。清除后归档保持。
- **不改动**：同步协议、claims、其他服务的表结构；org-svc 不在 docker compose（compose 仅中间件），随 `scripts/devstack.sh` 启动。

---

## 13. 演进路线

| 阶段 | 内容 |
|---|---|
| **MVP** | 拍照+手动录入、OCR 确认闭环、标签/知识点归类、间隔重复复习、本地存储 + 云端同步、知识体系地图（树 + 详情页） |
| **V2** | 举一反三（同题变式 + 交叉验证 + 练习套卷）、PDF 导出、薄弱点统计、薄弱前置诊断、**macOS 客户端**（SwiftUI 双 target，增量小） |
| **V3** | **Windows 客户端**（Compose Desktop，含 `:shared` KMP 改造）、脉络图可视化（WebView）、错因针对性出题、SMART 智能组卷、同知识点新题 |
| **V4** | toB：班级/教师端、私有化部署（本地 LLM + MinIO）、多教材版本知识体系 |

> 桌面端排期说明：macOS 因与 iOS 同码可提前；Windows 依赖 Android 侧 `:shared` KMP 改造，建议在 Android 功能稳定后启动，避免两套 UI 同时剧烈变动。Android 工程从 MVP 起就按 KMP 模块边界组织代码（domain/data 不依赖 Android SDK），为 V3 降低改造成本。

---

## 附：实现状态快照（v1.9 时点）

**Flutter 并行客户端首版（保留 Swift/Kotlin 原生实现，不做替换）**：
- **核心闭环**：短信登录/会话恢复 → catalog 同步 → 错题离线 CRUD → user_data/review_data/catalog push/pull → 今日复习与本地评分上行 → 登出清场；知识树只读、设置页手动同步/死信计数、窄屏 NavigationBar 与宽屏 NavigationRail/双栏布局已接线
- **端内架构**：Dio REST + 安全 token/ETag/device ID 存储 + Drift/SQLite 本地 SSOT + SyncEngine/ReviewEngine 纯逻辑分层；401 刷新与会话失效清场，登出保留设备 ID；首版不含拍照/OCR UI、练习、导出、统计、公式渲染、推送和 OS 后台任务
- **工程化**：独立 `clients/flutter/`，共享复习算法 JSON 规格、单元/Widget 测试与 `tool/backend_smoke.dart`；根 Makefile 增加 analyze/test/smoke/apk 入口，Android 使用 JDK 17、compileSdk 36、minSdk 23、NDK 27，debug-only 明文网络配置与受限网络 Gradle 镜像 init 已落地

**验证基线**：Dart format 检查 51 文件零待改；`flutter analyze` 无问题；`flutter test` 66 项全绿；真实 devstack 六步冒烟 `BACKEND_SMOKE_ALL_GREEN`（登录/catalog/文本错题 push-pull/STS+OCR+confirm/复习评分/登出清场）；`make flutter-apk` 构建成功并核验 APK manifest。

**平台边界**：Flutter macOS 含朗读插件的无签名原生构建已通过，常规签名构建仍需开发证书；Flutter iOS 应用及 Windows 主机构建未在本轮验证。Swift 模拟器核心构建与应用类型检查不代替设备安装或声音验收。裸 `flutter build apk` 在本机受限网络仍会被 Maven Central 403 阻断，`make flutter-apk` 的项目镜像入口为此前已验证构建路径，本轮 Kotlin Android／Desktop 编译另有通过记录。

## 附：K12 竞赛内容平台（2026-11 实现边界）

- knowledge-svc 在既有内容治理上扩展 `lesson/problem/paper`，竞赛轨道、节点、边和受控标签仍走 catalog 下行；题目与试卷正文、贡献、审核资格和发布索引走独立在线接口，不进入个人错题备份。运营导入经 `contentctl`，学生与教练投稿必须经其他具备范围的审核人独立审核发布，作者不能自审。
- practice-svc 以 `BANK` 来源按已发布题目或固定试卷修订创建练习，快照保存题干、小问、代码块、答案、评分细则和出处。各小问按 `max_score` 加权，自动、LLM 与教师人工评分保留来源；`bank_*` 同步实体复用既有游标，答题前剥离答案。教师只能在作业开启人工评分且学生明确分享后读取具体 `attempt_id` 并评分，撤回分享立即阻止后续读取。
- mistake-svc 镜像竞赛系统标签，转错题保存规范化 `provenance`（题库 ID、修订、小问、赛事、年份、轮次、题号和来源）；同步与备份保留出处，客户端不允许创建 `COMP_` 保留类型。
- Flutter、iOS、Android/KMP 均提供轨道、题库、投稿审核、BANK 练习和作业授权入口。竞赛部署开关 `COMPETITION_ENABLED_STAGES` 缺省为空即关闭；devstack 为联调显式开放。首期仅数学、物理、化学、生物、信息学，不含理化生实验；信息学只做选择、程序阅读、程序完善与程序输出等笔试题，不执行或评测代码。
- 种子竞赛框架默认草稿，赛事标签 organizer 仅说明主办方，不证明授权或合作；`whitelist_years` 为空表示未登记真题授权。运营方需另行落实授权题库、真实审核人、专业质量试点和真机验收。

## 附：实现状态快照（v1.8 时点）

**本轮新增（全仓严格审核 + 六批修复，7 路并行评审发现 8 Critical / 25+ Major，全部按优先级闭环，均实测验证）**：
- **功能断链修复**：a) `ReviewPlan.mastery` 回填（planToProto 接 GetMistakeMasteries 批量查询，SMART 组卷「到期未掌握」过滤从生产全灭恢复，真实 review-svc 冒烟锁定）；b) sync 下行 payload 统一 protojson（`UseProtoNames`，时间戳 RFC3339/枚举名，对齐 SYNC_PROTOCOL §3.3，三服务契约冒烟钉死）；c) export 拉取错题 keyset 分页循环（修复「任何导出最多 20 条」，100/页游标续拉+上限截断，5 单测）；d) Android 410 重建清 catalog ETag（修知识目录永久空白）；e) mistake-svc ListMistakes 批量回填 kp/tag 关联（修 export kp 过滤恒空）
- **数据丢失/并发**：a) outbox 队头阻塞根治——迁移 000016 加 attempt_count/dead_at，批内失败不再中断、超限置死信（日志「outbox 死信」），trace_id 回填 + 投递超时（毒消息不阻塞/超限置死冒烟）；b) review SyncPush 幂等语义对齐 mistake（error 不落幂等表、Begin/Commit 失败显式化、uuid 校验、200 条上限）；c) 判分回灌并发闭环——InsertProcessedEvent 事务内 ON CONFLICT RETURNING 幂等锚点 + 锁顺序统一（plan→mistake），8 goroutine 双通道并发回灌只生效一次（-race×5 过）；d) 短信验证码原子消费（execrows+consumed_at 守卫，8 并发同码恰 1 成功冒烟）；e) SubmitAnswers 状态守卫（FINISHED 拒交卷）；f) 判分覆写守卫（is_correct IS NULL）；g) 生成任务僵尸回收（迁移 000017 claimed_at + 超时回队）；h) mistake tombstone 复活（UpdateMistakeByPush 清 deleted_at + create 撞墓碑转 update）；i) MinMistakeSyncSeq UNION tags（防误报 410 清库死循环）；j) GetTodayQueue 过滤软删错题
- **internal 令牌治理**：Claims 加 aud（目标服务名），接收方拦截器校验（dev 回退放行）；mistake/review 五个内部 RPC 挂 RequireInternalMethods 闸门（CreateMistake/ApplyOcrResult/GetKpStats/CreatePlan/ApplyPracticeResult，bufconn 集成测试锁定）；Claims 预留 TenantID（omitempty，toB 占位不实施）
- **会话生命周期**：iOS 会话失效通道（AuthSession 失效事件→SignOutCoordinator→统一登出清理：吊销+清 token+本地库 12 表清空+游标归零）+ 设置页登出入口；Android logout 尽力清场（4 scope+快照+ETag+token+内存态，离线也清）——双端换号串数据封堵
- **基础设施加固**：Kafka SASL/TLS env 驱动（toB 云上 Kafka 解锁）+ 未解析事件进 DLQ + 退避 jitter + Noop 告警；grpcx keepalive + otelgrpc 客户端传播（trace 断链修复）+ stream 拦截器占位 + 优雅退出超时升级；storage bucketLookup/region 可配 + Delete；telemetry OTEL_TRACES_SAMPLER；delayqueue payload TTL；OCR 重试指数退避（迁移 000018 next_retry_at，熔断冷却不烧重试预算）；Mathpix object_key→预签名 URL；sidecar image_url SSRF 入口删除；llmgateway 4xx 不计熔断；notification 推送挪出事务；iOS/Android 各 14/13 项（4xx 分类、取消语义、Keychain 原子写、评分防抖、轮询上限、主线程 IO、死代码清除等）
- **环境隔离与部署纠偏**：`KAFKA_TOPIC_PREFIX` 环境隔离（devstack 用 `dev.*`，根治冒烟事件毒化 e2e——并发双跑实证）；APISIX 重写为 HTTP 转发 gateway:9080（废弃已否决的 gRPC 透传）；PRODUCTION.md 9180 Admin API 纠偏；devstack 迁移版本追踪（schema_migrations）+ 端口绑回环；gradle.properties 去单机绑定；compose 镜像锁版本；生成任务认领改 FIFO（created_at）

**验证基线**：Go 38 包全绿（新增冒烟 20+：mastery/payload 契约/幂等/并发回灌/验证码竞态/tombstone 复活/前缀隔离等全真跑）；iOS 106 / Android 125 全绿 + 全目标编译；devstack e2e ALL GREEN（8 步，38s）。

## 附：实现状态快照（v1.7 时点）

**本轮新增（系统性短板治理，全部实测验证）**：
- **① 可靠性声明钉死（两处真 bug 修复 + 失败路径测试）**：a) Kafka 消费失败重投失实修复——旧实现「失败不提交继续 fetch」在 offset 累积提交语义下丢事件；改为原地退避重试 ×8（≈40s）→ 超限投 `{topic}.dlq` 死信（日志关键字「消费死信」）→ 死信不可用则 Subscribe 退出、offset 不提交、重启重投，任何路径不丢事件（`pkg/eventbus` 单测 + 真实 Kafka 重投/死信冒烟）；b) notification 推送「失败重投」失效修复——deliver 旧实现先 commit（processed_events 落库）再报全失败，重投命中幂等标记吞掉推送；改为全失败回滚标记返回错误，重投真正重试（失败→恢复→重投→幂等四段冒烟）；c) outbox 补失败路径（批中单事件失败：已投进度提交、失败事件下轮重投、每事件恰好一次）与多实例并发（双 relay 抢锁无重复投递）冒烟
- **② 内部接口显性设防（拓扑无关）**：llm-gateway 仅接受 internal 令牌（批 28）；notification `SendPush` 补偿通道方法级 internal-only 闸门（`auth.RequireInternalMethods`，防 access token 伪造 target user 推送，dev 回退对齐）；OCR sidecar 共享令牌（`OCR_SIDECAR_TOKEN`，hmac 常量时间比较，`/healthz` 豁免，Go provider 配对发送 + 未配告警日志；compose 绑回环 + dev 缺省令牌）
- **③ 跨路径闭环对齐**：a) SubmitAnswers 幂等——proto `Answer.attempt_id`（客户端作答 UUID，与离线同步 mutation_id 同源），重复提交 ON CONFLICT 跳过：不重复判分/不重复发 practice.graded（冒烟锁定）；`FinishPracticeSet` 改条件完结（已 FINISHED 不覆写）；iOS（PracticeAnswerSheet 首答生成锚点，重试稳定）/Android（PracticeDraft 同款）双端接线，网关 REST 透传 + openapi 契约；b) GetResult 脱敏与 GetPracticeSet 对齐（未 FINISHED 不泄答案/解析，冒烟锁定）；c) SyncPush 错题 tag_ids 归属校验（`CountUsableTags`：自有/系统预置/未软删，不符 VALIDATION_FAILED 且不落库——跨用户挂标泄名与统计污染封堵，冒烟锁定）
- **服务间 gRPC TLS 配置点**（批 28 并入本快照）：`pkg/grpcx` 按 `GRPC_TLS_*` env 切换，10 处 insecure 拨号收编，自签证书端到端握手测试

**验证基线**：Go 35 包全绿（新增 Kafka 重投/死信、notification 失败重投、outbox 失败/多实例、SubmitAnswers 幂等、GetResult 脱敏、tag 归属冒烟全真跑）；iOS 88 / Android 120 全绿；devstack e2e ALL GREEN。

## 附：实现状态快照（v1.6 时点）

**本轮新增（全部实测验证）**：
- **练习 UI 双端接线**：创建套卷（MANUAL 错题多选 + per_mistake / SMART，可选计时）→ GENERATING 轮询（READY/IN_PROGRESS 双终止态）→ 逐题作答（选项单选/主观题文本、逐题计时、倒计时自动交卷）→ 交卷概况（preliminary_score + pending_llm）→ 成绩单（is_correct=null「判分中」手动刷新、作答 vs 解答对比、答错题一键转错题）。iOS 可测逻辑抽核心包（PracticeAnswerSheet），Android 抽纯 Kotlin（PracticeDraft 虚拟时钟）
- **导出功能客户端入口**：双端新增导出屏（类型/学科筛选/附答案/乱序 → 任务历史轮询 → DONE 打开预签名 download_url，免 Bearer 防双鉴权；local dev 非 http 路径降级文本提示）；Android 经 `onOpenUrl` 平台回调（Intent / Desktop.browse）
- **错题详情（iOS）**：知识点 chips（forest id→name 映射）、历史版本只读区（local_snapshots 冲突快照）、编辑弹层（题干/答案/解析/难度 → 本地落库 + op=update mutation 入队，离线优先不打 REST，与服务端 mistakePayload 全量字段对齐）
- **Capture 学科/难度选择器双端**：学科来自 catalog（iOS forest() / Android subjects 表），难度 1-5 选择随录入链路与 mutation payload 上行；iOS 侧补 mistakes.difficulty 索引列（syncSchemaV3 迁移 + 存量回填）
- **Android 知识图谱**：catalog 三表本地直读（新增 `*All` 查询），纯函数组树（buildForest，孤儿/跨学科宽松兜底）+ 染色降级版（overlayStats）+ PREREQUISITE 前置边展示
- **网关限流**（见 §11.2）：ratelimit.go 令牌桶 + 桶表惰性过期治理（1 万键上限/10min 闲置淘汰），429 带 request_id 与 Retry-After
- **自由标签双端补全**：tag 实体同步双向打通（iOS 补本地 tags 表 syncSchemaV4 / Android 补 tagsAll 读路径与 updateLocalMistake），标签管理（系统预置 user_id=NULL 只读、自定义增删改 ≤30 字）、错题打标（tag_ids 全量替换随 update mutation 上行）、列表标签筛选；契约锚点 services/mistake server.go tagPayload {name,type,sort_order}
- **大屏/Pad 适配双端**：宽屏阈值 840（iOS 用 GeometryReader pt、Android 用 BoxWithConstraints dp，MPP 安全）；错题屏宽屏双栏（iOS NavigationSplitView 列表+详情 / Android 列表+内联打标面板），练习屏宽屏题目导航+当前题双栏，其余屏限宽居中；窄屏行为零变化
- **端侧 OCR 混合方案**：iOS/macOS Vision 框架（VNRecognizeTextRequest 中英 .accurate）+ Android ML Kit 中文捆绑模型（16.0.1，随 APK 内置离线可用）——选图后端侧即时出纯文字预览（仅 UI 态，不落库不进 payload，DONE 后服务端权威结果接管）；iOS 顺带落地 VisionKit 文档扫描拍照入口（多页逐页独立录入）与 ≤500KB JPEG 重压缩（超限时触发）
- **pgvector 语义去重（§9.3 第④层增强）**：llm-gateway 新增 EMBED 任务类型（proto TaskType=7 + Embed RPC；OpenAI 兼容 /embeddings，provider 级 `supports_embeddings` 能力标记——DeepSeek 无 embeddings API 标 false，Qwen text-embedding-v3 样例入 config.example.yaml；mock embedder 用 bigram hashing trick 造语义保真向量，离线可测）；practice 管线在 SimHash 之后、交叉验证之前按余弦相似度 >0.92（`PRACTICE_SEMDUP_THRESHOLD` 可调）查重丢弃，EMBED 故障降级仅 SimHash 不阻塞生成；sqlc 可空 vector 必须 `*pgvector.Vector`（零值会编成 `'[]'` 触发维度错误）；dev DB 已切 pgvector/pgvector:pg16 镜像，devstack 迁移按扩展可用性条件降级
- **typst PDF 排版引擎**（决策落地）：`EXPORT_RENDERER=typst|gofpdf` 缺省 typst；自研 LaTeX→typst 递归下降转换器覆盖 K12 公式子集（分式/根式/上下标/希腊字母/矩阵/cases/对齐环境/约 70 符号命令），逐公式 probe 编译错误隔离（单公式失败按源码排印）；三级降级链 typst→gofpdf→HTML 均不阻断导出；e2e 产物元数据实测含 Typst 字样
- **catalog 增量 diff**（迁移 000014 + SYNC_PROTOCOL §5.3）：seedctl apply 同事务把变更记入 `catalog_changes`（按 catalog 版本号分组），knowledge-svc CatalogPull 在日志完整覆盖 `(客户端版本, 当前版本]` 时只下发 diff（upsert/delete 与 user_data 域同语义，客户端零改动），version=0 或日志裁剪/断层自动回退全量快照；日志保留最近 50 个版本（`SEEDCTL_CATALOG_LOG_KEEP_VERSIONS` 可调），apply 提交后 best-effort 裁剪
- **错题详情/编辑双端对齐**：Android 补齐详情页（题干/LaTeX 附注/选项/答案/解析/掌握度/难度★/知识点 chips/已打标签）与内容编辑（updateMistakeContent 全量 payload 不丢 tag_ids/kp_ids，离线优先上行），宽窄屏双形态（窄屏对话框/宽屏右栏面板）
- **导出筛选 UI 双端扩展**：知识点树多选（iOS DisclosureGroup 勾选/Android 搜索+勾选列表，学科切换自动剪枝跨学科勾选）、掌握度三选、日期范围（iOS DatePicker 钳制/Android yyyy-MM-dd 严格校验）；filters 全空时请求体保持最小
- **tags 软删全链路闭环**（迁移 000013）：删除以 op=delete 事件传播多设备，双端 delete 下行路径经测试锁定（通用分发本就正确）；系统预置拒写；mistake_tags 读侧过滤不级联
- **手机号放号重注册 + 注销冷静期**（迁移 000015）：phone 唯一约束改部分唯一索引（`WHERE deleted_at IS NULL`，软删行不占号）；Login 状态机——冷静期内（`USER_DELETE_COOLING_DAYS` 缺省 15）未确认返回 409 ACCOUNT_COOLING（验证码不消费，同码可重试）、confirm_restore=true 恢复原账号、超期自动注册新 user_id；双端登录页「恢复账号并登录」确认弹窗（同验证码重试，输入保留）
- **安全审计修复（四域并行审计 → 严重/高危清零）**：① uploads 端点验签（gateway 持 JWT_SECRET 经 `auth.NewServerManager` 验签取 sub，非 dev 剥离入站 X-User-Id）；② fail-closed 密钥治理（`AUTH_DEV_MODE=true` 才允许 x-user-id 回退，非 dev 空/弱/dev 值 JWT_SECRET 拒绝启动，空密钥 HMAC 永不过验签）；③ 限流防绕过（XFF 仅可信代理 `GATEWAY_TRUSTED_PROXIES` 采信且取右起第一个不可信跳，用户桶键改验签后身份）；④ SMS 验证码日志掩码（LogSender 仅 dev 可用，非 dev 未配 webhook 拒绝启动）；⑤ 网关 Internal 错误统一固定文案（原始详情只进日志带 request_id）；⑥ 客户端静态数据保护（Android EncryptedSharedPreferences + 明文迁移、Desktop token 0600/目录 0700 + device_id 持久化去占位、cleartext 收紧模拟器回环白名单、allowBackup=false、release R8 混淆、STS 上传 host 白名单防 token 外发）；⑦ refresh token 轮换原子化（`ConsumeRefreshToken` 单语句条件 UPDATE，影响行数=1 为唯一签发凭证，并发下同 token 必只有一方胜出——并发冒烟 + `-race` 实测）；⑧ S3 代理读 Content-Type 按 key 扩展名白名单强制推导、不透传对象元数据（防直传写入 text/html 同源 XSS），local/S3 两路径均加 `X-Content-Type-Options: nosniff`（测试以污染的 text/html 元数据锁定）；⑨ access token TTL 默认 2h→30m（注销后残余有效窗口线性收缩，客户端 401→refresh 轮换无感续期），`JWT_ACCESS_TTL` 可覆盖（>24h/非法回退缺省）；⑩ typst 沙箱显式化（`--root` 锁临时目录；编译前扫描生成源，未转义的 `@preview`/`#import`/`#include`/`#eval` 一律拒绝——按前导反斜杠奇偶判转义，注入回归测试锁定）；⑪ compose 开发栈全端口绑 127.0.0.1（默认口令中间件不对局域网暴露）+ `deploy/PRODUCTION.md` 生产部署清单（凭证/网络/数据/应用/客户端五域）；⑫ MathJax CDN 钉死 3.2.2 + sha384 SRI + crossorigin（防 CDN 投毒，双工具哈希互验）；⑬ llm-gateway 服务间鉴权（`auth.UnaryInternalInterceptor` 仅接受 internal 令牌——成本敏感服务终端用户 access token 直连被拒；ocr/practice 调用方经 `AppendInternalCall` 注入纯服务级令牌）+ dev 监听绑 127.0.0.1；⑭ 服务间 gRPC TLS 配置点（`pkg/grpcx`：`GRPC_TLS_CERT_FILE/KEY_FILE` 服务端、`GRPC_TLS_CA_FILE/GRPC_TLS_SERVER_NAME` 客户端，仅配一侧 fail-closed 拒绝启动/握手失败；10 处 insecure 拨号全部收编 `grpcx.Dial`，自签证书端到端握手测试锁定）；⑮ internal 令牌 aud 越权治理（`IssueInternal`/`AppendInternalCall` 签发携带 aud=目标服务名，`UnaryInterceptor`/`UnaryInternalInterceptor` 按本服务名校验——任一服务被击穿其令牌不能冒充他服务，dev 模式不匹配仅记日志放行；mistake 侧 ApplyOcrResult/GetKpStats/CreateMistake 与 review 侧 CreatePlan/ApplyPracticeResult 接入 `RequireInternalMethods` 方法闸门，终端用户 access token 伪造 OCR 回写/判分回灌被拒，ListMistakes 等用户共用方法不闸）

**验证基线**：Go 35 包全绿（含 TestSemanticDedupSmoke 真实 pgvector schema 下 PASS、TestCatalogDiffSmoke 增量 diff 全真跑、放号/冷静期冒烟真实跑、网关伪造身份/自签 JWT/XFF 绕过拒绝用例）；iOS 87 tests / Android 118 tests 全绿；devstack e2e ALL GREEN（真实登录 token 走验签路径全 8 步）。

**已知边界（需外部条件，非代码缺口）**：LLM/Mathpix/APNs/FCM 真实凭证未接入（通道均已实现，LLM 可用 mock provider 联调；OCR 另有 PaddleOCR 自托管通道）；~~PDF 中 LaTeX 按源码排印（需排版引擎决策）~~（typst 排版引擎已落地：EXPORT_RENDERER=typst|gofpdf 缺省 typst，LaTeX→typst 转换层覆盖 K12 公式子集并逐公式错误隔离——单个公式失败按源码排印不拖垮整份文档；typst 二进制缺失/编译失败回退 gofpdf，再失败回退打印友好 HTML，均不阻断导出）；~~注销手机号放号待产品决策~~（已落地：迁移 000015 部分唯一索引 users_phone_active_key——活跃行号码唯一、软删行不占号；注销冷静期 15 天（USER_DELETE_COOLING_DAYS 可调）内登录返回 409 ACCOUNT_COOLING、确认后恢复原账号，超期视为放号自动注册新 user_id、老软删行保留待运营清除；反复注销重注册刷配额是已知风险点，留待运营规则）；~~macOS 桌面独有交互（快捷键/多窗口/菜单栏）未做~~（v1.6 已落地：Cmd+1…7 切 tab / Cmd+N 快速录入 / Cmd+R 立即同步（SwiftUI Commands），错题详情独立窗口（WindowGroup(id:for:) 承载 mistake id，详情工具栏 + 列表右键入口），MenuBarExtra 菜单栏常驻（待复习数 + 快速操作），⌥⌘N 全局快捷键（NSEvent 全局监听——只能响应不能消费，监听其他 App 前台事件需辅助功能权限，未授权退化为前台生效），关闭最后窗口不退出驻留菜单栏）；Windows 打包（jpackage msi/exe）未实测；端侧 OCR 仅纯文字预览（公式识别仍依赖服务端），VisionKit 多页扫描逐页独立录入；dev 共享 Kafka broker 下历史冒烟事件会被新消费组重放（幂等跳过，属安全噪声）。

**协议层已知限制**：~~tags 表无 deleted_at，DeleteTag 为硬删——已删标签不会以 delete 事件出现在其他设备的 pull 序列里，多设备端已引用的旧标签需等游标重建才消失（客户端 UI 已做选中标签消失的防御）；如需严格多设备一致性，给 tags 加 deleted_at 软删即可（改动小，暂未做）~~（已修复：迁移 000013 起 tags 软删，删除以 op="delete" 事件进入 pull 序列传播到其他设备，系统预置标签拒写，mistake_tags 不级联清理、读侧 join 过滤已删标签；iOS/Android 客户端 delete 事件适配已完成并经测试锁定）。

## 附：实现状态快照（v1.5 时点）

**本轮新增（全部实测验证）**：
- **REST 边缘网关 services/gateway**（决策见 §5.1）：openapi.yaml 28 路径全部落地，6 组 bufconn 冒烟测试（错误映射/sync bytes↔JSON/catalog ETag/uploads 防护/身份透传/协议版本）
- **llm-gateway mock provider**：`type: mock` 配置即启用，罐头响应与消费方解析器有契约测试；generate/verify 答案一致设计使交叉验证链路在无 key 环境真实走通
- **devstack 全栈联调**：`scripts/devstack.sh up` 一键起 11 个进程（9 服务 + relay + gateway），`e2e` 端到端 **ALL GREEN**（登录/catalog ETag/录入 OCR/同步/复习/练习/导出 PDF/知识/统计）
- **客户端 SSOT 完成**：Android AppState 改 Repository 驱动（本地评分落库 + 防抖上行 + 启动会话恢复），catalog ETag 持久化（SharedPreferences/桌面文件）；iOS catalog 三表落地（syncSchemaV2）、知识树本地渲染 + 染色、死信 UI（重试/丢弃）
- **录入链路四端可用**：iOS CaptureView（PhotosPicker/macOS NSOpenPanel）、Android（Photo Picker）/桌面（FileDialog）→ STS 直传 → 本地 PENDING 落库 → 上行 → OCR → confirm-ocr 确认页
- **对象存储（S3 兼容）**：pkg/storage 统一抽象（local|s3）；s3 模式 STS 预签名 PUT 直传 + 网关鉴权代理读 + 导出产物入桶与 1h 预签名 download_url；devstack 默认 SeaweedFS 容器（59000），e2e 双模式（s3/local）均验证通过；客户端对预签名 URL 自动免 Bearer
- **已修复的潜伏缺陷**：eventbus 消费组 StartOffset LastOffset→FirstOffset（发布/订阅竞态丢事件，见 §5.2）

**已知边界（需外部条件，非代码缺口）**：LLM/Mathpix/APNs/FCM 真实凭证未接入（通道均已实现，LLM 可用 mock provider 联调）；PDF 中 LaTeX 按源码排印（需排版引擎决策）；~~注销手机号放号待产品决策~~（已落地：迁移 000015 部分唯一索引 users_phone_active_key——活跃行号码唯一、软删行不占号；注销冷静期 15 天（USER_DELETE_COOLING_DAYS 可调）内登录返回 409 ACCOUNT_COOLING、确认后恢复原账号，超期视为放号自动注册新 user_id、老软删行保留待运营清除；反复注销重注册刷配额是已知风险点，留待运营规则）；~~客户端 Capture 屏学科/难度选择器待接知识体系~~（v1.6 已接线）；~~dev 共享 Kafka broker 下历史冒烟事件会被新消费组重放（幂等跳过，属安全噪声）~~（已由 `KAFKA_TOPIC_PREFIX` 环境隔离根治：devstack 用 `dev.*` topic 空间，冒烟/生产无前缀，见 §5.2）。

## 附：实现状态快照（v1.4 时点）

**已落地并验证**（单测 + 真实 PG/Kafka/Redis/Nacos 冒烟全绿）：
- 9 个微服务骨架与核心链路：错题同步 push/pull、复习闭环、生成管线（交叉验证 + 仲裁）、知识体系（递归 CTE 脉络/诊断/路径）、用户认证（JWT 轮换 + 注销）、统计、导出（PDF）、推送（Mock）、OCR worker
- 事件链路：outbox + relay → Kafka 六类业务事件 + generation.requested / grading.requested / export.requested 三类触发事件；worker 已改事件驱动（30s 轮询兜底）；relay 预建主题、message_key 保序、部分失败提交进度
- 服务间安全：内部令牌（HS256 共用 JWT_SECRET，5 分钟，subject=svc:服务名 + acting_user_id 代行），替换全部 x-user-id 明文透传
- 可观测与服务治理：OTel tracing（otelgrpc stats handler，OTEL_EXPORTER_OTLP_ENDPOINT 门控，零配置零成本）+ Nacos 服务注册（NACOS_ADDR 门控，优雅注销，grpcx 统一装配，全部 main 已接线）+ Recovery 拦截器
- LLM 网关：路由/熔断（sony/gobreaker：连失败 3 次、30s 半开，与 ocr 熔断器参数对齐）/降级（含不支持结构化输出模型的 prompt 降级 + 提取校验）+ 计量 + 日配额；仲裁路由 deepseek-reasoner
- 练习域：生成/判分双 worker（事件触发）、生成日配额、套卷超时 FAILED 兜底、cursor 分页、SMART 规则引擎、KpPath 注入 prompt、死信人工裁定自动补回灌、举报审核日志告警 + internal ops 面处置（举报题下架/恢复、判分死信重排队）、90 天同步历史清理、漏复习补偿
- 复习域：掌握度精确回写（mastery_changed_at）、新错题日配额、Redis ZSET 延迟队列复习提醒全链路
- 导出域：真实 PDF（gofpdf + Noto Sans SC 子集内嵌，SIL OFL 许可，字体缺失降级 HTML）、导出任务事件触发
- 供应商：Mathpix（重试分类 + 熔断）、PaddleOCR 自托管 sidecar（services/ocr/sidecar + compose `paddleocr` profile，开源替代/toB 私有化通道；Go provider 负责把 object_key 拉图转 b64，sidecar 无凭证）、SMS Webhook、OCR 结果 TAG_KP 打标
- 工程化：seedctl validate/diff/apply（--prune / --create-subject，subjects.name 唯一约束）、ocr_tasks user_id 冗余列、错题软删、用户注销
- 客户端：clients/ios（SwiftPM 核心库 25 测试全绿：算法/同步/GRDB/重试/刷新/调度；Keychain token、401 刷新、BGTaskScheduler；SwiftUI 双端 typecheck）；clients/android（KMP 28 jvmTest 全绿：算法/SQLDelight 本地库/ApiClient 退避刷新/调度；androidApp APK、desktopApp DMG 构建通过）

**已修复的潜伏缺陷**（本轮验证暴露）：generated_problems 全列扫描（SELECT */RETURNING *）遇 NULL embedding 扫不进 pgvector.Vector——生产组装与存题路径必挂，此前被冒烟测试预填 embedding 掩盖；已改显式列清单。

**已知边界（需外部条件，非代码缺口）**：LLM/APNs/FCM/对象存储真实凭证未接入（通道均已实现；Mathpix 凭证为可选增强而非阻塞——PaddleOCR 自托管通道已落地：provider + sidecar + compose profile）；PDF 中 LaTeX 按源码排印（公式渲染需排版引擎）；download_url 待对象存储预签名；Nacos 3.x 的 OpenAPI v1 实例查询已移除（集成测试用 v3 API，SDK 注册不受影响）；~~注销手机号放号待产品决策~~（已落地：迁移 000015 部分唯一索引 users_phone_active_key——活跃行号码唯一、软删行不占号；注销冷静期 15 天（USER_DELETE_COOLING_DAYS 可调）内登录返回 409 ACCOUNT_COOLING、确认后恢复原账号，超期视为放号自动注册新 user_id、老软删行保留待运营清除；反复注销重注册刷配额是已知风险点，留待运营规则）；UI 层 SSOT 改造（AppState 读写本地库）是客户端下一步。

## 附：待细化清单（开发前置）

1. ~~同步协议详细规格~~ ✅ 已完成 → `SYNC_PROTOCOL.md`（v1.0）
2. ~~OpenAPI 接口清单草案~~ ✅ 已完成 → `openapi.yaml`（v0.1.0-draft，28 路径 / 19 schema）
3. ~~复习算法测试用例 JSON~~ ✅ 已完成 → `review_algorithm_test_cases.json`（spec v1.0，8 用例，参考实现已验证通过）
4. ~~知识点种子数据格式规范~~ ✅ 已完成 → `SEED_FORMAT.md`（v1.0；首批目标：人教版初中数学 300~500 知识点 + 800~1200 条边，2~3 人周）
5. ~~v1.1 DDL 补丁~~ ✅ 已完成 → `db/migrations/000002_sync_and_seed_support.up.sql`（含 sync_seq 序列与回填、processed_mutations、outbox_events、push_tokens、catalog_meta、种子数据字段）

**开发前置文档已全部就绪。** 后续待办转入工程实现：proto 契约定义、seedctl 导入工具、各服务骨架搭建。
