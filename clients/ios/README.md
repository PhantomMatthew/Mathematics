# Exercitare Apple 客户端（iOS + macOS）

单仓库 SwiftPM 核心包 + XcodeGen 双 target App 骨架（ARCHITECTURE.md §4）。
离线优先：**本地数据库是唯一事实来源（SSOT）**，同步引擎后台对账（SYNC_PROTOCOL.md §1）。
应用英文名统一为 **Exercitare**（小写技术标识为 `exercitare`）；首次启动会从旧应用身份迁移 Keychain 令牌、GRDB 数据库、学习工作区与设备 ID，并将旧后台刷新任务切换为 `com.phantommatthew.exercitare.sync`。

## 目录结构

```
clients/ios/
├── Package.swift                  # SwiftPM 包定义（iOS 16 / macOS 13；依赖 GRDB.swift）
├── project.yml                    # XcodeGen 工程描述（双 target，含 BGTaskScheduler 标识符）
├── Sources/ExercitareClientCore/     # 核心层（两端 100% 复用）
│   ├── Models/                    # 值类型模型（Codable，显式 snake_case CodingKeys 对齐 openapi.yaml）
│   │   ├── Mistake.swift          #   Mistake / MistakeContent / OCRStatus
│   │   ├── Tag.swift              #   Tag（自由标签，user_data 域一等实体，§7）
│   │   ├── ReviewPlan.swift       #   ReviewPlan / ReviewLog / TodayReviewItem
│   │   ├── Practice.swift         #   PracticeSet / PracticeItemView / GeneratedProblem
│   │   ├── Knowledge.swift        #   KnowledgePoint / 染色状态
│   │   ├── Auth.swift             #   User / TokenPair
│   │   ├── Upload.swift           #   StsResponse / StsCredential（/uploads/sts 直传凭证）
│   │   └── ReviewTypes.swift      #   Grade / Mastery 枚举
│   ├── Review/ReviewEngine.swift  # 复习算法（SM-2 简化版）—— pkg/reviewengine 的 Swift 移植
│   ├── Capture/                   # 录入辅助：OnDeviceOCR.swift（端侧识别协议 + 预览规则）
│   │                              #   / ImageCompressor.swift（上传前压缩 ≤500KB）
│   ├── Persistence/               # GRDB 本地库（SQLite SSOT，schema 见下）
│   │   ├── GRDBLocalStore.swift   #   LocalStore 实现：schema / 游标 / 队列 / 冲突 / 单事务应用
│   │   └── GRDBLocalStore+Queries.swift  # 读路径（错题列表 / 到期队列）+ 本地复习评分与录入落库
│   ├── Auth/                      # token 体系
│   │   ├── TokenStore.swift       #   StoredTokens / TokenStore 协议 / 内存实现
│   │   ├── KeychainTokenStore.swift  # Keychain 实现（StoredTokens 单条目原子写，兼容旧双条目迁移，AfterFirstUnlock）
│   │   └── AuthSession.swift      #   actor：登录写入 / 401 刷新轮换写回（并发合并）
│   ├── Sync/                      # 同步协议实现（SYNC_PROTOCOL.md）
│   │   ├── SyncModels.swift       #   Scope / Mutation / Push·Pull 报文模型
│   │   ├── LocalStore.swift       #   本地持久化协议（游标 / 队列 / 冲突 / 事务应用）
│   │   ├── SyncEngine.swift       #   push/pull 状态机（分批、逐条裁决、CURSOR_EXPIRED 重建）
│   │   └── SyncScheduler.swift    #   触发调度：启动 / 前台通知 / 变更 30s 防抖（§9.1）
│   ├── Networking/                # REST 层
│   │   ├── APIClient.swift        #   URLSession 客户端 + §12 重试退避执行 + 401 刷新重试
│   │   └── RetryPolicy.swift      #   退避策略（429 Retry-After / 5xx 指数 ≤3 次 / 网络错误 1 次）
│   └── Support/                   # JSONValue（弱类型 payload）/ 统一 JSON 编解码约定 / ISO 日期
├── Tests/ExercitareClientCoreTests/
│   ├── Resources/review_algorithm_test_cases.json  # 跨端一致性用例（spec v1.0，拷贝自仓库根）
│   ├── ReviewEngineTests.swift    # 算法 8 用例全量验证（7 单步 + S1 长序列）
│   ├── SyncEngineTests.swift      # 内存 LocalStore：游标推进 / 冲突 / CURSOR_EXPIRED / catalog 仅下行
│   ├── GRDBLocalStoreTests.swift  # 真实 sqlite：pull 落库 / push 裁决单事务 / 410 清库重建 / 本地复习 / 录入幂等
│   ├── TagSyncTests.swift         # 自由标签：下行落库排序 / CRUD mutation payload / 预置只读 / 筛选与打标
│   ├── CaptureUploadTests.swift   # URLProtocol 桩：STS 申请解码 / 直传 PUT 头与重试 / confirmOCR 往返
│   ├── OnDeviceOCRTests.swift     # 端侧预览规则（DONE 后隐藏）+ ImageCompressor ≤500KB 压缩
│   ├── RetryPolicyTests.swift     # URLProtocol 桩：429 Retry-After / 5xx 指数 ≤3 / 网络错误 1 次 / 410 不重试
│   ├── TokenRefreshTests.swift    # 401 → refresh 轮换写回 → 原请求带新 token 重试；启动登录判定
│   └── SyncSchedulerTests.swift   # 防抖合并 / 运行期触发补轮 / syncNow 等待收尾
└── App/                           # SwiftUI App 骨架（XcodeGen 双 target，不参与 swift build）
    ├── SharedApp/                 #   跨平台视图 + ViewModel + DI 容器 + mock 服务 + 生产接线（LiveServices）
    │   └── Exercitare/                #   Exercitare 共享设计系统、页面、状态与真实后端映射
    ├── iOS/                       #   Exercitare.swift（@main）+ BackgroundSync.swift（BGTaskScheduler）
    │   ├── Exercitare/                #   iPhone 底部导航、iPad 侧栏、相机/相册/文件导入
    │   └── DocumentScannerView.swift
    └── macOS/                     #   ExercitareMac.swift（@main：WindowGroup×2 + MenuBarExtra）
                                   #   + MacDesktopInteraction.swift（菜单命令/菜单栏/全局快捷键/关窗不退出）
```

## 构建与测试（核心包）

```bash
cd clients/ios
swift build    # 构建 ExercitareClientCore（含 GRDB 依赖）
swift test     # 算法 8 用例 + 同步状态机 + GRDB 真实 sqlite + 重试/刷新/调度/录入上传用例
```

## 录入链路（Capture）

选图（iOS PhotosPicker / macOS NSOpenPanel）或拍照扫描（iOS VisionKit 文档相机，
边缘检测 + 透视校正系统自带，多页逐页独立上传、OCR 与确认）→ 端侧 Vision 文字识别即时预览
（`OnDeviceTextRecognizing` / `VisionTextRecognizer`：zh-Hans + en-US，.accurate；
只作预览不写库/不同步，服务端 DONE 后隐藏）→ 上传前压缩 ≤500KB
（`ImageCompressor`，仅超限才 JPEG 重压缩）→ `POST /uploads/sts` 申请直传凭证 →
`PUT credential.url` 二进制直传（带 Bearer，复用 §12 退避）→
`GRDBLocalStore.createLocalMistake` 本地落库 PENDING + mutation 入队（离线优先，
payload 对齐 services/mistake 的 mistakePayload）→ SyncEngine 上行 → 服务端 OCR
（ocr_status NONE→RECOGNIZING→DONE）经下行回写 → CaptureView 刷新后编辑题干并
`POST /mistakes/{id}/confirm-ocr` 确认（在线动作，成功后本地即时回写标 SYNCED，
服务端建复习计划）。

## 大屏适配（iPad / macOS）

- 错题屏：宽度 ≥840pt（`WideLayout.splitViewMinWidth`）切 NavigationSplitView 双栏
  （左列表 + 右详情，iOS 16/macOS 13 压线可用），窄屏保持单栏 NavigationStack。
- 其余屏（复习/录入/练习/知识/统计/导出）：宽屏下内容限宽居中（`wideContentMaxWidth`，
  默认 840pt），不全宽拉伸。
- TabView 不启用 `.sidebarAdaptable`（需 iOS 18/macOS 15，超部署下限，保持简单）。

## macOS 桌面独有交互（§4.4）

- **菜单命令与快捷键**（SwiftUI Commands，`MacMenuCommands`）：文件 → 快速录入 ⌘N /
  打开主窗口 ⌘0；视图 → 八个 tab 切换 ⌘1…⌘8（经 `AppEnvironment.selectedTab` 共享通道）；
  操作 → 立即同步 ⌘R（`SyncTriggerService.syncNow`）。
- **错题详情独立窗口**：`WindowGroup(id: "mistake-detail", for: UUID.self)` 承载 mistake id，
  `MistakeDetailWindowView` 从本地库取实体后复用 `MistakeDetailView`；入口在详情工具栏
  「在独立窗口打开」按钮与列表行右键菜单（宽屏双栏/窄窗口均可用）。
- **菜单栏常驻**：`MenuBarExtra`（macOS 13+）——今日待复习数（本地库直读，断网可用）、
  打开主窗口、快速录入、立即同步、退出。
- **全局快捷键**：⌥⌘N 快速录入（`NSEvent.addGlobalMonitorForEvents`）。全局监听只能响应、
  无法消费事件；监听其他 App 前台事件需「辅助功能」权限，未授权时仅本 App 前台生效
  （退化为应用内快捷键，菜单 ⌘N 已覆盖，无功能缺失）。
- **关窗不退出**：`MacAppDelegate.applicationShouldTerminateAfterLastWindowClosed = false`，
  最后一个窗口关闭后 App 驻留菜单栏。

## GRDB schema（migration syncSchemaV1-V9）

对齐同步域（SYNC_PROTOCOL.md §2）+ 端内同步元数据：

| 表 | 说明 |
|---|---|
| `mistakes` / `tags` / `review_plans` / `review_logs` / `practice_sets` / `practice_attempts` | 业务表：全量 payload JSON TEXT + 少量索引列（subject_id / name / sort_order / next_review_at 等），sync_status ∈ SYNCED/PENDING/FAILED（§9.2）。`tags`（V4）为自由标签，系统预置（user_id NULL）与自定义共用，仅自定义可改/删（§7） |
| `sync_state(scope, cursor, last_synced_at)` | 每域游标（§2） |
| `mutations` | 上行队列：status ∈ PENDING/SYNCED/DEAD（DEAD 即 §9.2 FAILED 死信） |
| `local_snapshots` | 冲突时本地被覆盖版本快照，保留 7 天（§6.3） |
| `competition_tracks` / `competition_nodes` / `competition_edges`（V9） | 竞赛 catalog 仅下行；BANK 套卷与作答复用 practice 表，不影响旧游标 |

事务保证（GRDB `dbQueue.write`）：`applyChanges` 整批变更 + 游标提交单事务（§5.2）；
`resolveConflict` 快照 + server_version 覆盖 + 队列标记单事务（§6.3）。

## 生成 Xcode 工程（App 骨架）

```bash
brew install xcodegen   # 如未安装
cd clients/ios
xcodegen generate       # 生成 Exercitare.xcodeproj（不入库）
open Exercitare.xcodeproj
```

两个 App target：`Exercitare`（iOS 16+）/ `ExercitareMac`（macOS 13+），都依赖本地包
`ExercitareClientCore`。

- **iPhone / iPad**：使用原生 SwiftUI「Exercitare」界面。`App/iOS/Exercitare/` 负责平台外壳，
  iPhone 使用底部主导航、单栏内容和详情弹层，iPad 使用侧栏并按内容区宽度切换单栏/多栏。
  `App/SharedApp/Exercitare/` 与 macOS 共享页面、设计系统、状态及 `ExercitareLive.swift` 真实后端映射。
  支持手机号登录、错题与原图、LaTeX、今日复习、标签、知识图谱、相机/相册录入和同步；
  AI 导师、资料库、学习计划、竞赛、班级与家庭、模型设置仍是演示数据。启动参数 `-ExercitareDemo`
  使用全部演示数据并跳过推送注册，`-ExercitarePage review` 等参数可直接打开指定页面用于调试。
  资料库的“导入教材”和“导入资料”支持 PDF、Markdown、TXT 及 JPG、PNG、HEIC、WebP、GIF、BMP、TIFF；
  文档在本机提取文字并切分段落，图片直接显示并用系统 Vision OCR 建立纯文字索引。教材会进入阅读目录，
  教材与资料均可检索和供 AI 导师引用；提取结果与原图保存在本机并在重启后恢复。扫描版 PDF 需先 OCR。
- **macOS**：主窗口使用同一套「Exercitare」共享模块（视觉参考 Dribbble 教育仪表盘：
  悬浮侧栏、亮蓝主色、AI 导师与教材/错题并排）。默认连本机后端（`AppEnvironment.live`），
  演示页面页头显示「演示数据」。启动参数 `-ExercitareDemo` 则完全用 `ExercitareSeed.swift` 的演示数据。
  菜单、菜单栏、全局快捷键、错题独立窗口在 `MacDesktopInteraction.swift` / `ExercitareMac.swift`。

真实后端模式下，主导航和错题侧边面板的 AI 导师共用会话与模型选择。顶部选择器通过
`GET /learning/tutor/models` 获取服务端白名单，默认「跟随系统设置」；选择按会话保存，新对话继承上次选择。
预览显示本次首选路由，确认令牌绑定问题、回答模式和路由；回答继续显示实际 Provider／模型及降级来源。
新对话的上次选择按账号和 API 环境保存在本机，重启后恢复；历史对话始终使用服务端保存的路由。
演示模式仍使用「设置 → 模型」中的本地辅导路由。

连本机后端调试（后端用 `make devstack-up` 启动）：

```bash
python3 scripts/import_samples.py --due-now   # 把 samples/ 的 75 题 + 59 张照片导入 13800001212 账号，并设为立即到期
```

登录页点「获取验证码」后，DEBUG 构建会出现「填入开发验证码」按钮（执行
`scripts/dev-sms-code.sh <手机号>` 读 `sms_codes` 表）。导入时 outbox relay 逐条同步投递，
75 个复习计划约需 1–2 分钟才全部生成。

iPhone / iPad 的逻辑与双尺寸渲染测试（`Tests/iOSAppTests/`，宿主为 `Exercitare`）：

```bash
cd clients/ios
xcodebuild test -project Exercitare.xcodeproj -scheme Exercitare -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO
# 设置 EXERCITARE_LIVE_PHONE / EXERCITARE_LIVE_CODE（经 TEST_RUNNER_ 前缀注入）可额外验证真实后端登录、样例数据与原图。
```

`ExercitareMac` 的 Debug 与 Release 均配置为 `arm64 + x86_64` 通用二进制（`ONLY_ACTIVE_ARCH=NO`）。
构建 Release 后可用 `lipo -info` 检查产物架构：

```bash
xcodebuild build -project Exercitare.xcodeproj -scheme ExercitareMac -configuration Release \
  -destination 'platform=macOS' ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO
```

macOS 界面的测试（`Tests/MacAppTests/`，宿主为 `ExercitareMac`）：

```bash
cd clients/ios
xcodebuild test -project Exercitare.xcodeproj -scheme ExercitareMac -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
# 同时把各页面渲染成 PNG 以便目视检查（注意 TEST_RUNNER_ 前缀才会传给测试进程）：
TEST_RUNNER_EXERCITARE_SNAPSHOT_DIR=/tmp/exercitare-snap xcodebuild test ...同上
# 再加 TEST_RUNNER_EXERCITARE_LIVE_PHONE=13800001212，会额外跑 ExercitareLiveTests：连本机后端，用内存令牌和内存库登录、
# 拉取样例数据、读受保护原图、拍照录入、真实 AI 对话与分步评估（测试数据会清理）。
```

App 源码不经 `swift build`，用 typecheck 验证（macOS 13 + iOS 16 SDK 各一遍）。
注意 iOS 侧需要先用 `--triple/--sdk` 编出 iphonesimulator 变体的核心模块
（新 SwiftPM 构建系统忽略 `-Xswiftc -sdk/-target` 覆盖）。App 依赖的 SwiftMath
不属于核心包；以下命令用独立检出提供手工类型检查所需的模块，`.build` 产物不入库：

```bash
cd clients/ios
# 核心模块的双平台变体
swift build  # → .build/out/Products/Debug（macOS）
swift build --triple arm64-apple-ios16.0-simulator \
  --sdk $(xcrun --sdk iphonesimulator --show-sdk-path)   # → .build/out/Products/Debug-iphonesimulator

# SwiftMath 的双平台变体（与 project.yml 的最低版本一致）
git clone --depth 1 --branch 1.7.3 https://github.com/mgriebling/SwiftMath.git .build/SwiftMath
swift build --package-path .build/SwiftMath
swift build --package-path .build/SwiftMath \
  --triple arm64-apple-ios16.0-simulator \
  --sdk $(xcrun --sdk iphonesimulator --show-sdk-path)

GRDBMAP=.build/checkouts/GRDB.swift/Sources/GRDBSQLite/module.modulemap
SWIFTMATH_MAC=.build/SwiftMath/.build/out/Intermediates.noindex/SwiftMath.build/Debug/SwiftMath-t.build/Objects-normal/arm64
SWIFTMATH_IOS=.build/SwiftMath/.build/out/Intermediates.noindex/SwiftMath.build/Debug-iphonesimulator/SwiftMath-t.build/Objects-normal/arm64
# macOS 13 SDK（显式 Swift 6；再以 Swift 5 严格并发模式跑一遍，共四组合）
xcrun swiftc -typecheck -swift-version 6 -target arm64-apple-macosx13 -sdk $(xcrun --show-sdk-path) \
  -I .build/out/Products/Debug -I "$SWIFTMATH_MAC" -Xcc -fmodule-map-file=$GRDBMAP \
  App/SharedApp/*.swift App/SharedApp/Exercitare/*.swift App/macOS/*.swift
xcrun swiftc -typecheck -swift-version 5 -strict-concurrency=complete \
  -target arm64-apple-macosx13 -sdk $(xcrun --show-sdk-path) \
  -I .build/out/Products/Debug -I "$SWIFTMATH_MAC" -Xcc -fmodule-map-file=$GRDBMAP \
  App/SharedApp/*.swift App/SharedApp/Exercitare/*.swift App/macOS/*.swift
# iOS 16 SDK（模拟器，同样两种语言模式各一遍）
xcrun swiftc -typecheck -swift-version 6 -target arm64-apple-ios16.0-simulator \
  -sdk $(xcrun --sdk iphonesimulator --show-sdk-path) \
  -I .build/out/Products/Debug-iphonesimulator -I "$SWIFTMATH_IOS" -Xcc -fmodule-map-file=$GRDBMAP \
  App/SharedApp/*.swift App/SharedApp/Exercitare/*.swift App/iOS/*.swift App/iOS/Exercitare/*.swift
xcrun swiftc -typecheck -swift-version 5 -strict-concurrency=complete \
  -target arm64-apple-ios16.0-simulator \
  -sdk $(xcrun --sdk iphonesimulator --show-sdk-path) \
  -I .build/out/Products/Debug-iphonesimulator -I "$SWIFTMATH_IOS" -Xcc -fmodule-map-file=$GRDBMAP \
  App/SharedApp/*.swift App/SharedApp/Exercitare/*.swift App/iOS/*.swift App/iOS/Exercitare/*.swift
```

## 连接本地后端

后端经 APISIX 网关暴露 REST（openapi.yaml）。`AppEnvironment.live()` 默认经
`defaultBaseURL()` 取地址：Info.plist `ExercitareAPIBaseURL` 优先（xcconfig 按环境注入），
缺省 `http://localhost:9080`（iOS 模拟器可直接访问宿主机；真机改局域网 IP + ATS 例外）。

鉴权链路：`POST /auth/sms-code` → `POST /auth/login` 拿 TokenPair →
`AuthSession.didLogin` 写 Keychain（StoredTokens 单条目原子写，
kSecAttrAccessibleAfterFirstUnlock，后台刷新任务锁屏可读写；旧版双条目格式读取时自动迁移）→
APIClient 每请求经 `tokenProvider` 取 token；401 时 `tokenRefresher` 走
`/auth/refresh` 轮换刷新（新 refresh 一并写回）并重试原请求一次。
启动流程：access token 有效直接进首页；access 过期但 refresh 有效时先静默轮换并恢复会话，其余情况回登录页。

同步调度（§9.1）：App 启动 / 前台切回（通知监听）/ 数据变更 30s 防抖由
`SyncScheduler` 统一收口；iOS 后台刷新经 `BackgroundSync` 注册
BGAppRefreshTask（identifier `com.phantommatthew.exercitare.sync`，Info.plist
需 BGTaskSchedulerPermittedIdentifiers + UIBackgroundModes fetch，project.yml 已配）。
同步失败在主界面显示横幅，本地修改与待同步队列保留，可点“重试”；成功同步自动清除提示。
手动登出与会话失效先取消并等待旧同步，再清令牌和本地库；重新登录后恢复调度，避免迟到响应跨账号回写。

APNs：App 启动申请通知权限并注册远程通知，device token 经 `PUT /notifications/push-token` 上报；
登录后自动补报缓存令牌，手动登出先尽力注销设备令牌再吊销登录态，普通通知响应和静默推送均触发
`SyncScheduler`。`project.yml` 已声明 remote-notification 与 `aps-environment=development`；
生产签名、推送凭证及真机收发需在部署时配置验收。

## 关键设计对齐

| 主题 | 基准 | 本包实现 |
|---|---|---|
| 复习算法 | review_algorithm_test_cases.json（spec v1.0） | `Review/ReviewEngine.swift`，与 `pkg/reviewengine` 语义一致，8 用例全过 |
| 同步协议 | SYNC_PROTOCOL.md v1.0 | `Sync/`：4 个 scope 独立游标；push ≤200/批逐条裁决；pull ≤500/页按 sync_seq 单事务应用；410 CURSOR_EXPIRED 清空重拉；冲突实体级 LWW（服务端权威）+ 本地快照 |
| 错误码/重试 | SYNC_PROTOCOL.md §12 | `Networking/`：429 按 Retry-After；5xx 指数退避 ≤3 次（封顶 5min，±20% 抖动）；网络错误立即重试 1 次；401 刷新重试一次；410 不重试走重建 |
| API 契约 | openapi.yaml | `Networking/APIClient.swift`；显式 snake_case CodingKeys；ISO8601 兼容带/不带小数秒 |
| 离线优先 | ARCHITECTURE.md §4.1 / SYNC_PROTOCOL.md §9.3 | 错题 CRUD、题干/解析搜索与组合筛选均直读 GRDB；评分本地计算 + review_log 上行；在线高级知识/统计/导出失败可重试 |
| 本地存储 | ARCHITECTURE.md §4.4（GRDB） | `Persistence/`：SQLite schema 与四端同步域对齐；DatabaseMigrator 版本化演进 |

## 已知边界

- iOS/macOS 设置中的「注销账号」经破坏性确认调用 `DELETE /users/me`，仅服务端确认后复用登出清理；
  取消或请求失败保留本机会话与数据并允许重试，不额外调用 logout。账号停用与恢复遵循服务端冷静期规则。
- 成绩单兼容可选 REST `grading_comment`，套卷 FINISHED 且题目已判分时以纯文本「判分反馈」显示；
  缺省/空白不显示，反馈不依赖 attempt 同步下发。

- 拍照扫描多页逐页独立录入（多页拼接不做）；端侧识别只出纯文字（公式以服务端 OCR 为准）
- 「Exercitare」原生拍照录入最长等待 5 分钟，每次 OCR 状态推进都会通过 `ExercitareStore` 发布到错题列表、当前详情和录入表单；完成后显示题干、图片中明确展示的答案和解析。
- 题干展示优先使用 OCR 的 `stem_latex` 并由 SwiftMath 排版分式、根式和上下标，`stem_text` 继续用于检索；编辑题干时同步更新两个字段，避免旧 LaTeX 覆盖修改。题干数学渲染入口统一兼容 `$...$`、`$$...$$`、`\(...\)` 与 `\[...\]`；AI 导师消息还兼容模型未写定界符的变量、分数、等式和不等式，服务端提示词要求新回复全部使用 LaTeX。
- 「文件夹批量导入」支持 macOS 文件夹和 iPhone/iPad 文件选择器，递归扫描 JPG、PNG、HEIC、WebP、BMP、GIF。开始前选择画圈、打叉、红笔批改条件，OCR 用 `question_count` 区分单题与多题：单题图片无需标记直接进入可导入列表，多题图片由 `mistake_marks` 命中任一条件才进入；其他多题候选和识别失败候选会删除。扫描结果逐张展示，用户勾选确认后才批量调用 OCR 确认并生成复习计划。识别过程中可暂停/继续，暂停时不上传下一张；切换页面任务和进度保留，取消会清理未导入候选。
- 「错题组卷」支持全部错题、未掌握和知识点范围，可自定义 1–500 题并保持或打乱顺序，范围内不足时按实际题数生成，通过 `RETEST_PAPER` 异步生成 A4 PDF。整卷含姓名、班级、日期栏，每题独立留白，不附答案解析；完成后可在应用内预览、打印、分享或保存。
- macOS 不使用 APNs，异步任务完成靠应用内轮询与下次同步
# 在线笔记工作区

iOS / macOS 共用「设置 → 笔记工作区」，错题详情也可直接进入档案、错因、重做和分级提示。在线保存失败保留输入；原始快照只读，重做自评不改变掌握度。现有离线同步、复习、练习与打印导出保持不变。

支持手动 / 智能本、同题多本、计划任务、明确标记自评证据的报告、回收站恢复，以及版本化 JSON 文件 / 文本导入、预览确认恢复和文件导出。智能筛选标签为 UUID；掌握度为 UNMASTERED / REVIEWING / MASTERED；归档策略 exclude / include / only。

录入工具栏的「整页裁切导入」可选 JPG / PNG，旋转、纠斜、按空白建议或人工指定多区域，人工确认后上传裁切图与整页原图（依次保留），复用原有 OCR 编辑确认。布局置信度不是识别准确率。简明大字模式不测评实际能力。整页裁切会话仍需保留当前页面；下述学习工作区草稿则持久保存在本机。
## 持久草稿与学习流程（iOS / macOS 共用）

笔记工作区和错题档案均可打开「整卷 / 分步过程 / 逐步反馈 / 迁移与延迟 / 补救学习」：
多题整卷保留正确题和漏答、来源/共享材料/得分完整度；作答历史追加多步骤文本和图片；
原逐步反馈与复核明确为本人记录；真实教师反馈必须走下述明确共享流程，不代表法律教师认证。
检查支持迁移、延迟和按不同原错题逐题打开的混合自测；`generating` 需稍后手动刷新，
延迟到期前不展示问题，揭晓会失去独立证据资格，自由文本自评不等于验证掌握。
补救路径只展示实际可用解释与已审核前置知识；个人材料标记 `personal_note`，
练习答案明确打开后才显示，完成标记不改变掌握度。

`LearningStore` 将草稿与不可变 REST 请求原子写入 Application Support 中按 API 地址和账号隔离的文件；
不是旧 sync 协议，也不存令牌。输入立即持久化；页面进入/恢复自动按序处理最多 3 条请求，
失败单条最多自动尝试 3 次。`queued/sending/failed/conflict` 可见，并提供明确保存、重试、丢弃；
409 不会自动覆盖，须丢弃旧请求、重新读取版本后手动合并。进程中断恢复 sending→queued，
复用相同 UUID 与载荷；旧确认不会清除提交后新编辑的草稿。登出隔离旧账号数据，不跨账号重放，
发送时再次校验实际令牌所属账号。既有档案/作答及创建笔记本/计划亦使用队列。

步骤图片通过文件选择器复制到草稿（单张 ≤5 MB），明确在线上传后写入对应步骤的对象引用。
上传失败仍保留本机图片以便手动重试，不自动重放二进制、不做手写 OCR；
备份恢复等破坏性操作仍需明确在线执行。
**服务端完整备份不包括本机草稿、未上传图片或 REST 待发送请求**，跨设备前应先确认服务端已保存。
# 家庭与家长（iOS / macOS）

设置提供「家庭与家长」。普通学生可直接预览并主动接受邀请、选择权限、调整或解除本人共享，
不必开启家长档案。家长开启时主动声明，仅为自我声明 / 双方确认，不是法定监护认证。
托管孩子是无需手机号的独立学习档案；未认领时可创建一次性交接码。
登录页可预览交接、由孩子设置独立用户名/密码及共享权限，或独立登录，复用安全会话。
家长没有密码重置后门。多孩子选择始终标注协助对象，
不切换成孩子账号。
家庭页「修改我自己的独立账号密码」只针对当前登录本人，不依赖孩子或委托选择。
当前密码、新密码及本地确认使用 SecureField，关闭或成功即清除，只在线发送、不写草稿或队列。
新密码遵循 12–128 UTF-8 字节契约。修改会撤销全部刷新会话，访问令牌可能暂时有效；
界面提示到设置退出并用新密码重新登录，不提供家长重置或人工找回。

按授权查看统计摘要、手动文本协助录入、从家长自己的错题复制题目及图片、安排 / 查看计划、
查看协助操作历史。家庭直接打开原有拍照/相册/扫描（平台支持时）与整页裁切、OCR 审核，
返回后主动选择发送。上传先暂存家长自己的命名空间，复制保留原题，不复制已有作答及个人笔记。
`PARENT_ASSISTED` 不生成独立作答或掌握证据，没有替孩子完成计划的按钮，也没有屏幕、
浏览记录或教师权限。

家庭请求使用带账号 / API 环境校验的在线 REST；不使用学习待发送队列。录入、计划、陪伴作答及
提议字段和失败请求的冻结载荷/UUID 存于独立 `family|API|account` LearningStore，并按孩子隔离；
重启后仅手动重试，确认或明确放弃才清理。提供本机清理；创建档案的声明请求仅留页面内存。
邀请码、交接码、密码、同意确认及权限变更不落盘；孩子切换清摘要和计划，迟到响应不展示。
用户可经确认明确放弃本机重试；服务端可能已保存，须先刷新检查再新增，放弃不删除服务端记录。

## 协调、明确共享及内容治理

家庭保留原三权限，额外 `read_progress/read_feedback/companion_work` 须主动授权，不扩展旧授权。
陪伴作答记录家长操作人及协助程度，始终非独立，不修改掌握度；学习历史显示来源。
创建计划仍可用；计划调整带原版本提出，由孩子接受/拒绝。争议举报终止双方共享，不验证法律监护关系。
家庭进展/反馈/诊断只显示汇总，不暴露私密原始答案或图片。

学习工作区提供今日预算、实际待办和直达复习/练习/作业/检查/计划，真实进展、诊断及不确定性。
工作量建议可调整；时间、自报完成不等于掌握度，简明模式可折叠证据明细。
教师共享须主动选定作答、真实班级和教师并重新同意；可读取成员名单，不可用时明确填已确认 UUID。
只在线授权并可撤销；真实反馈显示 `teacher_review`，教师只能查看已共享作答，不获得全账号权限。
备份恢复的 `backup_unverified` 仅为审计，不恢复活跃授权。

课程内容提供个人草稿、版本编辑、审核提交、发布内容、来源/许可、覆盖缺口、纠错和历史分页。
审核/发布/回滚/纠错处理仅在服务端返回 `can_review` 时显示，不可自审自发布。
作者或配置审核员可撤下，重新发布需重新审核；部署审核身份不是法律教师资格，
许可声明非自动版权验证，覆盖统计不承诺全教材或全 K12 完整。
已发布课程进入原补救路径，显示来源/许可，答案需明确揭晓。
验证为单元测试、模拟器核心构建及应用类型检查；不声称真机摄像/扫描或线上跨账号端到端已验证。

本次最终门禁（仓库根目录；211 tests / 30 suites，四个应用类型检查）：
```sh
swift test --package-path clients/ios --quiet
swift build --package-path clients/ios --triple arm64-apple-ios16.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" --quiet
for version in 5 6; do
  xcrun swiftc -typecheck -swift-version "$version" -target arm64-apple-macos14.0 -sdk "$(xcrun --sdk macosx --show-sdk-path)" -I clients/ios/.build/out/Products/Debug -I clients/ios/.build/SwiftMath/.build/out/Products/Debug -I clients/ios/.build/checkouts/GRDB.swift/Sources/GRDBSQLite clients/ios/App/SharedApp/*.swift clients/ios/App/macOS/*.swift
  xcrun swiftc -typecheck -swift-version "$version" -target arm64-apple-ios16.0-simulator -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -I clients/ios/.build/out/Products/Debug-iphonesimulator -I clients/ios/.build/SwiftMath/.build/out/Products/Debug-iphonesimulator -I clients/ios/.build/checkouts/GRDB.swift/Sources/GRDBSQLite clients/ios/App/SharedApp/*.swift clients/ios/App/iOS/*.swift
done
```
类型检查使用前述已构建的 SwiftMath 模块；现有 `onChange` 弃用提示不是失败。

## 本人可选证据分析与自动周月报（S01 → S02 → S05 → S06）

学习工作区新增本人分析入口，无孩子选择器，不扩大 `read_progress`。
默认关闭；页面只自动读取偏好，本人确认后才在线以当前 revision 明确开启。
关闭 / 删除须确认，清除派生报告、建议反馈、订阅和待发分析通知，不删除正常学习记录。
原分析同意不包含新事件；不采集点击流、注意力、屏幕或系统观察。展示既有记录的实际依据、自报 / 协助 / 未知、
原因与限制，不改变掌握度。证据和行动可打开既有错题档案、分步作答、自测、
今日任务及补救学习。反馈说明最多500字，失败后手动重试复用 UUID。

分析、偏好、反馈、订阅和报告均在线明确发送，不进入 `LearningStore` 草稿或离线队列，
无自动重放。派生内容仅在内存，关闭 / 后台及账号或环境切换失效，并拒绝迟到响应。
服务器在所选 IANA 时区的完整日历周 / 月结束后生成报告，本机不伪造。
站内提醒可选，沿用既有通知偏好及免打扰；支持游标分页、报告详情和明确选定报告的 JSON
文件导出，不属于既有笔记备份。正常进度及每日学习不依赖开启分析。

验证命令为上方「本次最终门禁」的核心测试、模拟器构建和 Swift 5 / 6 × macOS / iOS
四组应用类型检查。新增核心模拟测试覆盖默认关闭、精确端点 / revision、失败及迟到响应、
稳定反馈 ID、删除边界、订阅、游标和来源导航。不启动客户端服务或宣称真实 HTTP；
真机的账号切换、前后台、导出、无障碍及通知 / 免打扰仍须物理设备验收。
本链核心实际验证：216 tests / 31 suites，零失败；模拟器核心构建通过。
Swift 5 / 6 × macOS / iOS 四组应用类型检查全部通过（既有弃用提示不计为错误）。
# 手动学习会话与休息提醒（S04，iOS / macOS）

学习工作区可手动开始会话：目标、学习5–120分钟/休息1–30分钟（默认25/5）、
本次站内提醒开关和 IANA 时区。可暂停、明确继续、现在休息、跳过休息、
稍后5分钟、结束、保存设置，以及确认清除本人会话。分析关闭也可使用，
不会开启分析或报告订阅，不实现 S03 点击流、系统观察或专注推断。

`AppEnvironment` 保存会话，根视图持有前台运行器；切换到练习或其他内部页面
仍继续，主 Tab、设置导航栈及分析面板提供横幅控制与可读提醒，不要求停留计时页。
复用登录的 `DeviceID.current`；命令有独立 request UUID 和 revision。
会话及提醒仅内存保存；明确在线发送，不进 LearningStore、不保存凭据或学习事件历史，
未知结果先读取而不自动重放。稳定 reminder ID 去重，服务端 null 保持安静。

仅前台明确工作每15秒心跳，失活/后台停止并尽力发送 background 暂停；
macOS 还接入应用失活及屏幕/系统睡眠生命周期通知，不读取屏幕或其他应用。
45秒服务器租约处理离线暂停及强杀，不补计缺失间隔；插值受服务端剩余/租约限制，
检测调度中断/时钟大幅跳变后重新读取。恢复与重启不自动继续，
旧设备冲突停止循环，不自动抢回；明确继续可接管。时长不是注意力或掌握度。
休息按墙钟继续，到期仍需本人继续，也可提前继续或结束。
只用站内提醒，不为此申请通知权限或创建后台服务。

验证：225 Swift tests / 32 suites，核心 iOS Simulator 构建及四次 App typecheck：
```sh
cd clients/ios
swift test --quiet
swift build --triple arm64-apple-ios16.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" --quiet
for version in 5 6; do
  xcrun swiftc -typecheck -swift-version "$version" -target arm64-apple-macos14.0 -sdk "$(xcrun --sdk macosx --show-sdk-path)" -I .build/out/Products/Debug -I .build/SwiftMath/.build/out/Products/Debug -I .build/checkouts/GRDB.swift/Sources/GRDBSQLite App/SharedApp/*.swift App/macOS/*.swift
  xcrun swiftc -typecheck -swift-version "$version" -target arm64-apple-ios16.0-simulator -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -I .build/out/Products/Debug-iphonesimulator -I .build/SwiftMath/.build/out/Products/Debug-iphonesimulator -I .build/checkouts/GRDB.swift/Sources/GRDBSQLite App/SharedApp/*.swift App/iOS/*.swift
done
```
SwiftMath 模块沿用下文既有准备步骤。新核心测试覆盖精确路径/设备/版本/request ID、
分析关闭、后台与在途心跳串行、离线暂停与冲突、恢复不自动继续、租约与时钟跳变、
提醒去重、休息到期、账号切换和删除边界。Simulator 构建/类型检查不代表真机验收：
iPhone/iPad/macOS 物理设备的锁屏、睡眠、强杀、窗口切换、实际免打扰及无障碍仍待人工验证。
OS 可能挂起网络，后台暂停不保证送达，服务器租约保守兜底；不承诺系统推送。

## 本批新增软件工作流（尚未运行最终验证）

家庭页新增本人当前密码认证的恢复码生成 / 替换 / 撤销，新码只显示一次，
不进持久化、备份、日志或剪贴板。登录页可用用户名、恢复码和新密码恢复，
复用 `DeviceID.current`；服务器消费整批码、撤销旧会话，绝不恢复家庭共享。
家庭争议提供列表、详情、补充事实和一次申诉；能力与实际操作员双重成立才显示
操作员队列、受理、补充请求和有界决定。不是法律身份核验，不自动恢复权限。

学习页新增本人引导对话与当前本人错题暂定评估。来源明确选择，
每轮 / 每次评分先展示完整外发载荷，再明确同意；引用、不确定性、模拟 / 降级来源、
明确揭示答案、纠正及删除均可见。对话最多20轮 / 保留90天，模型调用共享每日40次。
原始图像使用同账号受保护读取；OCR / 手写能力不作认证，先编辑核对并确认文字，
用户声明量规与 AI 暂定逐步评分、本人手动决定分开。口述 / 实验 / 实践只做人工检查清单，
不录音，不认证掌握。敏感内容仅内存，关闭 / 后台 / 账号环境变化清除并拒绝迟到响应。

`MaterialSpeech` 核心层条件编译 AVFoundation，应用使用真实 `AVSpeechSynthesizer`，
仅明确选择的可见材料 / 对话文本可朗读，慢速默认，可调速与停止；不读隐藏答案或密码。
不使用麦克风，后台、清除、离开与账号环境变化停止；无合适语音时显示文本回退。
无新增第三方 Swift 依赖。

材料事件必须另行明确接受 `material-open-v1`，既有分析同意不自动包含。
仅个人材料确实显示后采集 `material.opened`，不是注意力或掌握证据。
内存待发最多100条 / 24小时、每批20条，稳定 UUID、原同意 revision 和实际登录设备；
临时失败保留，同意失效、关闭、删除、账号环境变化及不可恢复4xx丢弃，不影响学习。
本人事件可分页查看。手动会话不依赖分析；切换任务确认后保持暂停，必须明确继续。

本批未运行测试、构建、类型检查或设备验证。上文历史通过数量不是本批结果。
父任务最终阶段沿用上文 `swift test`、iOS Simulator 核心构建、
Swift 5 / 6 × iOS / macOS 应用类型检查命令；还需物理设备语音、无障碍、锁屏、
睡眠、账号切换、一次性恢复码及敏感内容清除验收。


# K12 竞赛与授权题库

`CompetitionClient` 复用 Notebook 账号作用域，提供轨道、题库、投稿审核、组卷与审核资格。普通题库默认隐答案，显式展开后读取；内容图片只经授权接口加载。题目支持多小问、代码块、权利声明与标签提议，投稿保存后仍需独立审核。

BANK 套卷复用原 `PracticeView` 状态机、加权成绩和转错题出处。班级整卷作业由学生独立授权 `answer_shared`，教师按具体 `attempt_id` 和 `expected_version` 评分，撤回后不能继续读取。信息学不执行代码。catalog 同步 v9 保存竞赛轨道/节点/边，真实设备上的图片、编辑、分享和后台行为另行验收。
