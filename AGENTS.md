# Exercitare / Mathematics 开发指南

## 项目概览

这是面向 K12（小学、初中、高中）学生的错题整理与学习系统，英文应用名统一为 **Exercitare**。核心业务链路是：

**拍照或手动录入 → OCR 与知识点归类 → 间隔重复复习 → LLM 变式练习 → 知识体系与薄弱诊断**。

仓库是 monorepo，包含：

- Go 微服务后端、REST 边缘网关、OCR worker、outbox relay 和内容工具。
- SwiftUI 原生 Apple 客户端（iOS/macOS）。
- Kotlin Multiplatform + Compose 客户端（Android/Desktop）。
- 独立 Flutter 客户端（iOS/Android/macOS/Windows/Linux）。三套客户端复用后端契约和算法规格，不共享端内代码。

Go module 为 `github.com/phantommatthew/mathematics`。项目文档和注释以中文为主；`pkg/subjectprofile` 等少量包使用英文，修改时沿用所在文件的现有语言与风格。

### 文档基准

| 文件 | 用途 |
|---|---|
| `docs/README.md` | 专题文档统一索引；新增架构、协议、规划和功能文档放入 `docs/` 并登记。 |
| `docs/ARCHITECTURE.md` | 架构基准。架构决策变化时先更新此文档，再让实现对齐。末尾的 v1.x“实现状态快照”是历史记录，不代表当前功能或验证结果。 |
| `README.md` | 当前功能、快速开始、端口和仓库布局总览。 |
| `openapi.yaml` | 客户端 REST/JSON 契约，由 `services/gateway` 实现。 |
| `docs/SYNC_PROTOCOL.md` | 离线同步的唯一详细协议基准；字段变更须遵守其版本兼容流程。 |
| `docs/SEED_FORMAT.md` | `seed/` 内容源文件、编码、审核和导入规则。 |
| `review_algorithm_test_cases.json` | Go/Swift/Kotlin/Dart 共用的复习算法权威测试规格。 |
| `deploy/PRODUCTION.md` | 生产凭证、网络、数据、应用和客户端发布清单。 |
| `clients/*/README.md` | 各客户端当前工具链、能力范围、构建方法和平台限制。 |

## 技术栈与运行时架构

### 技术栈

- **后端**：Go 1.27.1（见 `go.mod`）、`google.golang.org/grpc`、标准库 `net/http`、pgx/v5、sqlc、PostgreSQL + pgvector、Redis、Kafka KRaft、Nacos、S3 兼容对象存储、OpenTelemetry。服务入口直接装配 `grpc.Server` 和 HTTP server；当前代码及 `go.mod` 未使用 Kratos。
- **AI/OCR**：内部 llm-gateway 支持 OpenAI 兼容 Provider、mock、路由、fallback、熔断和计量；OCR 支持 mock、Mathpix、PaddleOCR sidecar、Kimi/Kimi Coding Plan/GLM 视觉模型。
- **导出**：默认 Typst，降级到 gofpdf，再降级为打印友好 HTML；中文字体使用 Noto Sans SC。
- **Apple**：SwiftPM（swift-tools 6.0，核心包当前 Swift 5 language mode）、SwiftUI、GRDB.swift 7.9、iOS 16+/macOS 13+；App 工程由 XcodeGen 描述，公式渲染另用 SwiftMath。
- **Android/Desktop**：Kotlin 2.2.10、Compose Multiplatform 1.12.1、Ktor 3.6、SQLDelight 2.1、AGP 9.4.1；`:shared` 为 KMP 共享层。
- **Flutter**：`clients/flutter/README.md` 记录的已验证工具链为 Flutter 3.47.8 / Dart 3.13.7；`pubspec.yaml` 的 SDK 约束为 `^3.8.1`。使用 Dio、Riverpod、Drift/SQLite、flutter_secure_storage、Firebase/Workmanager 和 flutter_math_fork。
- **可选 OCR sidecar**：`services/ocr/sidecar` 是独立 Python/PaddleOCR 服务，不是 Go 后端进程的一部分。

### 请求与事件流

```text
客户端
  → HTTPS/REST/JSON
  → 生产 APISIX（本地可省略）
  → services/gateway（REST → gRPC、鉴权、限流、ETag、上传代理）
  → 各业务 gRPC 服务

业务写库 + 同一事务写 outbox_events
  → cmd/outboxrelay
  → Kafka
  → OCR、通知、复习、统计等消费者
```

- 客户端只调用 REST 边缘；服务间同步调用使用 gRPC，状态变化使用事件。
- llm-gateway 是内部服务，不能暴露到客户端网关。
- 本地 devstack 使用 SeaweedFS 提供 S3 API；生产可接其他 S3 兼容服务。
- 服务默认共享开发 Postgres 数据库，但仍须遵守逻辑数据归属，不得借此随意跨服务写表。

### 服务与默认端口

| 端口 | 服务 | 主要职责 |
|---|---|---|
| 9080 | `services/gateway` | 唯一客户端 REST 入口；OpenAPI 到 gRPC 的显式转译。 |
| 9100 | `services/llmgateway` | 内部 LLM Provider、路由、验证、判分、计量。 |
| 9101 | `services/mistake` | 错题、标签、user_data 同步、学习工作台、分析/报告、辅导与竞赛出处。 |
| 9102 | `services/review` | 复习计划、复习日志、SM-2 简化算法、review_data 同步。 |
| 9103 | `services/practice` | 变式生成、题库/BANK 练习、套卷、判分、practice_data 同步。 |
| 9104 | `services/knowledge` | 学科/教材/知识树和图、catalog、内容贡献与独立审核。 |
| 9105 | `services/user` | 短信登录、JWT/refresh、用户资料、家庭关系、恢复码与案件。 |
| 9106 | `services/stats` | 总览、趋势和薄弱统计。 |
| 9107 | `services/export` | 异步 PDF/HTML 导出。 |
| 9108 | `services/notification` | APNs/FCM、通知偏好、免打扰与延迟通知。 |
| 9109 | `services/org` | 组织、班级、成员 RBAC、作业及授权评分。 |
| 无 | `services/ocr` | Kafka 消费者和 OCR worker，不提供客户端端口。 |
| 无 | `cmd/outboxrelay` | 将 outbox 事件可靠投递到 Kafka。 |

各地址和 DSN 可由对应 `*_SVC_ADDR`、`DATABASE_URL` 等环境变量覆盖，具体见各 `cmd/main.go`。

## 代码组织

```text
proto/<service>/v1/             protobuf 源契约
gen/<service>/v1/               protoc 生成 Go 代码，勿手改
services/<service>/
  cmd/main.go                   配置、依赖和监听接线
  internal/server/              gRPC 或 HTTP 业务入口
  internal/repo/queries/        sqlc SQL 源文件
  internal/repo/sqlcdb/         sqlc 生成代码，勿手改
  internal/{worker,consumer}/   异步任务和事件处理（按服务需要）
pkg/                            后端共享基础设施和纯领域逻辑
cmd/seedctl/                    课程种子 validate/coverage/diff/apply
services/knowledge/cmd/contentctl/  题库 bundle validate/import
clients/ios/                    SwiftPM 核心包 + SwiftUI 双 target App
clients/android/                :shared、:androidApp、:desktopApp
clients/flutter/lib/core/       模型、复习、同步、上传等端内核心逻辑
clients/flutter/lib/data/       API、凭证、Drift、Repository
clients/flutter/lib/features/   各业务页面
clients/flutter/lib/shared/     AppController 和共享 UI
db/migrations/                  全局有序 SQL 迁移及 down 文件
seed/                           多学科、教材、竞赛和跨学段 YAML 内容源
scripts/devstack.sh             本地全栈构建、启动和真实 e2e
deploy/compose/                 仅中间件的本地 Docker Compose
deploy/apisix/apisix.yaml       APISIX standalone HTTP 转发配置
.github/workflows/ci.yml        CI 构建和测试矩阵
```

`pkg/` 的主要边界：`auth`（JWT/internal token）、`grpcx`（gRPC/TLS/Nacos）、`eventbus` 与 `outbox`（事件可靠性）、`delayqueue`（Redis ZSET）、`storage`（S3）、`reviewengine`（复习算法）、`syncguard`/`syncretention`（同步屏障与清理）、`telemetry`、`subjectprofile`、`curriculum`、`competition`、`notebookarchive` 等。共享包应保持通用，业务规则优先留在属主服务。

## 构建与本地运行

### 后端常用命令

在仓库根目录执行：

```bash
make build          # go build ./...
make test           # go test ./...；未配置 smoke 环境时相关测试会跳过
make fmt            # gofmt -w pkg services cmd && go vet ./...
make seed-validate  # go run ./cmd/seedctl validate ./seed
```

单独启动服务可使用 `go run ./services/<service>/cmd`，例如：

```bash
go run ./services/gateway/cmd
go run ./services/mistake/cmd
go run ./services/user/cmd
```

生产模式下需要合规的 `JWT_SECRET`。仅本地显式设置 `AUTH_DEV_MODE=true` 时，才允许开发身份回退和 devstack 的固定开发密钥。

### 推荐的全栈联调

```bash
make devstack-up          # 迁移 mistakes_dev、导入种子、编译并启动全部进程
scripts/devstack.sh status
scripts/devstack.sh config # 查看 Provider/模型/配置路径，不打印 Key
make devstack-e2e         # 完整步骤 1–28
make devstack-e2e-extra   # 仅扩展步骤 9–28，便于反复调试
make devstack-down
```

devstack 默认使用 mock 文本 LLM，无需真实模型 Key；OCR 默认也为 mock，除非 `.env` 另行指定。日志、PID、二进制、上传和导出产物在 `.devstack/`。

它复用 `mistake-pg`（55432）、`mistakes-dev-kafka`（9092）和 `mistake-redis`（56379），业务库为 `mistakes_dev`。Postgres 与 SeaweedFS 可按脚本自动创建；Kafka 和 Redis 容器须已存在，脚本会启动已停止的容器。不要把这些端口与 compose 的 Postgres 5432、Redis 6379 混用。

本地模型或 OCR 配置：

```bash
cp .env.example .env
# 填入所需 Key；显式 shell 环境变量优先于 .env
make devstack-up
```

真实文本模型还需准备 `services/llmgateway/config.yaml`，可参照同目录 `config.example.yaml`，并设置 `LLM_GATEWAY_CONFIG`。这两个本地配置文件均被 gitignore。只使用 mock 时不要求这些文件。

### 仅启动中间件

```bash
make compose-up
make compose-down
```

`deploy/compose/docker-compose.yml` 启动 pgvector/PostgreSQL 16、Redis 7.4、Nacos 3.2.4、Kafka 3.9.1；PaddleOCR 在独立 `paddleocr` profile 下。业务服务仍在宿主机用 Go 运行。

迁移工具默认为 `golang-migrate`：

```bash
make migrate-up       # 可用 DATABASE_URL 和 MIGRATE 覆盖默认值
make migrate-down     # 回滚一个版本，执行前先确认数据影响
```

### Apple 客户端

```bash
cd clients/ios
swift build
swift test

# 生成并测试 App；XcodeGen 和 Xcode 需另行安装
xcodegen generate
xcodebuild test -project Exercitare.xcodeproj -scheme Exercitare \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO
xcodebuild test -project Exercitare.xcodeproj -scheme ExercitareMac \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

模拟器名称按本机可用设备调整。`swift build/test` 只覆盖 `ExercitareClientCore`，不编译 `App/`；App 的 Swift 5/6、iOS/macOS typecheck 和 SwiftMath 准备步骤见 `clients/ios/README.md`。

### Android/Desktop 客户端

```bash
cd clients/android
./gradlew :shared:jvmTest :androidApp:compileDebugKotlin :desktopApp:compileKotlin --console=plain
./gradlew :androidApp:assembleDebug :androidApp:lintDebug --console=plain
```

CI 使用 Temurin JDK 17 运行 `:shared:jvmTest`。本机 JDK、SDK 路径由工具链或未被跟踪的 `local.properties` 提供，不要在 `gradle.properties` 写死机器路径。

### Flutter 客户端

```bash
cd clients/flutter
flutter pub get
dart format --output=none --set-exit-if-changed lib test tool
flutter analyze
flutter test

flutter run -d <device> --dart-define=MISTAKE_BASE_URL=http://<host>:9080
```

根目录也提供 `make flutter-analyze`、`make flutter-test`、`make flutter-apk` 和 `make flutter-linux`。Android 模拟器默认访问 `10.0.2.2:9080`，其他平台默认 `localhost:9080`。Windows 和 Linux 桌面构建须在对应系统上执行。

## 生成代码、数据库与内容变更

### Protobuf 与 REST

```bash
make proto
```

该命令需要 `protoc`、`protoc-gen-go`、`protoc-gen-go-grpc`，会删除并重建整个 `gen/`。修改 `proto/` 后运行它并提交生成结果；不要手改 `gen/`。若变化影响客户端 REST，还要同步检查 `openapi.yaml`、gateway 路由/转译、错误映射和三套客户端模型。

### sqlc 与 Drift

- 修改 `services/*/internal/repo/queries/*.sql` 或迁移后，在根目录运行 `sqlc generate`。输出位置由 `sqlc.yaml` 固定，不要手改 `sqlcdb/`。
- 修改 Flutter Drift 表结构后：

  ```bash
  cd clients/flutter
  dart run build_runner build --delete-conflicting-outputs
  ```

  `lib/data/db/app_database.g.dart` 等生成源码随仓库保留；`pubspec.lock` 也保留。

### SQL 迁移

- 文件名为 `NNNNNN_<name>.up.sql` 和对应 `.down.sql`，使用下一个未占用编号，up 按文件名字典序执行，down 逆序执行。
- 每个 down 必须与 up 严格互逆，并能单独通过 `psql -v ON_ERROR_STOP=1` 执行。devstack 还维护无 pgvector 环境的 vector 降级路径，新增 vector 语句时须同步考虑。
- 新表遵循 `db/migrations/README.md`：带 `tenant_id text NOT NULL DEFAULT 'default'` 占位。当前并未实现共享实例的多租户隔离。
- 部署顺序是先应用迁移，再发布依赖新结构的服务；大表索引和生产回滚按 `deploy/PRODUCTION.md` 预先演练。

### 课程与题库内容

```bash
go run ./cmd/seedctl validate ./seed
go run ./cmd/seedctl coverage ./seed
# 配置 DATABASE_URL 后幂等导入；保留现有数据时不加 --prune
go run ./cmd/seedctl apply ./seed --create-subject

go run ./services/knowledge/cmd/contentctl validate <bundle-dir>
go run ./services/knowledge/cmd/contentctl import <bundle-dir> --author <uuid> [--update]
```

课程 YAML 是内容源，数据库是导入产物。稳定 `code` 发布后不改；废弃内容用 `deprecated`，不要直接删除已发布节点。AI 建议边使用 `LLM_SUGGESTED`，未经真实审核不得标为已审核。题库和讲义更新追加修订，作者不能自审自发布。学科由 catalog 决定，不能假设数学固定为 ID 1。

## 开发与契约约定

- Go 代码执行 `gofmt` 和 `go vet`；Kotlin 使用官方风格；Dart 使用 `dart format` 与 `flutter_lints`。沿用本目录现有命名和分层，不引入另一套架构模板。
- REST JSON 使用 `snake_case`，端内模型可转驼峰。Swift 的显式 `CodingKeys`、Kotlin serialization 和 Dart JSON 映射都要与 `openapi.yaml` 对齐。
- 每张表有明确属主服务。跨服务命令/查询走 gRPC，状态通知走 Kafka；不要新增跨服务写库或把已有统计只读例外扩散成通用访问方式。
- 业务状态变更和 outbox 写入必须同事务。消费者按 `event_id` 幂等，消息 key 通常为用户 ID；多环境共享 broker 时统一配置 `KAFKA_TOPIC_PREFIX`。
- 核心离线同步有 `user_data`、`review_data`、`practice_data`、`catalog` 四个 scope。客户端可创建实体使用 UUID；push 每批最多 200 条，pull 每页最多 500 条。
- 游标只能使用服务端 `sync_seq`（catalog 使用版本号），不能用 `updated_at`。新增可同步表必须复用 `syncguard` 的分配与拉取屏障，并更新协议、迁移和客户端。
- mistake/tag 采用实体级 LWW，review plan 以服务端为权威，review log/practice attempt 为 append-only；冲突只确认对应 mutation，保留后续本地编辑与冲突快照。
- `/learning/**`、家庭、内容治理、分析报告、辅导等独立在线域不属于旧的四 scope 同步协议。其本地草稿/待提交队列须按账号、API 环境及必要的孩子作用域隔离，409 不得自动覆盖。
- 修改复习算法时，先修改根 `review_algorithm_test_cases.json` 并按规格流程更新 `spec_version`，同步 Apple 和 Kotlin 测试资源副本，再运行 Go、Swift、Kotlin、Flutter 的算法测试。
- devstack 为测试放宽组织统计阈值、认证限流和练习配额，并默认开放竞赛学段；这些值仅用于本地，不能复制到生产。

## 测试策略与 CI

### Go

```bash
go test ./...
go test ./services/<service>/...        # 变更服务的定向回归
```

普通单测不依赖外部服务。真实基础设施测试由环境变量门控，未配置时跳过：

- `SMOKE_DATABASE_URL`：PostgreSQL 冒烟。
- `SMOKE_REDIS_ADDR`：Redis 延迟队列/提醒冒烟。
- `SMOKE_KAFKA_BROKERS`：Kafka、事件和 outbox 冒烟，通常还需数据库 DSN。

本地共享 PG 容器为 `mistake-pg`（localhost:55432）。建独立测试库、应用迁移及身份注入方法见根 `README.md` 的“测试说明”。多个包临时共用同一冒烟库时使用 `-p 1`，避免夹具互相清理。CI 的 PostgreSQL 测试按 practice、mistake、review、outbox/syncguard 分为独立空库任务，均使用 `go test <packages> -p 1 -count=1`。

涉及完整跨服务链路时，优先运行 `make devstack-up && make devstack-e2e`。内容发布正向分支要求启动前配置专用 `DEVSTACK_CONTENT_REVIEWER_ID` 和 `KNOWLEDGE_CONTENT_REVIEWER_IDS`；人工案件正向分支还需 `FAMILY_CASE_OPERATOR_IDS`。未配置时脚本会明确跳过对应分支，不能将其记作已验证。

Flutter 的真实后端冒烟：

```bash
make devstack-up
make flutter-smoke
# 成功标志：BACKEND_SMOKE_ALL_GREEN
```

该工具使用临时 SQLite 和内存凭证，但会读取本地开发库短信码，只能指向 devstack。

### CI 实际覆盖

`.github/workflows/ci.yml` 在 main push 和 PR 上运行：

1. Go build、vet、gofmt 检查和 `go test ./...`。
2. 带真实 pgvector/PostgreSQL 的 practice、mistake、review、outbox 和 syncguard 数据库测试。
3. 真实 Redis 的 delayqueue 和通知提醒测试，以及真实 Kafka + PostgreSQL 的 eventbus、outbox、practice worker 和 export 事件链路测试。
4. `seedctl validate ./seed`。
5. Flutter analyze 和 test。
6. macOS 上的 SwiftPM test。
7. Ubuntu/JDK 17 上的 Android `:shared:jvmTest`。

CI 不运行 devstack e2e、App UI/真机测试、桌面安装包构建或部署。修改这些范围时须补充前述本地命令和对应平台验证。

### 当前验证边界

- 各 README 中的测试数量是各次变更的历史记录，最新工作仍需重新运行命令确认。
- Flutter README 当前记录：`flutter_tts 4.2.5` 与 AGP 9 的上游兼容问题阻断 Android debug 构建。不要通过关闭 AGP built-in Kotlin 或移除功能绕过；修复后运行标准 `flutter build apk --debug` / `make flutter-apk` 验证。
- 真实模型、OCR、APNs/FCM、应用签名、摄像/扫描、后台任务、语音、锁屏/睡眠和 Windows/macOS/Linux 桌面行为均需要相应凭证或物理平台验收，单元测试成功不能替代。

## 安全与隐私

- `.env`、`services/llmgateway/config.yaml`、证书、私钥、keystore、`google-services.json` 和 `.devstack/` 均不得提交。API Key 用环境变量引用，不写入 YAML、日志或客户端源码。
- 非开发模式下，`JWT_SECRET` 必须至少 32 字节且不能是已知 dev 值，否则服务拒绝启动。生产不要设置 `AUTH_DEV_MODE=true`。
- 内部 RPC 使用带目标 audience 的 internal token；终端用户 access token 不能代替。新增内部方法时同时配置方法级权限闸门。
- 只公开 APISIX/边缘入口。业务 gRPC、Postgres、Redis、Kafka、Nacos、对象存储及 APISIX Admin API 9180 都限制在内网或回环。
- `GATEWAY_TRUSTED_PROXIES` 只配置真实代理 CIDR；否则不要信任 `X-Forwarded-For`。
- 上传对象按用户命名空间和扩展名校验；生产使用私有桶。PaddleOCR sidecar 跨主机部署必须配置 `OCR_SIDECAR_TOKEN`，其 `image_url` 调试入口涉及拉图风险。
- 项目处理未成年人学习数据。家庭/教师共享、分析、材料事件和 AI 外发均须保持最小收集、显式授权、可撤回和作用域隔离；密码、恢复码、邀请码、隐藏答案及未授权原始作答不得进入日志、分析或本地草稿。
- 课程框架、竞赛轨道、AI 判分、自评和学习报告都有明确证据边界，不要把草稿标成官方教材、把模型结果标成教师审核，或把自报/计时升级为客观掌握认证。

## 部署

`deploy/compose/docker-compose.yml` 使用默认口令、无 TLS，仅用于本地。生产按 `deploy/PRODUCTION.md` 配置强随机凭证、TLS、私有网络、备份/PITR、Kafka 副本、S3 生命周期、OTel/Nacos、推送和客户端发布。

`deploy/apisix/apisix.yaml` 是 standalone 数据面配置，仅将 HTTP 转发到 edge-gateway；生产需自行启用 TLS、JWT consumer、认证路由豁免及可选外层限流。APISIX 与 gateway 默认都使用 9080，同机部署时必须调整其中一个监听地址。

导出生产环境需准备 Typst 和 Noto Sans SC，或配置 `TYPST_BIN` / `EXPORT_FONT_PATH`。真实 OCR、LLM、短信和推送按供应商配置凭证；llm-gateway 可通过 Nacos data ID 热更新路由。

当前 CI 没有 CD 阶段。仓库包含生产清单和 APISIX 配置，但没有业务服务的完整 Dockerfile、Helm chart 或 Kubernetes 清单；`docs/ARCHITECTURE.md` 中的 ACK/Kubernetes/Helm 是目标部署设计，落地时需另行补齐并验证。
