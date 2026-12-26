# Exercitare Flutter 客户端

`clients/flutter/` 是独立于现有 Swift、Kotlin 实现的并行跨平台客户端，目标平台为 iOS、Android、macOS、Windows 和 Linux。它直接复用仓库的 REST 契约、同步协议和复习算法测试规格，不与原生客户端共享端内代码。
应用英文名统一为 **Exercitare**，Dart package 为 `exercitare`；首次启动会把旧 `math_mistakes.db` 及 WAL/SHM 文件复制到 `exercitare.db`，保留旧文件作为回退。

## 当前功能

- 手机号短信登录、安全令牌存储、启动时恢复会话，以及 access token 失效后的刷新。
- 学科、知识点和知识脉络目录同步；服务端权威 overlay、知识树、知识点详情、前后置 lineage 与薄弱诊断，离线时明确标注本地近似降级。
- 错题离线新建、编辑和删除，Drift/SQLite 本地库作为界面数据源；完整详情、题干 LaTeX/我的答案、知识点与标签关联编辑。
- 自定义标签增删改与系统预置只读、本地题干/解析搜索及学科/知识点/标签/掌握度组合筛选。
- 冲突前历史版本只读展示；死信 mutation 失败原因持久化、显式重试与丢弃（v1→v2 数据库迁移保留旧数据）。
- 移动端拍照/相册与桌面文件选择，图片解码校验、缩放和压缩；STS 上传、最长 5 分钟 OCR 等待、完成事件自动刷新题干/答案/解析、确认编辑与放弃。图片上传和识别需要联网，不宣称支持离线图片上传。
- MANUAL/KP/SMART 在线组卷、逐题计时与倒计时交卷、LLM 判分中状态、成绩单、转错题与题目举报；practice_data 四类实体本地只读缓存。
- `user_data`、`review_data`、`practice_data`、`catalog` 增量 push/pull，本地变更防抖同步及应用恢复前台时补同步；跨 isolate 同步通过 SQLite 租约锁互斥，登出取消并等待旧同步收尾。
- 今日复习队列、本地 SM-2 简化版评分、复习记录离线保存并上行。
- 设置页手动同步与死信管理；登出时清理账号数据和凭证，保留设备 ID。
- 统计总览、薄弱知识点与新增/复习/掌握趋势分析。
- 错题本/再测试卷 PDF 在线导出：学科、知识点、掌握度和日期筛选，附答案/乱序选项，历史分页、有界状态轮询，以及预签名下载链接打开；local-dev 文件路径仅显示文本。
- 错题、复习、练习及知识点详情的 LaTeX 原生公式渲染。
- 窄屏导航与宽屏双栏/侧边导航响应式布局。
- iOS/Android Firebase 推送、令牌注册与刷新、登录后补报、前台/后台本地通知，以及收到消息后的同步；data-only 消息在独立 isolate 中处理。
- Workmanager 有网约束周期同步，后台 isolate 独立打开并关闭 Drift 数据库；macOS/Windows/Linux 不启用移动推送或该周期任务，桌面端登出也不会注销移动推送令牌。

Firebase 配置属于部署输入：Android 将 `google-services.json` 放到 `android/app/`，iOS 配置 `GoogleService-Info.plist`、签名与 APNs 凭证。配置缺失时推送停用并记录错误，离线功能仍可使用；平台收发和后台任务需另行验收。

## Exercitare 界面

当前界面与 `docs/design/exercitare-v2/` 和原生 Apple 客户端使用同一套 Exercitare 视觉与信息架构：手机底部保留首页、复习、错题、录入、AI 导师和更多，宽屏显示可滚动完整侧栏。主入口包括首页、今日复习、错题本、录入、AI 导师、举一反三、知识图谱、资料库、学习计划、学习报告、竞赛、班级与家庭、设置及模型与隐私，PDF 导出位于更多菜单。

首页通过现有 `AppRepository` 读取个人资料、统计、到期复习、错题和薄弱知识点，不使用独立演示数据。首页提问会预填到本人 AI 引导页；仍需选择授权来源、预览完整外发内容并明确确认。各业务页复用既有离线库、同步、OCR、练习、家庭授权与导出实现。图片录入在嵌入外壳保存、放弃或离线排队完成后返回错题列表。

资料库新增教材页，支持 PDF、Markdown、TXT 及常见图片导入、阅读、检索、删除与重启恢复；
原文件和提取文字保存在应用支持目录。Apple 使用 PDFKit / Vision，Android 使用 PDFBox / ML Kit；
Windows / Linux 使用系统 `pdftotext` 与 `tesseract`（含 `chi_sim` 语言包），OCR 不可用时仍保留原图阅读。

本批验证：`flutter analyze --no-pub` 无问题，354 项单元/Widget 测试通过、1 项跳过。Flutter 3.47.8 Linux x86_64 Release 构建通过，并在 Xvfb + GNOME Keyring 环境运行 15 秒且无 Flutter 框架错误。iOS 模拟器与 macOS debug 构建此前通过。Android debug 构建目前被 `flutter_tts 4.2.5` 的上游 AGP 9 兼容问题阻断：插件仍应用旧 `kotlin-android` 插件；详见 `https://github.com/dlutton/flutter_tts/issues/645`。未通过关闭 AGP built-in Kotlin 或移除朗读功能绕过。

## 环境要求

- Flutter 3.47.8、Dart 3.13.7。
- Android：JDK 25（已验证 Temurin 25.0.4.1）、Gradle 9.1.0、Android Gradle Plugin 9.0.1、Kotlin Gradle Plugin 2.3.20（AGP built-in Kotlin）；应用的 Java/Kotlin 编译目标仍为 11。Android SDK 36（compileSdk）、NDK 27.0.12077973；最低 Android API 24（Flutter 3.47.8 默认值）。
- Apple：iOS 16+/macOS 13+ 的工程配置已就绪，插件构建还需要可用的 CocoaPods。
- Windows：需要在 Windows 主机上安装 Flutter 桌面构建依赖并验证，macOS 不能交叉构建 Windows 安装包。
- Linux：使用 GTK 3 Runner；需要 Clang、CMake、Ninja、pkg-config、GTK 3 开发包及安全存储插件使用的 libsecret 开发包。Ubuntu/Debian 可安装 `clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libsecret-1-dev libsqlite3-dev`。须在 Linux 主机或 Linux 容器中构建；运行 bundle 还需要 EGL/OpenGL 运行库（Ubuntu/Debian 的 `libegl1`、`libgl1`、`libgles2`）。设备 ID 在 Secret Service 不可用时降级到应用支持目录的 `device_id` 文件；登录令牌仍要求 GNOME Keyring、KWallet 等 Secret Service，不写入明文文件。

## 本地运行

先在仓库根目录启动开发后端：

```bash
make devstack-up
```

然后安装依赖并启动客户端：

```bash
cd clients/flutter
flutter pub get
flutter run -d <device>
# Linux 桌面：
flutter run -d linux
# 或在仓库根目录构建 Debug bundle：
make flutter-linux
```

默认网关地址：Android 模拟器为 `http://10.0.2.2:9080`，其他平台为 `http://localhost:9080`。可用编译期参数覆盖：

```bash
flutter run -d <device> \
  --dart-define=MISTAKE_BASE_URL=http://<host>:9080
```

Android 明文 HTTP 仅在 debug 配置中开启，release 应使用 HTTPS。真机、模拟器或桌面端的地址需按实际网络拓扑配置。

## 质量检查

```bash
cd clients/flutter
flutter pub get
dart format --output=none --set-exit-if-changed lib test tool
flutter analyze
flutter test
```

Drift 表结构变更后重新生成代码：

```bash
dart run build_runner build --delete-conflicting-outputs
```

## 真实后端冒烟

在 devstack 已启动、Docker 中存在开发库容器 `mistake-pg` 时执行：

```bash
cd clients/flutter
dart run tool/backend_smoke.dart
```

该脚本使用临时 SQLite 和内存凭证存储，验证八条真实链路：开发短信码登录、catalog 落库、文本错题 push/pull、STS+OCR+confirm 生成复习计划、本地评分并上行、练习生成/作答/成绩/practice_data、知识 tree/detail/lineage/diagnosis、登出清场。成功结束标志为 `BACKEND_SMOKE_ALL_GREEN`。它会读取开发数据库中的短信码，只能用于本地 devstack，不能指向生产环境。

## Android 构建

JDK 25 仅用于运行 Gradle/AGP 构建，应用的 Java/Kotlin 编译目标仍为 11。设置默认 JDK：

```bash
flutter config --jdk-dir="<jdk-25-home>"
```

标准构建：

```bash
cd clients/flutter
flutter build apk --debug
```

受限网络下可使用项目内 Gradle 镜像 init 脚本（仍保留官方仓库回退）：

```bash
cd clients/flutter/android
./gradlew --init-script ../tool/gradle-mirrors.init.gradle :app:assembleDebug
```

当前启用 AGP built-in Kotlin。`settings.gradle.kts` 中 KGP 2.3.20 的 `apply false` 声明用于共享插件类路径的版本解析，不向应用模块应用旧 `kotlin-android` 插件。`android.newDsl=false` 是 Flutter 3.47.8 所需的旧 DSL 兼容设置，不表示关闭 built-in Kotlin；后续升级 Flutter/AGP 时需重新评估该兼容项。

最低 API 24 来自 Flutter 3.47.8 对 `flutter.minSdkVersion` 的自动迁移，不是 Java/Kotlin 编译目标。不要通过 `android.builtInKotlin=false` 或跳过依赖校验来处理构建链升级。

也可在仓库根目录使用 `make flutter-analyze`、`make flutter-test`、`make flutter-smoke` 和 `make flutter-apk`。APK 输出为 `build/app/outputs/flutter-apk/app-debug.apk`。

需要回退到 JDK 17 构建时，保留现有应用的 Java 11 编译目标，执行：

```bash
flutter config --jdk-dir="<jdk-17-home>"
```

该命令只回退构建运行时；若需回退整套旧构建链，还需同时恢复 Gradle、AGP 和 KGP 配置。

## 当前验证边界

设置中的「注销账号」须经破坏性确认后调用 `DELETE /users/me`，服务端确认成功才清理本机登录凭据、
用户数据和同步缓存；取消或请求失败保留本机状态，可重试。注销会停用账号，恢复遵循服务端配置的冷静期规则。
练习成绩通过 REST 可选字段 `grading_comment` 展示纯文本「判分反馈」，仅在套卷 FINISHED 且该题已判分时显示；
旧响应缺省兼容，反馈不依赖同步下发。

当前实测基线：格式和静态分析无问题，354 项单元/Widget 测试通过、1 项跳过；devstack 八步冒烟此前全绿，iOS 模拟器与 macOS 构建此前通过，Flutter 3.47.8 Linux x86_64 Release 构建及启动检查通过。Android 当前构建阻断见「Exercitare 界面」一节。

Android 构建仍会显示 Firebase Core、Workmanager 的旧 KGP 迁移警告，以及 NDK 27 与插件建议 NDK 28.2 的版本提示；本次未因此扩大依赖或 NDK 升级。后续 Flutter/AGP 大版本升级前需处理相关兼容警告。

Apple 应用构建依赖 CocoaPods；Windows 构建必须在 Windows 环境验证。签名发布、真机推送收发和后台任务时机仍需平台验收，不能将构建成功等同于发布验收完成。
# 在线笔记工作区

从「设置 → 笔记工作区」进入；错题详情右上角书本按钮直接打开档案、本人确认的错因、重做历史和分级提示。学习工作区的安全 JSON 写入有独立本机 REST 待发送队列，不伪装成旧离线同步协议。原有复习、练习、归档和导出流程不变。

支持手动 / 智能笔记本（同题多本）、计划及完成勾选、明确标为自评证据的学习报告、回收站恢复、版本化 JSON 文件 / 文本备份和确认恢复。智能筛选的标签使用 UUID，掌握度为 UNMASTERED / REVIEWING / MASTERED，归档策略为 exclude / include / only。

录入页「整页试卷导入」提供旋转、纠斜、空白建议和人工多区域预览；须明确确认选择。裁切图排在每题图片首位，整页原图其次，继续使用原有 OCR 编辑确认。布局置信度不是语义分题或识别准确率。简明大字模式不进行能力测评。整页裁切会话仍需保留当前页面；下述学习工作区草稿则持久保存在本机。
## 持久草稿与学习流程

在笔记工作区或错题档案打开「整卷 / 分步过程 / 逐步反馈 / 迁移与延迟检查 / 补救学习」。
支持多题整卷（含正确题、漏答、共享材料和得分完整度）、追加分步作答、本人逐步反馈与本人复核记录、
迁移/延迟检查、补救路径与个人补充材料。`generating` 检查需稍后重新读取；到期前不展示题目。
检查列表可按不同原错题逐题打开作混合自测。自由文本自评不是客观认证；教师反馈须经下述明确共享流程；
补充材料标为 `personal_note`，短练习答案须明确打开，完成不改变掌握度。

草稿和不可变 REST 待发送请求写入 Application Support 下按 API 地址和账号隔离的 JSON 文件，
不写令牌，不使用旧 sync 协议。修改文本立即落盘；有明确保存、重试、丢弃入口和
`queued/sending/failed/conflict` 状态。进入/恢复页面每批最多自动发送 3 条，
单条失败最多自动尝试 3 次；409 必须丢弃旧请求、重新读取版本并手动合并，不自动覆盖。
请求按顺序发送，前序失败阻止后续依赖；崩溃后的 sending 恢复 queued，复用原 UUID 与原载荷。
确认仅清理提交时的草稿版本，后续编辑不会被旧确认清除。登出后旧账号草稿保留但不可跨账号读取/发送。
既有档案、作答、创建笔记本/计划也使用该队列；破坏性操作、备份恢复和二进制不盲目排队。

步骤图片选择后复制到本机草稿（单张 ≤5 MB），明确在线上传后将对象引用关联到指定步骤；
失败可手动重试，图片上传本身不自动重放，不做手写 OCR。
**服务端完整备份不包含本机草稿、未上传图片或 REST 待发送队列**；更换设备前先确认已保存到服务端。
# 家庭与家长（在线）

设置中的「家庭与家长」对普通学生和家长均可见：接收邀请、预览家长称呼及申请权限、
主动选择共享、调整或解除本人关系，不要求先开启家长档案。开启家长协助须明确声明，
只代表自我声明 / 双方确认，不是法定监护认证。托管孩子是无需手机号的独立学习档案，
可为尚未认领的托管孩子生成一次性独立账号交接码；登录页提供独立学习者登录和预览交接。
孩子主动设置用户名、密码及共享权限，使用既有安全会话生命周期；家长没有密码重置后门。
家庭页的「修改我自己的独立账号密码」只针对当前登录本人，不受孩子选择或家长委托控制。
当前密码、新密码和本地确认均为遮蔽的页面输入，关闭或成功即清除；只在线请求，不写草稿或待发送队列。
新密码遵循服务端 12–128 UTF-8 字节契约。修改撤销全部刷新会话，当前访问令牌可能暂时有效；
界面提示到设置退出并用新密码重新登录，不提供人工找回或家长重置。
选择孩子不会切换账号，始终标注当前协助对象。

按授权提供摘要、手动文本录入、从家长自己的错题复制题目及图片、安排 / 查看计划与操作历史。
家庭内直接打开原有拍照/相册/整页裁切与 OCR 审核，返回后明确选择原题发送。
二进制先存入家长自己的命名空间，复制保留家长原题，不复制已有作答及个人笔记。
协助来源为 `PARENT_ASSISTED`，不计独立作答或掌握证据，也没有替孩子完成任务的控件。
不提供屏幕、浏览历史或教师权限。

所有家庭操作均显式在线发送，不进学习待发送队列。录入、计划、陪伴作答及计划提议的字段和
失败请求原 UUID / 冻结载荷，通过独立 `family|API|account` LearningStore 持久化并按孩子隔离；
重启后仅手动重试，确认或明确放弃才清理。创建孩子的声明请求仅保留页面内存。
邀请码、交接码、密码、同意确认及权限变更从不落盘。账号 / API 环境及孩子切换会隔离迟到响应。
有本机清理入口；不删除服务端记录。
用户也可经确认明确放弃本机重试；服务端可能已保存，须先刷新检查再新增，放弃不删除服务端记录。

## 协调、明确共享及内容治理

- 家庭原三权限保留，另按需授权 `read_progress/read_feedback/companion_work`，既有独立授权不自动扩展。
  争议举报终止双方共享，不是法律监护认定或申诉裁决。报告仅有汇总事实，不公开私密原始答案/图片。
- 陪伴作答标明家长操作人、协助方式、孩子参与且始终非独立；原学习历史显示来源。
  原创建计划保留；已有计划调整提交带版本提议，由孩子明确接受/拒绝，不代替完成任务或修改掌握度。
- 学习工作区「今日与进展」读取真实预算、待办、事实、诊断和不确定性，跳转实际复习、练习、作业、
  检查或计划资源。建议工作量可调整，时间与自报完成不等于掌握度；简明模式折叠证据明细。
- 「教师共享与反馈」主动选择作答、真实班级及教师（名单不可读时可填已确认 UUID）并重新同意。
  可查看/撤销共享、查看真实 `teacher_review` 来源；教师只能批注已共享作答，不获得全账号访问。
  授权只在线发送，不加入待发送队列；恢复备份中的 `backup_unverified` 仅为审计，不激活共享。
- 「课程内容与纠错」提供个人草稿、版本编辑、提交审核、来源/许可、覆盖缺口和纠错单。
  仅 `can_review` 用户显示审核/发布/回滚/纠错处理；不可自审自发布。作者或审核员可撤下，
  历史分页保留，重新发布需重新审核。审核员是部署配置身份，不代表法定教师资格；
  许可是作者声明、非自动版权核验，覆盖统计不承诺教材或全 K12 完整。
  已发布课程出现在错题补救中，来源/许可可见，参考答案必须明确揭晓。

验证使用单元/界面网络模拟；未声称真机相机、扫描或线上跨账号端到端已验证。

本次最终门禁（仓库根目录，310 tests）：
```sh
cd clients/flutter
flutter analyze --no-pub
flutter test --no-pub --reporter compact
```

## 本人可选证据分析与自动周月报（S01 → S02 → S05 → S06）

学习工作区新增本人分析入口，与正常学习和家庭页隔离；没有孩子选择器，也不扩展
`read_progress`。默认关闭，仅在线读取偏好；本人确认后才以当前 revision 明确开启。
关闭 / 删除须确认，清除派生报告、建议反馈、订阅和待发分析通知，不删除正常业务记录。
原分析同意不包含新事件；不采集点击流、注意力、屏幕或系统观察。只展示现有记录的实际依据、自报 / 协助 /
未知、建议原因与限制，不改变掌握度。证据与行动可打开原错题档案、分步作答、自测、
今日任务或补救学习；反馈说明最多500字，手动重试复用 UUID。

分析、偏好、反馈、订阅和报告均为明确在线请求，不使用 `LearningStore` 草稿或待发送队列，
不自动重试；派生内容仅在页面内存，离开 / 后台及账号或环境切换会失效，拒绝迟到响应。
服务器按 IANA 时区在完整日历周 / 月结束后生成报告，本机不会伪造；
站内提醒沿用可选通知偏好与免打扰。报告支持游标分页、详情和用户明确选定的 JSON 文件导出，
不属于既有笔记备份。原进度、每日任务与学习功能无需开启分析。

验证（仓库根目录）：
```sh
cd clients/flutter
flutter analyze --no-pub
flutter test --no-pub --reporter expanded
```
新增模拟测试覆盖默认关闭 / 取消同意、端点与版本请求、失败与迟到响应、稳定反馈 ID、
删除边界、报告游标及真实行动导航。未运行客户端服务或真实 HTTP；
真机的切换、前后台、文件导出、无障碍与通知 / 免打扰仍须物理设备验收。
本链实际验证：`flutter analyze --no-pub` 无问题，318 tests 全部通过（新增8例）。
# 手动学习会话与休息提醒（S04）

学习工作区的「学习会话与休息提醒」独立于可选分析：分析关闭也能开始，
不会开启分析或报告订阅，不新增 S03 点击流、专注推断、屏幕或其他应用观察。
目标最多200字，学习5–120分钟（默认25）、休息1–30分钟（默认5），
IANA 时区及本次站内提醒开关明确提交。支持开始、暂停、明确继续、现在休息、
跳过休息、稍后5分钟、结束、设置及确认清除本人的会话数据。

会话由应用级 `AppController` 持有；返回练习或其他内部页面仍继续，
全局顶部横幅显示近似确认时间、服务端提醒及控制入口，不要求停留在计时页。
仅本人、明确在线操作；复用登录安装设备 UUID，版本化命令使用独立 request UUID，
未知结果先刷新，不自动重放、不进入草稿或离线队列，不保存学习事件历史。
提醒按服务端稳定 ID 去重；`reminder=null` 保持安静，不自造免打扰提醒。

仅本应用前台明确工作的会话每15秒心跳；后台 / 失活 / 锁屏 / 休眠停止心跳，
尽力发送不补计间隔的 background 暂停。请求失败或进程被杀由45秒服务器租约保守暂停。
恢复及重启只读取，不自动继续；多设备只显示远端时间，明确继续可接管，
旧设备冲突停止计时、读取版本而不抢回。确认时长不等于注意力或掌握度，
插值受服务器剩余和租约约束；休息按墙钟继续，到期仍必须本人继续。
仅站内提醒，不为此请求系统通知权限、创建后台服务或依赖系统采集。

验证（仓库根目录）：
```sh
cd clients/flutter
flutter analyze --no-pub
flutter test --no-pub
```
实际通过 analyze 与329个测试。新增模拟/控件测试覆盖精确路由、设备/版本/request ID、无分析前置条件、
后台与在途请求串行、恢复不自动继续、租约/时钟跳变、重复提醒、冲突/账号切换、
清除边界、开始与控制入口，以及内部导航销毁控制页不停止应用级会话。
尚未进行物理设备的锁屏、睡眠、系统强杀、桌面多窗口及无障碍验收；
OS 可能挂起网络，后台暂停不保证送达，服务器租约是保守兜底，不承诺系统推送。

## 本批新增软件工作流（尚未运行最终验证）

- 家庭页：独立账号本人用当前密码生成 / 替换 / 撤销恢复码；新码仅本次显示，
  不保存到草稿、备份、日志或剪贴板。独立账号登录页可用用户名、恢复码和新密码恢复；
  复用实际登录安装设备，旧会话及整批恢复码由服务器撤销，绝不恢复家庭共享。
- 家庭争议：本人案件列表、详情、事实补充和一次申诉；实际配置的操作员且服务器能力
  为 true 才显示队列、受理、补充请求与两种有界决定。不是法律核验，也不恢复授权。
- 学习页：本人引导对话、授权来源选择、逐次完整外发预览与明确同意、
  引用 / 不确定性、明确揭示答案、纠正和删除。最多20轮，90天保留，模型调用共享每日40次。
  导师模型通过 `GET /learning/tutor/models` 发现并支持刷新；创建对话携带上次选择，历史会话恢复其
  `route_id`，切换经 `PUT /learning/tutor/sessions/{id}/model` 保存。上次选择按账号和 API 环境持久化，
  重启后用于新对话，历史会话仍以服务端路由为准。预览显示首选 Provider／模型，
  发送前同时核对路由与回答模式，回答 provenance 展示实际模型及 fallback 来源。
  当前本人错题暂定评估显示原始图像、OCR 来源 / 模拟 / 未知限制，必须先编辑核对并确认文字；
  用户声明步骤量规、AI 暂定逐步评分与本人手动决定分开。口述 / 实验 / 实践仅人工检查清单，
  不录音，不宣称专家评阅或认证掌握。敏感内容只在内存，后台 / 关闭 / 账号环境变化清除。
- 朗读：新增 `flutter_tts: ^4.2.3`（锁定 4.2.5），使用 Android / Apple / Windows 等平台引擎，
  明确选择可见材料 / 对话文本、停止和慢速默认；不读取隐藏答案或密码，不使用麦克风。
  无引擎或不支持的平台（含 Linux 插件缺失）明确退回可读文本；后台、页面被新路由覆盖、清除与账号环境变化停止。
  返回原页面不自动恢复朗读，切换期间尚未完成的语音初始化也不能继续播放旧文本。
- 必要材料事件须另外明确接受 `material-open-v1`，既有分析开启不自动同意。
  仅在个人材料实际打开且已显示后收集 `material.opened`，不用于证明注意力或掌握。
  内存队列最多100条 / 24小时、稳定 UUID、每批20条、原同意 revision 和实际安装设备；
  临时失败保留，4xx（429除外）/ 同意失效 / 关闭 / 删除 / 账号环境变化丢弃，不影响学习。
  可查看本人事件与下一页。手动学习会话完全独立；「切换任务」确认后暂停，须本人明确继续。

本批只执行依赖清单变更后的 `flutter pub get --no-example` 及 Dart 格式化。
上文历史通过数量不代表本批已验证；测试、分析、构建和物理设备验证统一等待父任务最终阶段：
```sh
cd clients/flutter
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub
flutter build ios --simulator --no-pub
flutter build macos --debug --no-pub
flutter build linux --debug --no-pub
```
Windows 构建和平台语音包 / 中文语音的可用性须在对应系统实际验证。Linux 无 `flutter_tts` 平台实现，朗读会明确退回可选中文本。


# K12 竞赛与授权题库

主导航「竞赛」提供轨道、授权题库、投稿审核和审核资格登记。题库支持按学科/轨道筛选、选题或整卷练习、显式展开答案、受保护图片、多小问与代码块。投稿可添加多小问并组卷，保存后仍为草稿，必须由其他具备范围的审核人发布。

BANK 套卷复用既有练习答题、草稿、加权成绩和转错题流程；`bank_*` 同步实体与竞赛 catalog 在 Drift/InMemory 本地库中保留。班级整卷作业由学生单独授权教师查看作答，教师按 `attempt_id` 和评分版本处理人工分，撤回后立即阻止后续读取。信息学仅展示笔试题，不执行代码。所有加入、投稿、审核、分享和评分操作仅在线执行。
