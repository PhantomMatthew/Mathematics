import Foundation
#if canImport(os)
import os
#endif

/// 端内统一日志（§10 宽松路径的计数/告警落点）。
/// 生产走 os.Logger（Console.app 可按 subsystem 过滤）；无 os 模块的平台静默。
enum ClientLog {
    #if canImport(os)
    private static let logger = Logger(subsystem: "com.phantommatthew.exercitare.core", category: "core")
    #endif

    /// 宽松降级（跳过坏行、兜底裁决等）：不致命但必须可观测
    static func warning(_ message: String) {
        #if canImport(os)
        logger.warning("\(message, privacy: .public)")
        #endif
    }
}
