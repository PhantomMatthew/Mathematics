import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 头像：压缩（最长边 ≤512、JPEG、≤1MB）与上传流程（STS → PUT → PATCH avatar_key）。
public enum AvatarImage {
    public static let maxSide = 512
    public static let maxBytes = 1_048_576

    public enum AvatarError: Error, Equatable {
        case unreadableImage
        case encodingFailed
        case tooLarge
    }

    public static func prepareJPEG(data: Data, maxSide: Int = AvatarImage.maxSide,
                                   maxBytes: Int = AvatarImage.maxBytes) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw AvatarError.unreadableImage
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw AvatarError.unreadableImage
        }
        for quality in [0.85, 0.7, 0.5, 0.3] as [CGFloat] {
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(
                out, UTType.jpeg.identifier as CFString, 1, nil) else { throw AvatarError.encodingFailed }
            CGImageDestinationAddImage(dest, image, [
                kCGImageDestinationLossyCompressionQuality: quality,
            ] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw AvatarError.encodingFailed }
            if out.length <= maxBytes { return out as Data }
        }
        throw AvatarError.tooLarge
    }
}

/// 头像相关错误码 → 用户提示
public enum AvatarErrorMessages {
    public static func message(for error: Error) -> String {
        if let e = error as? AvatarImage.AvatarError {
            switch e {
            case .unreadableImage: return "无法读取该图片，请换一张"
            case .encodingFailed: return "图片处理失败，请重试"
            case .tooLarge: return "图片过大，请换一张"
            }
        }
        if let api = error as? APIClient.APIError {
            switch api {
            case .badRequest(let code, _):
                if let code, let text = codeMessages[code] { return text }
            case .serverError, .transport:
                return "头像服务暂不可用，请稍后重试"
            default:
                break
            }
        }
        return "头像上传失败，请稍后重试"
    }

    static let codeMessages: [String: String] = [
        "INVALID_AVATAR_KEY": "头像标识无效，请重新选择",
        "AVATAR_NOT_UPLOADED": "头像尚未上传成功，请重试",
        "AVATAR_TOO_LARGE": "头像超过 1MB，请换一张更小的图片",
        "AVATAR_BAD_TYPE": "仅支持 JPG、PNG、WebP 格式的头像",
        "UPSTREAM_ERROR": "头像服务暂不可用，请稍后重试",
    ]
}

public enum AvatarUploadStage: Equatable, Sendable {
    case requestingCredential, uploading, saving

    public var text: String {
        switch self {
        case .requestingCredential: return "准备上传…"
        case .uploading: return "正在上传…"
        case .saving: return "正在保存…"
        }
    }
}

extension APIClient {
    /// 上传头像并绑定到账号。`data` 须已压缩（jpeg/png/webp，≤1MB）。
    public func uploadAvatar(
        data: Data, fileExt: String = "jpg",
        progress: (@Sendable (AvatarUploadStage) -> Void)? = nil
    ) async throws -> User {
        let ext = fileExt.lowercased()
        guard ["jpg", "png", "webp"].contains(ext) else {
            throw APIError.badRequest(code: "AVATAR_BAD_TYPE", message: nil)
        }
        progress?(.requestingCredential)
        let sts = try await requestSTS(purpose: "avatar", fileExt: ext)
        if let max = sts.maxBytes, data.count > max {
            throw APIError.badRequest(code: "AVATAR_TOO_LARGE", message: nil)
        }
        guard let url = URL(string: sts.credential.url) else {
            throw APIError.badRequest(code: "INVALID_AVATAR_KEY", message: nil)
        }
        progress?(.uploading)
        let type = sts.contentType ?? (ext == "jpg" ? "image/jpeg" : "image/\(ext)")
        try await uploadToSTS(url: url, data: data, contentType: type)
        progress?(.saving)
        return try await setAvatar(key: sts.objectKey)
    }

    public func clearAvatar() async throws -> User {
        try await setAvatar(key: "")
    }
}
