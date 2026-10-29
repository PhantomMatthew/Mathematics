# 数学错题 Flutter 客户端

`clients/flutter/` 是独立于现有 Swift、Kotlin 实现的并行跨平台客户端，目标平台为 iOS、Android、macOS 和 Windows。它直接复用仓库的 REST 契约、同步协议和复习算法测试规格，不与原生客户端共享端内代码。

## 当前功能

- 手机号短信登录、安全令牌存储、启动时恢复会话，以及 access token 失效后的刷新。
- 学科、知识点和知识脉络目录同步；服务端权威 overlay、知识树、知识点详情、前后置 lineage 与薄弱诊断，离线时明确标注本地近似降级。
- 错题离线新建、编辑和删除，Drift/SQLite 本地库作为界面数据源；完整详情、题干 LaTeX/我的答案、知识点与标签关联编辑。
- 自定义标签增删改与系统预置只读、本地题干/解析搜索及学科/知识点/标签/掌握度组合筛选。
- 冲突前历史版本只读展示；死信 mutation 失败原因持久化、显式重试与丢弃（v1→v2 数据库迁移保留旧数据）。
- 移动端拍照/相册与桌面文件选择，图片解码校验、缩放和压缩；STS 上传、OCR 轮询、确认编辑与放弃。图片上传和识别需要联网，不宣称支持离线图片上传。
- MANUAL/KP/SMART 在线组卷、逐题计时与倒计时交卷、LLM 判分中状态、成绩单、转错题与题目举报；practice_data 四类实体本地只读缓存。
- `user_data`、`review_data`、`practice_data`、`catalog` 增量 push/pull，本地变更防抖同步及应用恢复前台时补同步；跨 isolate 同步通过 SQLite 租约锁互斥，登出取消并等待旧同步收尾。
- 今日复习队列、本地 SM-2 简化版评分、复习记录离线保存并上行。
- 设置页手动同步与死信管理；登出时清理账号数据和凭证，保留设备 ID。
- 统计总览、薄弱知识点与新增/复习/掌握趋势分析。
- 错题本/再测试卷 PDF 在线导出：学科、知识点、掌握度和日期筛选，附答案/乱序选项，历史分页、有界状态轮询，以及预签名下载链接打开；local-dev 文件路径仅显示文本。
- 错题、复习、练习及知识点详情的 LaTeX 原生公式渲染。
- 窄屏导航与宽屏双栏/侧边导航响应式布局。
- iOS/Android Firebase 推送、令牌注册与刷新、登录后补报、前台/后台本地通知，以及收到消息后的同步；data-only 消息在独立 isolate 中处理。
- Workmanager 有网约束周期同步，后台 isolate 独立打开并关闭 Drift 数据库；macOS/Windows 不启用移动推送或该周期任务。

Firebase 配置属于部署输入：Android 将 `google-services.json` 放到 `android/app/`，iOS 配置 `GoogleService-Info.plist`、签名与 APNs 凭证。配置缺失时推送停用并记录错误，离线功能仍可使用；平台收发和后台任务需另行验收。

## 环境要求

- Flutter 3.47.8、Dart 3.13.7。
- Android：JDK 25（已验证 Temurin 25.0.4.1）、Gradle 9.1.0、Android Gradle Plugin 9.0.1、Kotlin Gradle Plugin 2.3.20（AGP built-in Kotlin）；应用的 Java/Kotlin 编译目标仍为 11。Android SDK 36（compileSdk）、NDK 27.0.12077973；最低 Android API 24（Flutter 3.47.8 默认值）。
- Apple：iOS 16+/macOS 13+ 的工程配置已就绪，插件构建还需要可用的 CocoaPods。
- Windows：需要在 Windows 主机上安装 Flutter 桌面构建依赖并验证，macOS 不能交叉构建 Windows 安装包。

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

当前实测基线：格式和静态分析无问题，139 项单元/Widget 测试全绿，devstack 八步冒烟全绿；JDK 25 下 Android debug APK、Android lint 与 `make flutter-apk` 通过，iOS 模拟器构建通过。

Android 构建仍会显示 Firebase Core、Workmanager 的旧 KGP 迁移警告，以及 NDK 27 与插件建议 NDK 28.2 的版本提示；本次未因此扩大依赖或 NDK 升级。后续 Flutter/AGP 大版本升级前需处理相关兼容警告。

Apple 应用构建依赖 CocoaPods；Windows 构建必须在 Windows 环境验证。签名发布、真机推送收发和后台任务时机仍需平台验收，不能将构建成功等同于发布验收完成。
