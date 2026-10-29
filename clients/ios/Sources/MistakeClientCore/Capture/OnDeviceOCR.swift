import Foundation

/// 端侧文字识别（Vision 实现见 App 层 SharedApp/OnDeviceTextRecognizer.swift，
/// iOS 16 / macOS 13+ 双端可用）。
///
/// 定位：选图/拍照后、服务端 OCR 返回前的即时纯文字预览——
/// 只作预览，不写本地库、不进同步 payload；服务端 OCR（Mathpix/PaddleOCR，
/// 含公式 LaTeX）才是权威结果，DONE 后预览隐藏。
public protocol OnDeviceTextRecognizing: Sendable {
    /// 识别图片中的纯文字（无公式 LaTeX 能力）；失败抛错，UI 静默降级为无预览
    func recognizeText(in imageData: Data) async throws -> String
}

/// 端侧预览展示规则（纯逻辑，可单测）
public enum OnDevicePreview {
    /// 仅当有预览文本且服务端 OCR 未完成时展示；DONE 后一律以服务端结果为准
    /// （ocrStatus 为 nil = 尚未上传落库，同样展示预览）
    public static func shouldShow(previewText: String, ocrStatus: OCRStatus?) -> Bool {
        !previewText.isEmpty && ocrStatus != .done
    }
}
