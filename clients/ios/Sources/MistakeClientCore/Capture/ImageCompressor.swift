import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 上传前图片压缩（服务端限制 ≤500KB，openapi.yaml /uploads/sts 的用途约束）。
///
/// 策略：JPEG 逐级降质重压缩；仍超限则等比缩小分辨率后再压；最终兜底返回
/// 最小档结果（尽力而为）。注意输出统一为 JPEG——PNG 透明度/HEIC 特效会丢失，
/// 调用方仅在原图超限时调用（未超限保留原格式直传）。
public enum ImageCompressor {
    /// 服务端上传大小上限（字节）
    public static let maxBytes = 500 * 1024

    public enum CompressorError: Error, Equatable {
        /// 图片数据无法解码
        case unreadableImage
        /// JPEG 重编码失败（极端情况兜底也失败）
        case encodingFailed
    }

    /// 异步入口（ViewModel 流水线用）：在调用方任务上下文执行并随其取消，
    /// 替代 Task.detached（detached 不继承取消，换图后旧压缩仍在跑）。
    /// 起止各查一次取消——压缩是 CPU 密集同步调用，中途无法打断。
    public static func compressToJPEGAsync(
        data: Data, maxBytes: Int = ImageCompressor.maxBytes
    ) async throws -> Data {
        try Task.checkCancellation()
        let result = try compressToJPEG(data: data, maxBytes: maxBytes)
        try Task.checkCancellation()
        return result
    }

    /// 压缩为 JPEG，目标 ≤maxBytes。输入为任意 ImageIO 可解码格式（jpeg/png/heic/webp）。
    public static func compressToJPEG(data: Data, maxBytes: Int = ImageCompressor.maxBytes) throws -> Data {        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CompressorError.unreadableImage
        }

        // 先逐级降质（不动分辨率，清晰度损失最小）
        for quality in [0.8, 0.6, 0.45, 0.3] {
            if let out = encodeJPEG(image, quality: quality), out.count <= maxBytes {
                return out
            }
        }
        // 降质仍超限：等比缩小分辨率后再压（每轮 0.75，至多 4 轮）
        var current = image
        for _ in 0..<4 {
            guard let scaled = scaleDown(current, factor: 0.75) else { break }
            current = scaled
            for quality in [0.7, 0.5, 0.35] {
                if let out = encodeJPEG(current, quality: quality), out.count <= maxBytes {
                    return out
                }
            }
        }
        // 兜底：返回最小档结果（可能仍略超限，交由服务端拒绝并提示）
        if let out = encodeJPEG(current, quality: 0.25) {
            return out
        }
        throw CompressorError.encodingFailed
    }

    /// JPEG 重编码（ImageIO；quality 0-1）
    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: quality,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// 等比缩小（RGB 位图上下文重采样）
    private static func scaleDown(_ image: CGImage, factor: CGFloat) -> CGImage? {
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
