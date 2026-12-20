import Foundation

public enum PushPlatform: String, Codable, CaseIterable, Sendable {
    case ios
    case android
    case macos
    case windows
}
