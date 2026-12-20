// swift-tools-version: 6.0
import PackageDescription

// 错题整理 App —— iOS / macOS 客户端核心库
//
// ExercitareClientCore 是跨平台（iOS + macOS）的核心层：
//   Models / ReviewEngine（复习算法）/ APIClient（REST）/ SyncEngine（同步状态机）
//   / GRDBLocalStore（SQLite 持久化）/ AuthSession（Keychain token + 刷新）
// 唯一第三方依赖：GRDB.swift（SQLite 封装）。
//
// 本地存储选型说明：正式实现采用 GRDB（SQLite，schema 与四端一致，见 ARCHITECTURE.md §4.4），
// CoreData 不利于跨端 schema 对齐，不推荐。LocalStore 协议仍可注入内存实现用于测试。
let package = Package(
    name: "ExercitareClient",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(name: "ExercitareClientCore", targets: ["ExercitareClientCore"]),
    ],
    dependencies: [
        // GRDB：SQLite 本地库（SSOT，SYNC_PROTOCOL.md §1）。最新稳定版 7.9.0。
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.9.0"),
    ],
    targets: [
        .target(
            name: "ExercitareClientCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Sources/ExercitareClientCore"
        ),
        .testTarget(
            name: "ExercitareClientCoreTests",
            dependencies: [
                "ExercitareClientCore",
                // GRDBLocalStore 用例直接查 sqlite 验证落库结果
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Tests/ExercitareClientCoreTests",
            // 跨端一致性测试用例（spec v1.0），与仓库根 review_algorithm_test_cases.json 保持一致。
            // 规则变更必须先改仓库根的 JSON 并 bump spec_version，再同步此副本。
            resources: [.copy("Resources/review_algorithm_test_cases.json")]
        ),
    ],
    // 说明：暂用 Swift 5 语言模式。
    // 原因：URLSession 等 Foundation API 在 Swift 6 严格并发检查下会产生大量
    // Sendable 警告（在 swift-tools 6.0 下默认视为错误风险）。骨架阶段先以
    // v5 模式保证可编译；actor/Sendable 语义在本包内已按 Swift 6 约束设计，
    // 后续切到 .v6 时仅需清理少量标注。
    swiftLanguageModes: [.v5]
)
