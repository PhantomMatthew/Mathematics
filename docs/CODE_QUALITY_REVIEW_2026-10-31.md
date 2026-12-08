# 代码质量审查报告

审查日期：2026-10-31
审查对象：当前工作区代码快照（含未提交的迁移与文档修改）
审查范围：Go 后端、Flutter / Swift / Kotlin 客户端、数据库迁移、CI 配置与工程规范

## 1. 总体结论

**中上水平，约 7/10。**

这是一个工程规范明显高于平均水平的仓库：分层清晰、文档完整，sqlc、数据库迁移、outbox、鉴权、限流和多端测试都有体系化建设。构建、vet、gofmt 和现有测试全部通过，三端测试规模也较大。

但当前更适合“继续迭代”，还不宜直接称为“生产就绪”：

- 关键集成链路在默认 CI 中大量跳过，测试全绿不能证明数据库、消息队列和 worker 路径可靠。
- 仍有少量可以定位的真实缺陷。
- 缺少 lint、race、覆盖率和集成测试门禁。
- 部分服务端和客户端文件过大、函数复杂度过高，后续维护成本会持续上升。

## 2. 实测结果

| 检查 | 结果 |
|---|---|
| `go build ./...` | 通过 |
| `go vet ./...` | 通过 |
| `gofmt -l pkg services cmd` | 无输出 |
| `go test -count=1 ./...` | 0 失败；661 个 pass 事件、241 个 skip 事件 |
| Go 测试规模 | 536 个 `Test` 函数；约 3.1 万行测试代码 / 6.0 万行非测试代码 |
| 默认单测覆盖率 | 25.1%；排除 sqlc 生成码后约 28.5% |
| `golangci-lint run ./...` | 72 个问题：50 errcheck、20 staticcheck、1 ineffassign、1 unused |
| `go test -race`（选定核心包） | 通过 |
| `flutter analyze` | 无问题 |
| `flutter test` | 337 个测试通过 |
| `swift test --skip-update` | 225 个测试通过 |
| `./gradlew :shared:jvmTest --rerun-tasks` | 274 个测试通过，0 失败 / 0 跳过 |

覆盖率分布不均衡：

- 领域层表现较好：`pkg/auth` 87.8%、`pkg/curriculum` 97.1%、`pkg/reviewengine` 100%、`pkg/study` 91.9%、`pkg/subjectprofile` 98.3%。
- 服务端 handler 层偏低：mistake server 10.1%、practice server 1.5%、org server 1.9%、review server 5.8%、stats server 0%。
- `pkg/outbox`、`pkg/syncguard` 默认覆盖率为 0%，因为相关测试全部依赖 `SMOKE_DATABASE_URL`。

## 3. 做得好的地方

### 3.1 架构与文档

- `ARCHITECTURE.md`、`SYNC_PROTOCOL.md`、`SEED_FORMAT.md`、`openapi.yaml` 和迁移 README 都比较完整。
- 52 组 up/down 迁移成对存在，约束、索引和注释写得比较认真。
- 服务边界、数据归属、同步语义和部署注意事项都有文档说明，不是只靠代码口口相传。

### 3.2 数据访问与可靠性

- 使用 sqlc + pgx，基本没有手拼 SQL。
- 事务、outbox、幂等键、租约回收、重试和 fencing token 都有考虑。
- 同步协议、冲突裁决、保留式重建等复杂路径有专门的 `syncx` / `syncguard` / `syncretention` 包。

### 3.3 安全设计

- JWT fail-closed：非开发模式缺少或过短的密钥会拒绝启动。
- 内部服务令牌校验 audience，降低服务被击穿后的横向冒用风险。
- 密码使用 Argon2id。
- 网关有限流、可信代理校验、上传大小限制。
- 对象存储、OCR sidecar、LLM 网关都有明确的暴露面约束。

### 3.4 测试意识

- Go 测试代码约占 52%，536 个 `Test` 函数。
- 三端合计 836 个测试通过，Flutter analyze 无问题。
- `CODE_REVIEW_2026-10-28.md` 记录了上一轮 12 项 P1/P2 的修复和回归测试，说明团队有持续审查和补测试的习惯。

## 4. 主要问题

### 4.1 高优先：CI 没有真正验证关键链路

`go test ./...` 在 CI 中不启动 PostgreSQL、Redis、Kafka，依赖这些组件的 smoke test 全部通过 `t.Skip` 跳过。默认运行中有 241 个 skip 事件。

受影响最大的正是可靠性核心：

- `pkg/outbox`：默认覆盖率 0%。
- `pkg/syncguard`：默认覆盖率 0%。
- mistake / practice / review 的同步、worker、租约和冲突路径。

`ARCHITECTURE.md` 提到的 “Repository 层集成测试（testcontainers 真 Postgres）” 目前也没有落地。CI 的绿色结果只能说明单元测试通过，不能说明数据库事务、消息投递和故障恢复正确。

### 4.2 高优先：手工补回灌路径会丢事件

位置：`services/practice/internal/worker/grader.go:124-131`

`backfillManual` 中内层 `e, err :=` 遮蔽了外层 `err`：

```go
n, err := sqlcdb.New(tx).MarkManualBackfilled(ctx, row.ID)
if err == nil && n > 0 {
    e, err := eventbus.NewEvent(...) // 这里的 err 是内层新变量
    if err == nil {
        err = (outbox.Publisher{}).PublishTx(...) // 赋值给内层 err
    }
}
if err != nil { // 检查的仍是外层 err
    tx.Rollback(ctx)
    ...
}
```

结果是：`PublishTx` 失败后外层 `err` 仍为 nil，事务照常 commit；`MarkManualBackfilled` 已经置位，`practice.graded` 事件永久丢失，掌握度不会回灌。

建议：

- 避免变量遮蔽，或把发布逻辑抽成独立函数并显式返回错误。
- 增加“发布失败不提交事务”的回归测试。

### 4.3 中优先：缺少 lint 门禁

`golangci-lint run ./...` 共 72 个问题：

- 50 个 errcheck：多数是 `Close` / `Rollback` 等低风险项，但说明错误处理没有统一约束。
- 20 个 staticcheck：多数是风格建议，也包含有效逻辑问题。
- 1 个 ineffassign：即上面的 grader 事件丢失问题。
- 1 个 unused：测试代码中的未使用字段。

CI 目前只跑 `go vet`，覆盖不到 shadowing、ineffassign 和未检查错误。建议增加 `golangci-lint` 配置和 CI step，先修真实问题，再逐步扩大检查范围。

### 4.4 中优先：learning session 的 goal 没有真正 trim

位置：`services/mistake/internal/server/learning_sessions.go:316-339`

`validate` 使用值接收者：

```go
func (req learningSessionCommand) validate() error {
    ...
    goal := strings.TrimSpace(*req.Goal)
    req.Goal = &goal
}
```

赋值只修改了副本，调用方拿不到 trim 后的值；`switch_task` 最终会把未 trim 的字符串写入会话目标。影响不大，但属于明确的逻辑错误。

### 4.5 中优先：复杂度和超大文件偏高

非测试函数中，圈复杂度较高的包括：

- `notebookBackupManifest.validate`：131
- `notebookRestoreManifest`：111
- `contentSession.document`：91
- seed `Apply`：76
- seed `Validate`：71
- `learningTutor`：67

大文件包括：

- `services/mistake/internal/server/server.go`：1131 行
- `clients/flutter/lib/data/repository/app_repository.dart`：1779 行
- `clients/flutter/lib/data/api/api_client.dart`：1738 行
- `clients/flutter/lib/features/notebook/learning_page.dart`：1532 行
- `clients/android/shared/src/commonMain/kotlin/com/mathmistake/shared/ui/AppState.kt`：1360 行

这些文件承载了过多职责，功能继续叠加时容易出现回归和合并冲突。建议按用例拆分，把编排、校验、持久化和 UI 状态分开。

### 4.6 中优先：三端重复实现同步与本地存储

Flutter、Swift、Kotlin 各自实现同步引擎、本地数据库和 API 客户端。协议一致性目前主要靠文档和各自测试；只有复习算法有共享测试 JSON，同步协议没有共享契约测试。

建议：

- 为同步协议增加跨端共享的 fixture / 契约测试。
- 至少覆盖 push/pull、冲突重放、死信保留、重建和本地脏数据 overlay。

### 4.7 低优先：可观测性还可以补强

- 代码中有约 192 处 `log.Printf`，没有结构化日志。
- 没有 metrics；tracing 只有可选的 OTLP 导出。
- 服务没有统一的 `/healthz` 或 gRPC health 注册，K8s 探针只能依赖 TCP 或自行补充。
- 仓库中没有 `govulncheck` 等依赖漏洞扫描配置。

### 4.8 低优先：工作区还有未提交内容

当前工作区存在：

- `db/migrations/000049`–`000053` 五个迁移文件未提交。
- `db/migrations/README.md` 有修改未提交。
- `.agents/`、`.tasks/`、`skills-lock.json` 等未跟踪文件。

交付前需要确认哪些应纳入版本控制，避免迁移或配置遗漏。

## 5. 建议的修复顺序

1. **修 `grader.go` 的事件丢失问题**，补“发布失败不提交事务”的回归测试。
2. **把集成测试接进 CI**：启动 PostgreSQL / Redis / Kafka，应用迁移，设置 `SMOKE_DATABASE_URL` 等环境变量；优先覆盖 outbox、syncguard、mistake/practice/review 的关键路径。
3. **接入 `golangci-lint`**，先修 ineffassign / errcheck 中的真实问题，再逐步扩大检查。
4. **增加覆盖率门槛**：核心包不低于 70%，整体覆盖率不得下降。
5. **拆分高复杂度函数和 god file**，优先从 `notebook_backup.go`、`notebook_restore.go`、`learning_page.dart`、`AppState.kt` 开始。
6. **补充同步协议共享测试**，降低三端行为漂移风险。
7. **补健康检查、结构化日志和 metrics**，为生产部署和故障排查做准备。

## 6. 审查边界

- 本次没有启动 PostgreSQL / Redis / Kafka，因此数据库、消息队列和真实 worker 链路未做集成验证；相关结论基于代码、默认测试跳过情况和已有回归记录。
- 没有运行真实 OCR / LLM / 推送供应商，也没有做真机或生产环境验证。
- 覆盖率是默认单测口径，包含生成代码和命令入口；排除 sqlc 生成码后约 28.5%，仍明显低于领域层覆盖率。
- 客户端只实际重跑了 Flutter、Swift package 和 Kotlin shared JVM 测试，不等同于完整 App 打包、设备安装或端到端验收。
