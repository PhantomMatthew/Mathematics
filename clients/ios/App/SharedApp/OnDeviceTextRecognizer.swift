import Foundation
import ImageIO
import Vision
import ExercitareClientCore

/// 端侧文字识别的 Vision 实现（iOS 16 / macOS 13+ 双端可用，无需平台隔离）。
///
/// VNRecognizeTextRequest：zh-Hans 优先 + en-US，.accurate + 语言校正。
/// 只识别纯文字（公式以服务端 Mathpix/PaddleOCR 结果为准）。识别结果用于
/// 录入页即时预览，以及本地图片教材的阅读辅助与关键词索引，不进同步 payload。
final class VisionTextRecognizer: OnDeviceTextRecognizing, @unchecked Sendable {
    enum RecognizerError: Error {
        /// 图片数据无法解码为 CGImage
        case unreadableImage
    }

    func recognizeText(in imageData: Data) async throws -> String {
        // perform 为同步阻塞调用（.accurate 一张图通常数百 ms），移到后台线程
        try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw RecognizerError.unreadableImage
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])
            // 每个文本块取置信度最高的候选，按块拼行
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n")
        }.value
    }
}
