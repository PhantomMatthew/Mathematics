# 严格代码审查报告

审查日期：2026-10-28  
审查对象：当前工作目录中的代码快照；该目录没有可用的 Git 元数据，因此本次是现状审查，不是某次提交或 PR 的差异审查。  
结论：**不建议在修复下述 P1 问题之前发布。** 现有测试通过，但离线同步、冲突恢复和异步任务存在数据丢失或流程中断风险。

## 1. 范围、方法与限制

重点检查 Go 服务端同步裁决、数据库查询及迁移、OCR 双通道回写、复习计划创建、异步任务恢复、导出筛选，以及 Flutter、Swift、Kotlin 的同步实现。结合 `ARCHITECTURE.md`、`SYNC_PROTOCOL.md` 和实际调用链判断，不把风格偏好当作功能缺陷。

这不是逐行穷尽整个仓库的审查，也不是专项渗透测试。生成代码和第三方构建产物不作为人工审查主体；原生界面、真实供应商调用、生产部署及所有平台打包未完整验证。没有可连接的 Docker daemon，且未设置 `SMOKE_DATABASE_URL`，因此不能把数据库、Kafka、Redis 集成测试的跳过当成通过。

证据分为两类：

- **运行复现**：通过真实生产函数或内存 SQLite 中的真实 Drift 实现验证；临时用例断言应有行为，失败即暴露当前缺陷。
- **静态确认**：已追踪相关读写和调用链；报告给出可复现时序，但本次未连接真实 PostgreSQL/Kafka 执行该场景。

P1 表示应优先修复的数据完整性或核心功能问题；P2 表示应安排修复的功能正确性问题。未将同一个问题在多个客户端的表现重复计数。

## 2. 问题总览

| 编号 | 级别 | 问题 | 验证方式 |
|---|---|---|---|
| CR-01 | P1 | 离线超过五分钟的合法变更被当成时钟异常拒绝 | 运行复现：2 个用例 |
| CR-02 | P1 | `sync_seq` 分配顺序不等于提交顺序，增量同步可永久漏记录 | 静态确认 |
| CR-03 | P1 | OCR 的延迟事件覆盖人工确认内容，并可能移除原图字段 | 静态确认 |
| CR-04 | P1 | 手动新建错题没有进入复习计划创建链路 | 静态确认 |
| CR-05 | P1 | 处理旧冲突时删除同实体后来新增的待上传编辑 | 运行复现：1 个用例 |
| CR-06 | P1 | 游标重建清空尚未上传成功的死信，正常更新也可能触发重建 | 运行复现清空行为；静态确认误判条件 |
| CR-07 | P1 | 冲突响应重试被改成 `duplicate`，客户端误认为变更已应用 | 静态确认 |
| CR-08 | P1 | 冲突返回的错题版本缺少知识点和标签，后续编辑可删除云端关联 | 静态确认 |
| CR-09 | P1 | OCR、导出任务认领后无租约回收，进程中断会永久卡住任务 | 静态确认 |
| CR-10 | P2 | 标签冲突未返回 `server_version`，正常冲突进入死信 | 静态确认 |
| CR-11 | P2 | Pull 无条件覆盖同步期间产生的本地编辑，并错误标记已同步 | 运行复现：1 个用例 |
| CR-12 | P2 | 导出先截取最近 500 条再筛选，遗漏符合条件的历史错题 | 静态确认 |

合计：**12 项，P1 9 项、P2 3 项。**

## 3. 详细发现

### CR-01：离线变更超过五分钟后无法正常上传

**位置**：`services/mistake/internal/syncx/adjudicate.go:24-35`；`services/mistake/internal/server/server.go:185-204`；`clients/flutter/lib/data/repository/app_repository.dart:842-858`。

**原因与影响**：裁决在判断服务端实体是否存在之前，先比较 `client_updated_at` 与当前服务端时间。差值超过五分钟就返回冲突。但该字段是编辑发生时间，不是发请求时间；正常离线排队也会产生这个差值。新建实体随后在冲突分支查询不存在的服务端版本，返回 `INTERNAL`；已有实体则被服务端版本覆盖，即使其间没有其他设备修改。

**复现**：设备时钟正确，离线新建或编辑错题，一小时后联网。直接调用真实 `Adjudicate`，分别使用“服务端不存在”和“服务端版本早于离线编辑”的输入，两个用例均返回 `VerdictConflict`，而不是 `VerdictApply`。

**建议**：区分时钟偏差与离线延迟，不能用 mutation 的年龄判断客户端时钟异常；结合 `base_seq` 判断是否真正发生并发修改。`SYNC_PROTOCOL.md` §6.2 当前也有同样的规则，应同步修订，并覆盖长时间离线的新建、编辑和删除。

### CR-02：增量游标可能跳过尚未提交的较小序号

**位置**：`db/migrations/000002_sync_and_seed_support.up.sql:10-13,28-39,56-84`；`services/mistake/internal/repo/queries/mistakes.sql:70-80`；`services/mistake/internal/server/server.go:407-484`。review、practice 同样使用 sequence 加大于游标的查询。

**原因与影响**：PostgreSQL 的 `nextval()` 不按事务提交顺序分配。不同事务可以先取得较小序号却更晚提交，而客户端直接把当前可见的最大序号保存为游标，导致迟提交记录永久落在游标之前。

**复现时序**：

1. 同一用户已有一条较老记录，保证不会被最小序号检查强制重建。
2. 事务 A 修改错题 X，取得序号 101，暂不提交。
3. 事务 B 修改另一个实体 Y，取得 102 并提交。
4. 客户端 Pull 看见 102，保存游标 102；随后 A 提交。
5. 后续查询 `sync_seq > 102`，永远不会再返回 X 的 101，除非 X 再被修改或客户端重建。

**建议**：采用提交有序的变更日志/CDC，或在取得序号之前对同用户、同同步域的所有写事务实施统一串行化，锁持续到提交。仅把 Pull 改为单个快照事务，不能解决跨事务提交顺序问题。补充两个并发事务与一个 Pull 的数据库集成测试。

### CR-03：OCR 双通道回写不具备业务幂等性

**位置**：`services/ocr/internal/worker/worker.go:40-47,129-157`；`services/mistake/internal/server/server.go:767-799`；`services/mistake/internal/server/consumer.go:56-89`；`services/mistake/internal/repo/queries/mistakes.sql:134-139`。

**原因与影响**：worker 先通过 RPC 写入识别结果，之后另发 `mistake.recognized`。RPC 自己也发布该主题的事件；不同事件使用不同 ID，消费者的 `event_id` 去重无法把它们识别为同一次识别。最终都调用 `ConfirmMistakeOcr`，整段替换 `content`，没有判断用户是否已确认或之后编辑过。

此外，worker 的事件只包含 `stem_text`、`stem_latex`，而 RPC 使用的识别内容包含原图。消费 worker 事件时，即使用户没有编辑，也会把 RPC 写入的图片字段移除。

**复现**：OCR RPC 完成后，让用户确认并修正答案、解析和知识点；再投递之前积压的识别事件。旧识别结果会覆盖修正后的内容，推荐知识点还可能重新出现。

**建议**：以稳定的 OCR task/result ID 在 RPC 和事件间共享业务幂等键，并给“识别结果写入”和“用户确认”明确状态边界；已确认或编辑后的记录不可被旧任务覆盖。两条通道应携带相同的完整识别结果。

### CR-04：手动录入的错题没有复习计划

**位置**：`clients/flutter/lib/data/repository/app_repository.dart:335-371`；`services/mistake/internal/server/server.go:233-250,719-726`；`services/ocr/internal/consumer/consumer.go:85-92`；`services/review/cmd/main.go:68-77`。

**原因与影响**：手动创建只入队 create mutation。服务端创建后仅发布 `mistake.created`；没有图片时 OCR 消费者不创建任务。review-svc 创建计划依赖的是 `mistake.confirmed`，而该事件只在 OCR 确认流程发布。正常手动创建路径没有调用确认或创建计划的补偿接口。

**复现**：在客户端手动录入一道包含题干和答案的错题，完成所有域的同步并等待一天。错题存在，但没有对应的 `review_plans`，不会进入到期复习队列。跨服务 `CreateMistake` 创建的变式错题也需要检查相同的生命周期缺口。

**建议**：将不需要 OCR 的有效录入视为已确认，在业务事务内发布幂等的确认事件；带图待识别流程仍保留人工确认边界。增加“手动创建→事件消费→计划→到期队列”的端到端测试。

### CR-05：旧冲突响应删除后续本地编辑

**位置**：`clients/flutter/lib/data/db/drift_local_store.dart:168-213`；`clients/flutter/lib/core/sync/sync_engine.dart:140-150`。Kotlin 同类实现见 `clients/android/shared/src/commonMain/kotlin/com/mathmistake/shared/db/SqlDelightLocalStore.kt:141-165`。

**原因与影响**：`applyConflict` 没有接收本次被裁决的 mutation ID，而是删除该实体的全部 mutations。网络等待期间用户可以继续编辑；这些尚未发送的新编辑也会被旧响应移出上传队列。

**复现结果**：真实 Drift/内存 SQLite 中，先读取仅含 `sent` 的上传批次，再加入同实体的 `new` 编辑，随后处理旧批次冲突。预期仍有 `new`；实际待上传队列为空。当前实现把最新本地实体保存为快照，故并非完全没有恢复副本，但需要用户手动找回，且快照只有七天有效期。

**建议**：以 mutation ID 或 enqueue order 为裁决边界，只确认/移除已发送的变更；对后来编辑进行保留和重新基线化，不可直接按实体清空整个队列。

### CR-06：重建同步域会删除未上传成功的数据

**位置**：`clients/flutter/lib/core/sync/sync_engine.dart:190-203`；`clients/flutter/lib/data/db/drift_local_store.dart:333-345`。相关服务端误判：`services/mistake/internal/server/server.go:394-403`；`services/mistake/internal/repo/queries/mistakes.sql:82-93`。

**原因与影响**：收到游标过期后，`clearScope` 同时删除实体、游标和该域的全部 mutations，包括 FAILED 死信。先执行 push 并不保证这些数据已上传：FAILED 不在 pending 队列中，无法从服务端全量重拉恢复；请求期间新增的 PENDING 也可能被删。

**复现结果**：先存入一个失败 mutation，确认死信列表长度为 1，再让真实 `SyncEngine.syncScope` 收到游标过期并重建。重建后死信列表长度变成 0，对应实体也被清除，没有为这次清理保存冲突快照。

**额外放大条件**：当前用“用户现存记录的最小 `sync_seq`”判断保留窗口。用户只有一条错题、游标为 10，该题正常更新到 11 后，`minSeq=11` 就会把游标 10 判为过期，即使没有清理过任何历史。review/practice 也有类似判断。

**建议**：把远端镜像与本地待上传/死信数据分开重建，保留并重放本地变更；过期依据应是实际清理日志形成的 low-watermark，而不是当前实体最小序号。补测正常更新不触发过期，以及重建期间的新增和失败变更不会丢失。

### CR-07：冲突重试被错误确认成已应用

**位置**：`services/mistake/internal/server/server.go:127-134,153-163`；`clients/flutter/lib/core/sync/sync_engine.dart:121-150`；`clients/ios/Sources/ExercitareClientCore/Sync/SyncEngine.swift:108-145`。

**原因与影响**：服务端会持久化冲突结果，但重试读取后无条件把状态改为 `duplicate`。客户端把 duplicate 与 applied 等同处理，不再执行冲突快照和服务端版本替换。变更实际上没有应用，却从本地上传队列删除。

**复现**：制造一次真实冲突，服务端提交结果后丢弃 HTTP 响应；客户端用同一 mutation ID 重试。第一次结果为 conflict，第二次变成 duplicate。客户端把未应用的编辑标成 SYNCED，之后 Pull 覆盖时也没有走冲突快照流程。

**建议**：幂等重试必须保留原始裁决语义；只对原本成功应用的 mutation 使用成功重复确认，冲突应继续返回 conflict 和首次服务端版本。测试应覆盖“冲突结果已提交、响应丢失”的重试，而不只是成功请求重试。

### CR-08：冲突的服务端版本不是完整实体

**位置**：`services/mistake/internal/server/server.go:191-204,940-969`；正常 Pull 的关联回填见同文件 `462-490`；关联替换见 `services/mistake/internal/repo/queries/mistakes.sql:95-131`。

**原因与影响**：构造冲突版本时调用 `mistakeToProto(full, nil, nil)`，遗漏 `kp_ids` 和 `tag_ids`。客户端按协议把它视为完整权威版本覆盖本地，得到空关联。之后的全量实体编辑上传会把云端原有知识点和标签清空。

**复现**：先同步一条有知识点和标签的错题，使游标已经包含当前服务端版本；再提交一条触发冲突的编辑。冲突覆盖后本地关联消失，因为服务端序号没有变化，后续增量 Pull 不会必然补回。此时再编辑题干，空关联会写回云端。

**建议**：在同一裁决事务内读取关联，复用正常下行的完整实体构造逻辑；补测冲突响应与同版本 Pull payload 的知识点、标签一致，且冲突后编辑不能删除未操作的关联。

### CR-09：认领后的 OCR 和导出任务无法从进程中断恢复

**位置**：`services/ocr/internal/repo/queries/ocr.sql:3-17`；`services/ocr/internal/worker/worker.go:90-106`；`services/export/internal/repo/queries/export.sql:8-19`；`services/export/internal/worker/worker.go:84-101`。

**原因与影响**：认领在独立数据库操作中把任务改成 PROCESSING/RENDERING，然后才执行外部调用、渲染和存储。进程被杀、部署重启或请求上下文取消后，后续错误收尾不一定执行成功；轮询只取 PENDING，没有处理超时执行中任务的租约回收路径。

**复现**：认领后、写终态前结束 worker 进程，再重启。原任务一直保持执行中，新进程不会再取到；客户端只能持续轮询或超时。`SKIP LOCKED` 只处理认领瞬间的并发互斥，不保证崩溃恢复。

**建议**：添加认领时间、租约与受控回收机制，必要时使用 claim token 避免旧 worker 回写覆盖新执行；外部副作用和结果落库应支持重试。增加“认领→中断→重启→最终完成或失败”的集成测试。

### CR-10：标签冲突缺少服务端版本

**位置**：`services/mistake/internal/server/server.go:328-334`；`clients/flutter/lib/core/sync/sync_engine.dart:126-138`；`clients/ios/Sources/ExercitareClientCore/Sync/SyncEngine.swift:123-134`。

**原因与影响**：标签的冲突分支只返回 ID 和序号，没有 `ServerVersion`。Flutter 和 Swift 无法执行协议要求的“保存本地快照→覆盖服务端版本”，只能把正常并发冲突标记为失败。Flutter 中失败原因会是 `CONFLICT_WITHOUT_SERVER_VERSION`。

**复现**：两台设备修改同一自定义标签，让服务端版本胜出；另一台设备收到冲突后进入死信，而不是正常收敛。若再重试，还会受到 CR-07 的错误 duplicate 语义影响。

**建议**：返回完整标签权威版本，并明确已删除标签的冲突表示；覆盖跨设备重命名和删除冲突。不要依赖一次未来 Pull 来代替当前裁决需要的完整版本。

### CR-11：Pull 覆盖在途请求期间的本地编辑

**位置**：`clients/flutter/lib/data/db/drift_local_store.dart:218-265`；`clients/flutter/lib/data/repository/app_repository.dart:842-858`。Kotlin 同类实现见 `clients/android/shared/src/commonMain/kotlin/com/mathmistake/shared/db/SqlDelightLocalStore.kt:169-187`。

**原因与影响**：应用 Pull 时不检查实体是否还有本地 PENDING/FAILED mutation，直接覆盖 payload 并标记 SYNCED。本地编辑入口也没有与整个同步网络周期互斥，因此“先 push 再 pull”不能排除中间出现新编辑。

**复现结果**：真实 Drift 实现中，先加入本地 `new user edit`，再应用较旧的服务端 Pull 版本。实体被标为 SYNCED，题干变成服务端旧值，但待上传 mutation 仍存在，造成界面内容与队列内容不一致。

**影响边界**：该路径本身没有删除 pending mutation，因此不能单凭此例声称永久丢失上传数据；但会回滚用户可见内容并误报同步状态，在此期间再次编辑可基于旧内容产生覆盖。

**建议**：保留本地脏数据的 overlay，独立更新远端基线；不能用较早请求的响应直接替换后来产生的编辑。补充带请求屏障的“Pull 等待中编辑/删除”测试。

### CR-12：导出在筛选前截断数据

**位置**：`services/export/internal/worker/worker.go:30-31,123-130`；`services/export/internal/clients/mistake.go:43-71`。

**原因与影响**：worker 仅按学科拉取最近 500 条，然后本地筛选知识点、掌握度和日期。这个上限施加在候选集而不是匹配结果集，导致符合条件但排序较老的错题根本没有被扫描。

**复现**：同一学科有 501 条错题，只有最旧的一条符合所选日期或知识点。导出会生成空内容并标记 DONE，即使匹配题数只有 1，远低于导出上限。

**建议**：把全部筛选下推到查询端，或继续分页到收集足够匹配项/数据耗尽后再截断；如有扫描限制，必须明确告知用户结果不完整，不能静默当成完整导出。测试应覆盖匹配项全部位于第 500 条之后的情况。

## 4. 实际验证结果

| 检查 | 结果与解释 |
|---|---|
| `go test -count=1 -json ./...` | 通过；测试事件统计为 350 个 pass、87 个 skip，无 fail。pass 数包含子测试事件，不表示 350 个独立顶层用例。集成场景未因此得到验证。 |
| `go vet ./...` | 通过。 |
| `go test -race ./pkg/... ./services/gateway/internal/server/... ./services/practice/internal/pipeline/...` | 通过；这是选定包的 race 检查，不是所有服务和数据库事务的并发正确性证明。 |
| `gofmt -l pkg services cmd` | 输出 `pkg/grpcx/dial_test.go`、`services/review/internal/server/server.go`；本次没有自动修改格式。作为检查结果记录，不列为功能缺陷。 |
| `cd clients/flutter && flutter analyze` | 通过，无 analyzer 问题。 |
| `cd clients/flutter && flutter test --reporter compact` | 现有 139 个测试全部通过。 |
| `cd clients/ios && swift test --skip-update` | 125 个测试通过；有 `--skip-update` 已弃用提示。只验证 Swift package，不等于完整 iOS/macOS App 验证。 |
| `cd clients/android && ./gradlew :shared:jvmTest --rerun --offline --console=plain` | 实际重跑成功；JUnit XML 共 31 个 suite、148 个测试，失败/错误/跳过均为 0。构建提示部分旧 JDK 自动探测无效及 Gradle 弃用项，不影响本次测试完成。 |
| 针对性 Go 复现用例 | 2 个均按预期暴露缺陷：合法离线 create/update 返回 conflict，见 CR-01。 |
| 针对性 Flutter/SQLite 复现用例 | 3 个均按预期暴露缺陷：后续 mutation 被清空、死信被清空、脏实体被标为 SYNCED，分别对应 CR-05、CR-06、CR-11。 |

五个临时复现用例均未改动业务实现，执行后已从项目源码目录移出，保存于本次会话的 `files/adjudicate_review_probe_test.go` 和 `files/review_probes_test.dart`，不加入现有测试套件。其失败是缺陷证据，不应误记为已有测试基线失败。

数据库/MQ 场景目前的结论基于明确的代码与事务时序证据；修复后仍应在隔离测试环境补做真实集成验证。本次没有启动或修改共享中间件。

## 5. 修复顺序建议

先处理 CR-01、CR-02、CR-03 和 CR-05～CR-08，保障离线数据能上传、不会被漏同步或错误覆盖；随后修复 CR-04、CR-09 的生命周期与恢复缺口，再修复 P2 问题。

验收应覆盖长时间离线、同用户并发提交、冲突响应丢失、同步中继续编辑、带死信的全量重建、OCR 延迟事件，以及 worker 重启等故障路径，不能只以现有单元测试全绿作为发布依据。

初始审查阶段仅新增本报告，未修改业务代码；后续按要求实施的修复及验收见下一节。

## 6. 修复与验收记录（2026-10-28）

以上发现及行号保留为**修复前审查证据**，不代表当前实现。12 项均已修改代码，并增加针对性回归测试；未创建 Git 提交。

| 编号 | 已实施修复 |
|---|---|
| CR-01 | 只将超前 5 分钟的时间视为异常；允许长时间离线创建，正数 base_seq 未变时接受离线更新/删除。新实体或错题墓碑的异常未来时间返回校验错误，不再加载不存在的活动实体。 |
| CR-02 | 三个同步域改为共享锁保护序号分配、排他锁保护 Pull，锁等待后使用 READ COMMITTED 快照。真实 PostgreSQL 回归覆盖低序号未提交、高序号已提交，以及低序号事务最终提交/回滚两种情况。 |
| CR-03 | OCR RPC 与事件共享稳定结果 ID；outbox 对该 ID 幂等。载荷包含原图，落库保留全部原始图片；条件更新保证识别结果仅应用一次，人工内容编辑/确认后不再覆盖或恢复被拒知识点。仅修改关联时仍允许 OCR 完成。 |
| CR-04 | 无图片的同步创建及跨服务 CreateMistake 在事务内发送 mistake.confirmed；跨服务创建与知识点关联原子提交。覆盖重复创建只发一次事件、关联失败不遗留半成品。 |
| CR-05 | Flutter、Swift、Kotlin 仅确认响应对应的 mutation_id，保留并重设后续 mutation 的基线，不再清空整个实体队列；保留后续编辑及删除 overlay。 |
| CR-06 | 服务端改读显式 sync_retention 边界，默认 0，不再把当前行最小序号误当清理边界。三端新增保留式重建，保留 PENDING/FAILED mutation、脏实体/tombstone 及快照，与登出清场分离。 |
| CR-07 | 幂等重放仅把原 applied 改为 duplicate；原 conflict 保持冲突状态及首次完整版本。 |
| CR-08 | 错题冲突版本补齐当前知识点、标签关联，并验证冲突重放内容一致。 |
| CR-09 | OCR/export 增加 10 分钟租约与 claim_token；9 分钟工作上下文、过期回收及带 token 的状态写入防止任务永久搁置或旧 worker 覆盖新状态。OCR 回收计入重试预算，导出按 claim 隔离产物路径。 |
| CR-10 | 标签冲突返回完整标签行，覆盖名称、类型及服务端版本信息。 |
| CR-11 | 三端 Pull 保留脏数据和本地删除；较早请求的确认不能把仍有后续 mutation 的实体标为 SYNCED。增加真实 SQLite 与请求在途编辑/删除回归。 |
| CR-12 | 导出先扫描候选、筛选，再限制匹配结果最多 500 题；回归覆盖唯一匹配项位于第 501 条及原输出上限。 |

### 修复后验证

| 检查 | 结果与范围 |
|---|---|
| `sqlc generate`、mistake protobuf 生成 | 成功；新增内部 RPC 可选 result_id，保留向后兼容。 |
| `go build ./...`、`go vet ./...` | 全部通过。 |
| `go test -count=1 -json ./...` | 355 个 pass、95 个 skip 事件，无 fail；未设置外部集成环境的用例仍跳过。 |
| 隔离 PostgreSQL 上的 8 个相关包 | 87 个 pass、1 个 skip 事件，无 fail；覆盖同步屏障、冲突重放与关联、离线写入、清理边界、OCR 迟到结果、创建原子性、租约回收与 fencing。唯一跳过项是 Kafka relay 集成测试。 |
| 真实数据库 `-race` | syncguard、mistake server、OCR worker、export worker 全部通过；其他已修改纯逻辑包的 race 检查也通过。 |
| 迁移 000019 down/up 往返 | 通过；元数据回填不改变既有实体的 sync_seq / updated_at，避免制造无意义冲突。 |
| 已编辑 Go 文件的 `gofmt -l` | 无输出。 |
| Flutter | analyze 通过，155 个测试通过。 |
| Swift package | 131 个测试通过。 |
| Kotlin shared JVM | 160 个测试通过。 |

测试事件数包含子测试，不是独立顶层用例数。详细 Go 日志保留于会话产物 `backend-fixed-tests.jsonl`、`database-fixed-tests.jsonl`。

### 部署要求与验证边界

- **先应用 `000019_review_integrity.up.sql`，再部署服务**。新版本依赖新增列、分配函数和 retention 表；回滚服务后方可降级 schema。迁移对既有 DONE OCR 数据保护性回填，不自动修复历史遗漏的复习计划。
- PostgreSQL 测试使用临时隔离的 17.5 实例，未修改共享中间件。因缺少 pgvector，测试库仅在旧初始 schema 中省略该扩展/向量索引，并以 text 占位 embedding；本次新增迁移按原 SQL 验证。**未验证向量检索、Kafka 端到端或真实 OCR/推送供应商**。
- Pull 屏障会在单次读取期间阻止该域新的序号分配，并串行化同域 Pull；写事务之间仍可并行。大规模部署需关注该锁等待时延。当前导出为正确筛选会扫描完整学科候选集，仍有大数据量下的内存/耗时成本。
- 三端验证范围为 Flutter 分析/测试、Swift package、Kotlin shared JVM，不等于全部原生 App 打包或设备端端到端验收。临时数据库在验收后停止。
