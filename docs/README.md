# Exercitare 文档索引

根目录 `README.md` 提供项目入口，`AGENTS.md` 提供开发约定；专题文档统一维护在本目录。

## 架构与契约

- [ARCHITECTURE.md](ARCHITECTURE.md)：微服务、数据归属、客户端、复习引擎、LLM 网关与同步架构。
- [SYNC_PROTOCOL.md](SYNC_PROTOCOL.md)：离线同步报文、游标、冲突裁决和版本兼容规则。
- [SEED_FORMAT.md](SEED_FORMAT.md)：课程与知识点的内容源格式、审核和导入流程。
- [../openapi.yaml](../openapi.yaml)：客户端 REST/JSON 契约。
- [../review_algorithm_test_cases.json](../review_algorithm_test_cases.json)：跨端复习算法规格。

## 规划与评审

- [K12_LEARNING_ASSISTANT_PLAN.md](K12_LEARNING_ASSISTANT_PLAN.md)：学习辅助规划和隐私边界。
- [K12_PENDING_TASKS.md](K12_PENDING_TASKS.md)：外部验收、专业内容和运营待办。
- [CODE_REVIEW_2026-10-28.md](CODE_REVIEW_2026-10-28.md)：2026-10-28 代码评审。
- [CODE_QUALITY_REVIEW_2026-10-31.md](CODE_QUALITY_REVIEW_2026-10-31.md)：2026-10-31 代码质量评审。
- [remains.md](remains.md)：近期功能需求及完成记录。

## 功能与客户端

- [MNEMONIC_LEARNING_AID_PLAN.md](MNEMONIC_LEARNING_AID_PLAN.md)：知识点助记的内容治理、AI 生成、主动回忆、应用验证与分阶段实施设计。
- [TEXTBOOK_IMPORT.md](TEXTBOOK_IMPORT.md)：Apple、Flutter、Kotlin 的教材导入、阅读、OCR 和持久化。
- [Apple 客户端](../clients/ios/README.md)：SwiftUI、XcodeGen、通用 macOS 二进制和平台构建。
- [Kotlin 客户端](../clients/android/README.md)：Android 与 Compose Desktop。
- [Flutter 客户端](../clients/flutter/README.md)：iOS、Android、macOS、Windows、Linux。

## 数据与发布

- [数据库迁移约定](../db/migrations/README.md)
- [生产部署清单](../deploy/PRODUCTION.md)
