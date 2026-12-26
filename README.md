# 错题整理 App（Exercitare / Mathematics）

面向 K12（小学、初中、高中）学生的错题整理工具。核心价值链：**录入（拍照/OCR）→ 归类（学科/知识点/错因）→ 复习（间隔重复）→ 举一反三（LLM 变式题）→ 诊断（知识体系 + 薄弱分析）**。

Go 1.27 monorepo 后端（微服务：gRPC + PostgreSQL + Redis + Kafka + Nacos）+ 原生客户端（iOS/macOS Swift、Android/桌面 Compose Multiplatform）+ 并行 Flutter 跨平台客户端（iOS/Android/macOS/Windows）。各客户端经 REST 边缘网关（services/gateway，9080）访问后端；APISIX 为生产前置。架构基准见 `docs/ARCHITECTURE.md`，所有实现决策应与其对齐。

## 文档索引

| 文档 | 内容 |
|---|---|
| [文档总览](docs/README.md) | 架构、协议、规划、评审、功能和发布文档统一索引 |
| [跨端教材导入](docs/TEXTBOOK_IMPORT.md) | Apple、Flutter、Kotlin 的教材导入、OCR、存储和验证边界 |
| [ARCHITECTURE.md](docs/ARCHITECTURE.md) | 架构设计 v1.1：微服务划分、数据归属、复习引擎、LLM 网关、同步原则 |
| [K12_LEARNING_ASSISTANT_PLAN.md](docs/K12_LEARNING_ASSISTANT_PLAN.md) | 全面学习辅助规划：站内学习行为分析、典型用户与授权边界；规划不代表功能已实现 |
| [K12_PENDING_TASKS.md](docs/K12_PENDING_TASKS.md) | 最新未完成任务：优先级、依赖、完成标准及外部验收边界 |
| [SYNC_PROTOCOL.md](docs/SYNC_PROTOCOL.md) | 离线优先同步协议 v1.0：push/pull 报文、sync_seq 游标、冲突裁决 |
| [SEED_FORMAT.md](docs/SEED_FORMAT.md) | 知识点种子数据格式规范（knowledge-svc 冷启动内容） |
| [openapi.yaml](openapi.yaml) | 客户端 REST 契约 v0.1（由 services/gateway 实现，转译到后端 gRPC） |
| [review_algorithm_test_cases.json](review_algorithm_test_cases.json) | 复习算法（SM-2 简化版）跨端共享测试用例 |

## K12 覆盖与内容状态

教材选择支持小学（1–6）、初中（7–9）、高中（10–12），可跨学段学习，原有错题关联不变。课程框架包括小学语数英/科学/道德与法治、高中九门主要学科、初中生物/历史/地理/道德与法治，以及三个学段的音乐、美术、体育与健康、信息科技、劳动、综合实践和高中通用技术；详见 `docs/ARCHITECTURE.md` §10.7。

`*-framework` 是**待教师审核的原创课程框架草稿**，不是完整的出版社教材版本，也不代表已完成全部 K12 课程与题型评测。新增脉络边未经审核不展示。现有 `junior-rjb`、`junior-bsd` 保留，不重置教材选择或历史错题。

```bash
go run ./cmd/seedctl validate ./seed
go run ./cmd/seedctl coverage ./seed  # 按 coverage.yaml 输出课程/年级覆盖 JSON
# 配置 DATABASE_URL 后导入；保留现有数据，不使用 --prune
go run ./cmd/seedctl apply ./seed --create-subject
```

三端教材页可按学段与适用年级筛选，并显示版本、课程范围与审核状态；REST 的 `/knowledge/curricula` 和 `/knowledge/tree` 支持 `stage=primary|junior|senior`，不传时保持旧行为。先应用迁移 `000033`，再部署新版服务及导入种子。教材 `metadata` 通过 REST、RPC 和 catalog 全量/增量同步下发。

覆盖声明包含 43 个课程版本（保留 6 个原初中版本，新增 37 个框架），核验每门课程的适用年级和概念数量下限。小学英语/信息科技草稿从三年级起；初中生物/地理九年级内容为复习拓展，不代表全国统一开课安排。覆盖达标不等于出版社逐章对齐、教师审核或全题型/实际技能评测完成；体育、艺术、劳动等只辅助概念学习与过程反思，不自动认定实际表现。站内分析、周期报告、必要资料事件与主动会话已实现并完成自动化回归，不纳入电脑观察、跨应用或屏幕采集；真机、专家和真实运营验收仍单列。

### 恢复、辅导、语音与过程评估

- **可信恢复**：本人验证当前密码后生成 8 个随机恢复码，仅显示一次且只存摘要；成功找回撤销全部旧码、刷新会话及旧访问凭据。网关受保护请求在线检查原始会话，检查失败时不继续访问。没有保存恢复码时不提供身份核验绕过；后端服务须保持内部网络隔离，已在恢复前获准的在途请求不能追溯取消。
- **多轮辅导**：本人选择仍获准的错题、作答、试卷题目或已发布讲义片段，先查看精确发送内容，再明确同意模型处理；引导、引用、不确定性、纠正、删除及模型／MOCK 来源可见。默认不揭晓答案，不执行授权或计划决定；每个会话最多 20 轮，最多 100 个记录，90 天保留。使用配置的真实模型仍需独立审查外部数据处理条件，MOCK 只供开发联调。
- **知识点助记**：三端知识点详情支持已审核助记、个人 AI 草稿、逐句释义和主动回忆，并可进入知识点应用练习。生成使用独立路由、预览授权和公式锚点校验；草稿经独立审核后发布。可选回忆分析使用独立同意，不上传学生答案正文，自报结果不改变掌握度。实施范围见 [知识点助记实施设计](docs/MNEMONIC_LEARNING_AID_PLAN.md)。
- **过程判卷试点**：复用本人已有 OCR 原始结果，未有可信结果时明确要求人工转写；本人先确认转写和自定评分依据，再获取暂定步骤得分。人工决定单独记录，不认证掌握或专家准确率；口语、实验与实践拒绝自动评分，仅保留证据化人工清单。专家、合法样本与专业评分校准仍未完成。
- **主动朗读**：三端提供主动朗读、停止、语速与文字替代；不申请麦克风或后台录音。账号／环境切换与后台停止朗读；没有可用系统引擎、Flutter Linux 或受限桌面环境时明确退回文字，不冒充已播放。
- **人工争议流程**：参与者提交真实争议后的案件、补充信息及申诉；`FAMILY_CASE_OPERATOR_IDS` 明确配置的人员可受理、请求补充并裁决，默认没有处理人员。只记录最小说明和外部编号，365 天保留、有界审计；裁决不认证法定监护身份，也不恢复共享，仍需学习者新授权。仅配置账号不代表真实法律渠道或运营人员已经落实。

本批软件按“先实现、后统一测试、最后实机验收”的顺序交付。完整状态与尚需真实设备、人员、合法内容和长期效果证据的工作见 [K12_PENDING_TASKS.md](docs/K12_PENDING_TASKS.md)。

## 快速开始

### 错题学习工作台

在原有离线错题、复习、练习和导出之外，新增在线学习工作台：

- 整页图片旋转、手动纠偏、留白分题建议与多区域确认；每题保留裁剪图和原图。留白分割不是语义识题，识别结果仍需检查。
- 错题档案记录学期、章节、来源、题号、答案、订正、笔记及确认后的结构化错因；原始快照与每次重做/订正分开保留。
- 手动/智能专题题本、同题候选与显式合并、分层提示、考前时间预算计划、复发情况报告和回收站恢复。
- JSON 备份包含题目、关系、学习记录及嵌入图片字节和 SHA-256 校验；恢复前检查格式、所有权、引用和图片完整性。外部图片须先导入本人存储，不能将仅含链接的文件冒充完整备份。

先应用新增迁移 `000034`、`000036`，再部署服务。新工作台数据通过已鉴权在线接口持久化，不冒充已接入旧的离线变更队列；原有离线功能保留。任务完成、订正和自报答对均不直接认证掌握度。历史题目的“原始快照”从迁移时或首次留档时开始，无法还原此前未保存的版本。完整备份上限：48 MiB 文件、3 MiB 元数据、20,000 条数据行、24 MiB 图片总量、512 个图片引用，超限明确失败而非截断。

### 优先补齐的学习功能

继续应用迁移 `000037`、`000038`。`/learning/papers` 保存完整作业或试卷：共用材料、原卷位置、正确题、漏题与逐题分值不再只依赖错题档案；得分未录全时不冒充完整成绩。`/learning/works` 保存不可覆写的分步骤作答，将猜对、不确定、不会、耗时和信心与得分分开，保留反馈及复核记录。自评和导入的外部反馈不冒充已认证的教师批改。

`/learning/checks` 提供迁移与延迟自测，必要时通过现有变式生成管线请求新题；生成中、失败和配额限制明确展示。未到期不提供题面，未提交或主动揭晓不提供答案；客观比较、自评、待复核和有提示的作答分开计数。新颖性只针对系统已知记录，不是防作弊承诺；交叉模型验证不等于教师审核，检查结果不自动晋升掌握度。

`/mistakes/{id}/remediation` 将已确认知识点、已审核先修关系、已有概念说明与个人补学材料串联到原题和自测。缺少课程内容时明确提示，不将框架草稿编造成完整讲义。个人材料支持讲解、例题、短练习及显式展开答案；标记学完不等于学会。服务端备份包含新增的试卷、作答、自测和材料；本地草稿／待提交队列不属于服务端备份。

三端学习工作台支持持久草稿、恢复编辑和待提交队列；账号与 API 环境隔离，失败或版本冲突保留原稿，不静默覆盖。重试沿用原请求 ID 与内容；图片二进制上传仍需在线，不承诺所有功能离线可用。

### 家庭与家长工作台

应用迁移 `000039` 后，可在三端设置中进入家庭工作台。家长通过监护声明启用家庭资料，管理多个孩子；已有账号的学习者先预览邀请码，再主动选择共享范围。可分别授权学习摘要、协助录题、安排计划；学习者可调整权限或解除关系，家长不能自行扩大已有账号的授权。

低年级可创建不需要手机号的独立受管理学习档案。原创建者可以生成 15 分钟、一次使用的交接码；学习者主动确认、设置私有用户名和密码并选择共享范围后，以原档案 UUID 独立登录，学习历史不搬移。接管后家长不能重新发码、重置孩子密码或扩大授权。密码以 Argon2id 保存，认证失败有冷却，沿用既有令牌刷新轮换；找回仅使用本人提前保存的一次性恢复码，没有家长重置后门。交接响应丢失时使用已设置的凭据登录，不回放已消费交接码的令牌。

家长可手工代录，或从自己的已有错题复制题目与图片；图片实际复制到孩子名下，不复制家长原有作答、个人笔记、掌握状态或历史作答。代录统一标注 `PARENT_ASSISTED`，操作留有审计；不能替孩子完成任务或认证掌握。关系参与方可报告争议，立即停止共享并阻止家长自行恢复；这不冒充人工争议裁决或法定监护身份核验。

三端家庭页支持拍照／选图、裁剪／OCR、检查后发给选中的孩子；沿用家长本人暂存、再安全复制到孩子名下的流程。表单草稿和待确认请求 ID 按账号、环境和孩子持久保存，重启可恢复；密码和邀请码不进草稿，权限操作不离线排队。陪伴作答记录实际操作者与协助情况，始终不是孩子独立完成的证据。

家庭接口只在线执行，不使用离线权限变更队列；每次委托操作重新检查关系及范围。解绑阻止后续请求，但已授权、正在跨服务执行的请求可能完成。邀请码有效期 24 小时、一次使用，明文不写入数据库。声明或双方确认不是法律意义的监护身份核验；不开放孩子登录凭证、原始屏幕、聊天、浏览历史、教师或组织权限。当前摘要为已有统计与自报学习报告，不冒充新增的客观掌握认证。

新增范围 `read_progress`、`read_feedback`、`companion_work` 与原有三个范围分别授权；独立账号的原授权不会自动扩大。部署新版前继续应用迁移 `000040`、`000041`、`000042`。

### 每日任务、协商计划与教师反馈

学习工作台汇总实际待复习、计划和班级任务，按可用分钟筛选并链接到真实操作入口；进度与薄弱点诊断保留来源、统计范围和证据不足提示，不把自报正确率包装为客观能力认证。界面按年级提供适龄提示，但不以年龄替代学习者的选择。

家长可以提出新计划或现有计划的调整，学习者明确接受或拒绝；调整保留既有完成历史，同一请求重试不重复建计划。已获授权的家长可分别查看进度、诊断和教师反馈摘要，不因此得到全部原始作答。

学习者可以把选定的作答分享给实际班级中的教师，教师经身份及班级关系校验后查看并反馈；学习者可撤销后续访问。教师身份来自既有班级权限，不冒充法定资质认证。备份包含协商与反馈记录，但恢复的协作记录标记为 `backup_unverified`，只作历史审计，不恢复实时共享授权或自动接受计划。

### 课程内容审核与质量缺口

`/knowledge/content` 提供有来源和权利声明的讲义贡献、独立审核、发布、版本历史、回滚、下架与纠错处理。作者不能自行批准或发布自己的讲义；修改不会覆盖已发布版本，未经审核的新草稿不会暴露给其他学习者。已发布讲义接入错题补学入口，和个人笔记分开展示。仅引用来源时使用 `reference_only`，不接受复制的讲义正文；来源链接仅作记录，不自动抓取。

部署者通过 `KNOWLEDGE_CONTENT_REVIEWER_IDS` 配置获准审核的活跃账号 UUID（逗号分隔，缺省无人有权审核）。该权限不是教师资质或版权自动认证，仍需实际审核人检查。`/knowledge/coverage` 按课程、学段、年级呈现真实概念数、已发布讲义数和缺口；发布个别讲义不会把整套课程框架改成“已审核”，也不代表全部 K12 教材或题型已经完成。

作者注销会停止其讲义公开，恢复账号不自动重新发布；硬清理删除其贡献和关联记录。讲义及审核历史使用独立在线接口，不属于个人错题备份或 catalog 增量同步。

### K12 竞赛与授权题库

首期竞赛覆盖数学、物理、化学、生物、信息学。`/competition/tracks` 提供轨道与加入，`/competition/tags` 提供受控赛事／专题词表；`COMPETITION_ENABLED_STAGES` 为空时全部关闭，可配置 `primary,junior,senior` 的子集。devstack 为联调默认开放三学段，生产不要照搬。种子轨道是待审核框架，不是官方考纲；标签中的主办方名称不表示合作或题目授权。

`/knowledge/content?kind=problem|paper` 复用贡献与独立审核流程，支持运营导入、教练投稿和学生自录题投稿。`contentctl validate <dir>` 校验 `bundle.yaml`，`contentctl import <dir> --author <uuid> [--update]` 导入为待审修订；更新会追加新修订，不原地改写已发布版本。普通学习者默认只看到题干，须显式使用 `reveal=true` 展开答案与解析；图片经内容授权接口读取。标签提议须随审核接受、合并或拒绝，审核资格按内容类型、学科、轨道和学段限定。部署前应用迁移 `000049`–`000053`。

BANK 练习可选择 1–30 道已发布题目或固定修订的整卷，小问按分值加权，支持选择、数值、表达式、简答、证明和程序输出，以及代码块与评分细则。教师可布置整卷作业，但只有作业开启人工评分且学生单独分享作答后，才能读取具体 `attempt_id` 并评分；学生可随时撤回。答错转错题保存题库修订和赛事出处。首期不含理化生实验，信息学不执行或评测代码，不把文字作答当作真实编程能力认证。

Flutter、iOS、Android/KMP 均已接入轨道、题库、投稿审核、BANK 练习与作业授权。真实授权题库、专业内容审核、质量试点和三端真机验收仍是独立外部工作，不能由页面或自动化流程通过替代。

### 可选站内分析与周期报告

本轮按待办 S01 → S02 → S05 → S06 实施，部署前应用迁移 `000043`、`000044`。三端学习工作台提供本人分析入口，优先使用现有作答、订正、陪伴来源、复习和独立自测，不增加点击埋点、会话计时或电脑观察。分析默认关闭；本人在线开启后可查看订正后复发、辅助后再测等证据与行动建议，拒绝或纠正建议不会修改原作答或掌握状态。已有每日任务、进度及诊断不要求开启额外分析。

`/learning/analytics/preferences` 使用乐观版本控制，`/learning/analytics` 返回有来源、辅助情况与不确定性的摘要，不返回题面、答案全文或图片。家庭绑定、`read_progress` 与教师共享不会获得新分析的访问权。关闭分析或调用 `DELETE /learning/analytics/data` 会停止订阅并清理派生数据，不删除核心错题、作答、复习或必要审计；账号恢复不会自动重新开启。

`/learning/reports/subscription` 分别选择周报、月报和 IANA 时区；按已结束的自然周／自然月生成报告，月报不是固定 30 天。mistake-svc 周期工作器默认每五分钟检查，`LEARNING_REPORT_INTERVAL` 可调整；订阅不补发历史洪流。通知是报告列表中实际送达的本人站内提醒，不代表系统推送服务；遵守现有 `review` 类别偏好与免打扰，每人 24 小时最多一条，其余延后，不向家长自动推送原始操作轨迹。

分析最多读取 200 个来源并返回 30 条建议，覆盖范围与截断显式展示，不把样本当作全量能力统计。报告按自然周期读取并重新验证当前来源，删除或失效的来源不继续出现在旧报告中，因此不保证重现删除前的历史统计，也不编造进步幅度。派生报告和建议反馈保留不超过 90 天，本人可通过报告列表、详情及建议反馈分页显式导出；它们不属于原错题备份或 catalog 同步。分析不生成基于停留时长或专注度的休息／切换推断；主动提醒使用下述独立业务计时。

本轮只新增必要的 `material.opened` 打开声明，旧版分析开启不会自动授权。本人阅读新用途并明确同意 `material-open-v1` 后才采集，真实登录设备、资料所有权和同意修订号必须匹配；不证明读完、专注或掌握。每批最多 20 条、每人最多 1000 条、保留不超过 90 天；客户端待传最多 100 条且 24 小时过期。关闭、清理或撤回新用途时删除事件与待传队列，重新开启分析不会自动恢复事件授权。已在全部软件实现后统一回归，实际设备行为留待真机验收。

### 主动学习会话与休息提醒

学习会话是本人明确请求的业务计时，不要求开启额外分析，也不会把计时自动用于学习画像。本人可设置目标、学习／休息分钟数及提醒开关，主动开始、暂停、继续、休息、延后、跳过、切换任务或结束；默认界面建议为学习 25 分钟、休息 5 分钟，可自行调整。休息结束只提示继续；切换任务保留累计确认时长、重置提醒周期并暂停，均需本人主动继续。

会话通过 `/learning/sessions/**` 在线管理，不进入离线自动队列。前台工作心跳建议每 15 秒一次、租约 45 秒，只累计连续确认的有界时段；后台尽力暂停并停止心跳，崩溃、离线或超时保守暂停，不补造缺失时间。重新前台或重启后必须本人决定继续，跨设备接管同样需要明确操作；每人至多一个可继续会话。

提醒仅在本系统内展示，受会话开关、现有 `review` 通知偏好、免打扰与频率限制控制，同一到期 ID 不重复弹出；不申请系统推送或监控权限，不检测其他应用或专注度。时长是会话计时估计，不等于有效学习或掌握度。计时数据与额外分析数据独立清理，采用 7 天保留／清理策略及有界幂等墓碑，不加入旧错题备份或同步实体；账号恢复不会自动重启会话。

### 0. 一键全栈联调（推荐）

```bash
make devstack-up    # 中间件容器 + mistakes_dev 库迁移/种子 + 编译起全部服务（gateway :9080，LLM 走 mock，无需 API key）
make devstack-e2e   # 端到端步骤 1-28：含学习链路、K12、家庭、报告、会话、必要事件、辅导评估、恢复、案件与竞赛
make devstack-e2e-extra  # 仅跑扩展步骤 9-28（随机手机号新用户，可重复运行）
make devstack-down  # 停止全部服务
```

> devstack 为让 e2e 可测放宽了 org 防差分（`ORG_MIN_COHORT=1`、`ORG_STATS_MIN_TENURE_DAYS=0`）与网关认证档限流（`GATEWAY_RATE_LIMIT_AUTH_*`），仅限本地，生产保持默认。

内容发布的正向测试需要在启动服务前，将 `DEVSTACK_CONTENT_REVIEWER_ID` 和 `KNOWLEDGE_CONTENT_REVIEWER_IDS` 设为同一个专用测试账号 UUID；未配置时脚本会明确跳过审核发布分支，不代表该分支验证通过。

人工案件的正向受理／补充／裁决／申诉测试还需将 `FAMILY_CASE_OPERATOR_IDS` 配置为上述同一个专用测试账号 UUID；未配置时仍验证恢复与参与者隔离，但不代表人工处理分支通过。该配置仅用于合成测试流程，不代表真实法定身份核验或运营人员已经就绪。

周期报告端到端测试使用本人订阅及专用测试记录，通过数据库将最新完整周期设为到期，再等待真实工作器生成并通知；启动前设置 `LEARNING_REPORT_INTERVAL=1s` 可缩短等待。该测试调时不是公共 API，也不改变正常订阅不补发历史的语义。

Kimi 本地配置可统一放在项目根目录 `.env`（已 gitignore）：`cp .env.example .env`，填写对应 Key 后运行 `make devstack-up`。默认样例使用 Kimi Coding Plan OCR；使用标准 API 时把 `OCR_PROVIDER` 改为 `kimi`。运行 `scripts/devstack.sh config` 可检查 Provider、模型和配置路径，不会显示 Key；显式传入的 shell 环境变量优先于 `.env`。文本任务启用真实模型时，还需准备 `services/llmgateway/config.yaml` 并取消 `.env` 中 `LLM_GATEWAY_CONFIG` 的注释；只使用 Kimi OCR 时文本任务可继续走 mock。

前置：docker 容器 mistake-pg / mistakes-dev-kafka / mistake-redis 存在（脚本会自动 docker start；SeaweedFS S3 容器缺失时自动创建）。日志在 `.devstack/logs/`。真实 LLM 联调：把 `.devstack/llm-mock.yaml` 换成按 `services/llmgateway/config.example.yaml` 填好 key 的配置。文本模型除 DeepSeek/Qwen 外，也可在该样例中启用 Kimi、Kimi Coding Plan 或 GLM provider 并调整路由。

拍照 OCR 可直接使用 Kimi、Kimi Coding Plan 或 GLM 视觉模型（默认分别为 `k3.1-pro-highspeed`、`k3.1-pro-highspeed`、`glm-4.5v`）。devstack 的 S3 对象存储配置会被 OCR 服务复用，图片以 Base64 发送给所选供应商：

```bash
# Kimi 视觉 OCR；KIMI_OCR_MODEL / KIMI_OCR_ENDPOINT 可覆盖默认模型和完整接口地址
export MOONSHOT_API_KEY="你的 Kimi Key"       # 也支持 KIMI_API_KEY
export OCR_PROVIDER=kimi
make devstack-up

# 或使用 Kimi Coding Plan（独立 Key，默认 k3.1-pro-highspeed，可覆盖为 kimi-for-coding）
export KIMI_CODING_API_KEY="你的 Kimi Coding Plan Key"
export OCR_PROVIDER=kimi-coding
# 可选：export KIMI_CODING_OCR_MODEL="kimi-for-coding"
# 可选：export KIMI_CODING_OCR_ENDPOINT="https://api.kimi.com/coding/v1/chat/completions"
make devstack-up

# 或改用 GLM 视觉 OCR；GLM_OCR_MODEL / GLM_OCR_ENDPOINT 同理
export GLM_API_KEY="你的 GLM Key"             # 也支持 ZAI_API_KEY
export OCR_PROVIDER=glm
make devstack-up
```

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
make seed-validate  # 等价于 go run ./cmd/seedctl validate ./seed（docs/SEED_FORMAT.md §6）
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
  多服务临时共用同一个冒烟库时使用 `go test -p 1 ...` 串行运行，避免目录夹具的创建／清理与备份校验互相干扰。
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
├── seed/math/              # 知识点种子数据（docs/SEED_FORMAT.md）
├── deploy/
│   ├── compose/            # 本地开发依赖栈 docker-compose.yml
│   └── apisix/             # APISIX standalone 路由表 apisix.yaml
├── sqlc.yaml               # sqlc 配置（各服务查询 → internal/repo/sqlcdb）
├── openapi.yaml            # REST 接口草案
└── Makefile                # proto / build / test / migrate / compose-up ...
```
