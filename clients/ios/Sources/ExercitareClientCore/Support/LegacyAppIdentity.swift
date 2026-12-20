import Foundation

/// 更名前的应用身份，仅用于读取并迁移现有用户数据。
public enum LegacyAppIdentity {
    public static let bundleIdentifiers = [
        "com.phantommatthew.mistake.ios",
        "com.phantommatthew.mistake.macos",
    ]
    public static let keychainServices = bundleIdentifiers + ["com.mathmistake.tokens"]
    public static let deviceIDKey = "com.mathmistake.device-id"
    public static let refreshTaskIdentifier = "com.phantommatthew.mistake.sync"
    public static let learningDirectory = "MathMistakesLearning"
}
