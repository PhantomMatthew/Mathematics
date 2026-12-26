# 跨端教材导入

## 功能范围

Apple 原生、Flutter 和 Kotlin 客户端的“资料库”均提供独立教材页，并保留原有笔记与档案工作区。当前支持：

- PDF、Markdown（`.md`、`.markdown`）和纯文本（`.txt`、`.text`）。
- JPG/JPEG、PNG、HEIC/HEIF、WebP、GIF、BMP、TIFF 图片。
- 多文件导入、阅读、关键词检索、删除及重启后恢复。
- PDF 分页阅读、文本选择、图片原图展示；图片 OCR 文本用于检索。
- 原文件、提取文本和教材清单按 API 环境及账号隔离并持久化；登出、注销和换号时取消旧任务并清理目录。
- 单文件上限 200 MiB、单图片上限 25 MiB、单 PDF 上限 500 页；PDF 按页懒加载，OCR/PDF 外部调用限 60 秒并支持取消。
- 清单采用进程内串行、跨进程锁和备份恢复；保存、删除失败会显示并回滚，避免成功假象和敏感文件残留。
- AI 导师仅使用本人显式选择的段落，经既有预览与确认后发送，不自动外发整份教材。

## 端内实现

| 客户端 | 共享实现 | PDF 与 OCR | 本机存储 |
|---|---|---|---|
| Apple | `clients/ios/App/SharedApp/Exercitare/ExercitareLibraryImport.swift`、`ExercitareStore+Learn.swift` | PDFKit、Vision | Application Support 下的 `Exercitare/imported-library.json`；换号和登出时删除清单及原图数据 |
| Flutter | `clients/flutter/lib/features/library/textbook_library.dart`、`textbook_library_page.dart` | `printing` 单页渲染；Apple 使用 PDFKit/Vision，Android 使用 PDFBox/ML Kit，Windows/Linux 使用 `pdftotext`/`tesseract` | 应用支持目录 `textbooks/<账号作用域>/library.json` 及按 UUID 命名的原文件 |
| Kotlin | `clients/android/shared/src/commonMain/kotlin/com/exercitare/shared/textbook/`、`ui/TextbookLibraryWorkspace.kt` | Android/Desktop 使用 PDFBox；Android 使用 ML Kit，Desktop 使用 `tesseract` | Android 应用私有目录 `files/textbooks/<账号作用域>`；Desktop 为 `~/.exercitare/textbooks/<账号作用域>` |

Apple macOS 的 Debug 与 Release 均在 `clients/ios/project.yml` 配置为 `arm64 + x86_64` 通用二进制，构建说明见 `clients/ios/README.md`。

## 桌面工具依赖

Windows 和 Linux 的 Flutter、Kotlin 客户端需要系统可执行文件：

- `pdftotext`：提取 PDF 文字。
- `tesseract`：提取图片文字，并安装 `chi_sim` 中文语言包。

OCR 工具或某种图片解码能力不可用时，已导入的原文件和教材清单仍保留；界面提供相应的读取失败提示。

## 验证记录

2026-12-20 的自动化验证：

- Flutter：静态分析通过，365 项测试通过、1 项跳过；iOS 模拟器和 macOS 无签名构建通过。
- Kotlin：JVM 全量测试通过；9 项教材专项测试及 Android Host 教材测试通过；Android `assembleDebug`、`lintDebug` 和 Desktop 编译通过。
- Apple：macOS 58 项测试通过、5 项条件跳过，iOS 模拟器 5 项通过、1 项条件跳过；通用 Debug/Release 二进制均经 `lipo` 确认包含 `x86_64`、`arm64`。
- 风险回归覆盖超限文件、PDF 页数、并发导入、清单备份恢复、删除失败回滚、损坏清单和迟到导入失效。

平台验收边界：

- Flutter APK 构建仍受 `flutter_tts` 与 AGP 9 的上游兼容问题阻断；Kotlin 原生 Android APK 构建通过。
- Android Host 全量测试另有 9 个 `FamilyModelTest` 失败，教材相关用例单独运行通过。
- Windows、Linux 安装包、桌面 OCR 和各平台真实设备交互需在对应系统上验收。
