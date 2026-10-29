# 错题整理 App（Mathematics）

面向学生的错题整理工具。核心价值链：**录入（拍照/OCR）→ 归类（学科/知识点/错因）→ 复习（间隔重复）→ 举一反三（LLM 变式题）→ 诊断（知识体系 + 薄弱分析）**。

Go 1.27 monorepo 后端（微服务：gRPC + PostgreSQL + Redis + Kafka + Nacos）+ 原生客户端（iOS/macOS Swift、Android/桌面 Compose Multiplatform）+ 并行 Flutter 跨平台客户端（iOS/Android/macOS/Windows）。各客户端经 REST 边缘网关（services/gateway，9080）访问后端；APISIX 为生产前置。架构基准见 `ARCHITECTURE.md`，所有实现决策应与其对齐。

## 文档索引

| 文档 | 内容 |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | 架构设计 v1.1：微服务划分、数据归属、复习引擎、LLM 网关、同步原则 |
| [SYNC_PROTOCOL.md](SYNC_PROTOCOL.md) | 离线优先同步协议 v1.0：push/pull 报文、sync_seq 游标、冲突裁决 |
| [SEED_FORMAT.md](SEED_FORMAT.md) | 知识点种子数据格式规范（knowledge-svc 冷启动内容） |
| [openapi.yaml](openapi.yaml) | 客户端 REST 契约 v0.1（由 services/gateway 实现，转译到后端 gRPC） |
| [review_algorithm_test_cases.json](review_algorithm_test_cases.json) | 复习算法（SM-2 简化版）跨端共享测试用例 |

## 快速开始

### 0. 一键全栈联调（推荐）

```bash
make devstack-up    # 中间件容器 + mistakes_dev 库迁移/种子 + 编译起全部服务（gateway :9080，LLM 走 mock，无需 API key）
make devstack-e2e   # 端到端验证：登录 → catalog 同步 → STS 上传 → OCR → 复习 → 练习生成/判分 → PDF 导出 → 知识/统计；并含扩展 9-14：多教材 / 头像 / 班级作业与催交 / 部分得分 / 通知偏好 / 标签·搜索·批量
make devstack-e2e-extra  # 仅跑扩展步骤 9-14（随机手机号新用户，可重复运行）
make devstack-down  # 停止全部服务
```

> devstack 为让 e2e 可测放宽了 org 防差分（`ORG_MIN_COHORT=1`、`ORG_STATS_MIN_TENURE_DAYS=0`）与网关认证档限流（`GATEWAY_RATE_LIMIT_AUTH_*`），仅限本地，生产保持默认。

前置：docker 容器 mistake-pg / mistakes-dev-kafka / mistake-redis 存在（脚本会自动 docker start；SeaweedFS S3 容器缺失时自动创建）。日志在 `.devstack/logs/`。真实 LLM 联调：把 `.devstack/llm-mock.yaml` 换成按 `services/llmgateway/config.example.yaml` 填好 key 的配置。

对象存储：devstack 默认 S3 模式（SeaweedFS 容器，localhost:59000，凭证 minioadmin/minioadmin，桶 mistakes-dev 自动创建）；`DEVSTACK_STORAGE=local make devstack-up` 退回本地盘模式。生产切换：`OBJECT_STORAGE=s3` + `S3_ENDPOINT/S3_BUCKET/S3_ACCESS_KEY/S3_SECRET_KEY`（可选 `S3_USE_SSL`、`S3_PUBLIC_ENDPOINT`）。

### 1. 构建与代码生成

```bash
make proto          # proto/ → gen/ 重新生成 protobuf 代码（需 protoc-gen-go / protoc-gen-go-grpc）
make build          # go build ./...
make test           # go test ./...
make fmt            # gofmt + go vet
```

### 2. 起本地开发依赖

```bash
make compose-up     # PostgreSQL(pgvector/pgvector:pg16) + Redis + Nacos(standalone)
make compose-down
```

等价于 `docker compose -f deploy/compose/docker-compose.yml up -d`。Kafka 在 compose 文件中注释占位，事件链路落地后启用。离线拉不到 pgvector 镜像时，按 compose 文件注释改回 `postgres:16-alpine` 并跳过 vector 扩展。

数据库迁移（需 golang-migrate CLI）：

```bash
make migrate-up     # 默认 DATABASE_URL=postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable
```

### 3. 启动服务与端口

各服务在宿主机 `go run` 启动（或用 `make devstack-up` 一键全起）。客户端入口是 REST 网关 9080；gRPC 端口供服务间调用：

| 端口 | 服务 | proto 包 | 启动命令 |
|---|---|---|---|
| **9080** | **edge-gateway（REST 边缘，客户端入口）** | —（openapi.yaml） | `go run ./services/gateway/cmd` |
| 9100 | llm-gateway（**仅内部**，网关不暴露） | llmgateway.v1 | `make run-llmgateway`（需先 cp config.example.yaml config.yaml 并填 LLM key；无 key 可用 `type: mock` provider） |
| 9101 | mistake-svc | mistake.v1 | `go run ./services/mistake/cmd` |
| 9102 | review-svc | review.v1 | `go run ./services/review/cmd` |
| 9103 | practice-svc | practice.v1 | `go run ./services/practice/cmd` |
| 9104 | knowledge-svc | knowledge.v1 | `go run ./services/knowledge/cmd` |
| 9105 | user-svc | user.v1 | `go run ./services/user/cmd` |
| 9106 | stats-svc | stats.v1 | `go run ./services/stats/cmd` |
| 9107 | export-svc | export.v1 | `go run ./services/export/cmd` |
| 9108 | notification-svc | notification.v1 | `go run ./services/notification/cmd` |
| 9109 | org-svc | org.v1 | `go run ./services/org/cmd` |

鉴权：`JWT_SECRET` 环境变量 + 显式开发开关 `AUTH_DEV_MODE=true`（仅它开启才允许 x-user-id 回退；非 dev 模式 JWT_SECRET 缺失/不足 32 字节/命中已知 dev 值一律拒绝启动）。服务地址/数据库 DSN 均可用环境变量覆盖，默认指向 localhost（见各 `cmd/main.go`）。

### 4. 种子数据校验

```bash
make seed-validate  # 等价于 go run ./cmd/seedctl validate ./seed（SEED_FORMAT.md §6）
```

### 5. 多学科策略

先应用迁移 `000021`，再部署新版 knowledge/practice/OCR 服务。学科与知识点仍从 catalog 同步；导入新科目的 YAML 时可用 seedctl `--create-subject`，不应指定“数学固定为 ID 1”。

knowledge-svc 内置数学、语文、英语、物理、化学提示词策略；`SUBJECT_PROFILES_FILE=/path/to/subjects.yaml` 指定完整替代配置，格式见 [学科策略配置](pkg/subjectprofile/README.md)。配置按 catalog 学科名称/code/别名匹配，未配置科目使用通用严格策略；它不会自动创建学科、教材或题库。生成、验证、仲裁、判分及 OCR 知识点候选均按实际科目处理；本阶段仍使用整体正误判分，不包含作文、听力或部分分。

## 测试说明

- **单元测试**：`go test ./...`（或 `make test`），不依赖外部服务。
- **冒烟测试**：由环境变量 `SMOKE_DATABASE_URL` 门控，未设置时自动跳过。依赖共享 PG 容器 `mistake-pg`（localhost:55432，postgres/postgres）。每个服务用独立库，例如：

  ```bash
  docker exec mistake-pg psql -U postgres -c "CREATE DATABASE mistakes_<服务名>;"
  # 应用迁移（共享容器无 pgvector，需跳过 vector 相关语句）：
  for f in db/migrations/000*.up.sql; do sed -e 's/CREATE EXTENSION IF NOT EXISTS "vector".*/-- vector skipped/' -e 's/VECTOR(1024)/bytea/' -e '/idx_gen_problems_embedding/d' "$f" | docker exec -i mistake-pg psql -U postgres -d mistakes_<服务名> -v ON_ERROR_STOP=1 -q; done

  SMOKE_DATABASE_URL=postgres://postgres:postgres@localhost:55432/mistakes_<服务名>?sslmode=disable \
    go test ./services/<服务名>/...
  ```

  测试内注入身份：`auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})`（`pkg/auth`）。
- **docker 依赖**：冒烟测试需要 mistake-pg 容器；compose 栈（5432）与冒烟库（55432）是两个独立 PostgreSQL，互不影响。

## 仓库布局

```
.
├── proto/                  # protobuf 契约（每服务 <name>/v1/*.proto）
├── gen/                    # protoc 生成码（make proto 产物，勿手改）
├── services/
│   ├── gateway/            # REST 边缘网关：openapi.yaml → gRPC 转译（9080）
│   ├── mistake/            # 错题 CRUD、标签、同步 push/pull（9101）
│   ├── review/             # 复习计划/记录、间隔重复（9102）
│   ├── practice/           # 变式生成编排、套卷、判分（9103）
│   ├── knowledge/          # 知识点树、脉络图（9104）
│   ├── llmgateway/         # LLM 统一接入，仅内部（9100）
│   ├── ocr/                # OCR worker/消费者（无端口，事件驱动）
│   ├── user/ stats/ export/ notification/   # 9105–9108
│   └── <svc>/
│       ├── cmd/main.go           # main 接线（监听、auth 拦截器）
│       └── internal/{server,repo}/   # gRPC handler + sqlc 查询
│           └── repo/{queries,sqlcdb}/   # queries/*.sql → sqlc 生成 sqlcdb/
├── clients/
│   ├── ios/                # SwiftPM 核心库 + SwiftUI App（iOS/macOS）
│   ├── android/            # Compose Multiplatform（Android + Windows/macOS 桌面）
│   └── flutter/            # 并行 Flutter 客户端（Drift/错题管理/图片 OCR/练习/知识体系，四目标平台）
├── scripts/devstack.sh     # 本地全栈联调编排（up/e2e/status/down）
├── pkg/
│   ├── auth/               # JWT 签发/校验、UserIDFromContext
│   ├── grpcx/              # gRPC 拦截器等共享件
│   └── reviewengine/       # SM-2 简化版复习算法（共享测试用例 JSON 校验）
├── cmd/seedctl/            # 种子数据校验/导入工具
├── db/migrations/          # golang-migrate DDL（000001_*.up/down.sql 等）
├── seed/math/              # 知识点种子数据（SEED_FORMAT.md）
├── deploy/
│   ├── compose/            # 本地开发依赖栈 docker-compose.yml
│   └── apisix/             # APISIX standalone 路由表 apisix.yaml
├── sqlc.yaml               # sqlc 配置（各服务查询 → internal/repo/sqlcdb）
├── openapi.yaml            # REST 接口草案
└── Makefile                # proto / build / test / migrate / compose-up ...
```
