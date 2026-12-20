import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ExercitareClientCore

/// 端侧 OCR 预览规则 + 上传前压缩（ImageCompressor，服务端限制 ≤500KB）用例。
struct OnDeviceOCRTests {

    // MARK: - 端侧预览展示规则（服务端权威：DONE 后隐藏）

    @Test("预览文本为空时不展示")
    func hiddenWhenEmpty() {
        #expect(!OnDevicePreview.shouldShow(previewText: "", ocrStatus: nil))
        #expect(!OnDevicePreview.shouldShow(previewText: "", ocrStatus: .recognizing))
    }

    @Test("未上传 / 待识别 / 识别中 / 失败时展示预览")
    func shownUntilServerDone() {
        #expect(OnDevicePreview.shouldShow(previewText: "x²-2x", ocrStatus: nil))
        #expect(OnDevicePreview.shouldShow(previewText: "x²-2x", ocrStatus: OCRStatus.none))
        #expect(OnDevicePreview.shouldShow(previewText: "x²-2x", ocrStatus: .recognizing))
        #expect(OnDevicePreview.shouldShow(previewText: "x²-2x", ocrStatus: .failed))
    }

    @Test("服务端 DONE 后预览隐藏（以服务端权威结果为准）")
    func hiddenAfterServerDone() {
        #expect(!OnDevicePreview.shouldShow(previewText: "x²-2x", ocrStatus: .done))
    }

    // MARK: - 上传前压缩（≤500KB，JPEG 逐级降质 + 分辨率收缩兜底）

    @Test("超限大图压缩后 ≤500KB 且可解码为 JPEG")
    func compressesLargeImageBelowLimit() throws {
        let png = try makeNoisyPNG(pixelSize: 2000)
        // 噪点 PNG 几乎不可压缩，必须确实超限（否则用例无意义）
        #expect(png.count > ImageCompressor.maxBytes)

        let compressed = try ImageCompressor.compressToJPEG(data: png)

        #expect(compressed.count <= ImageCompressor.maxBytes)
        // JPEG SOI 魔数 + ImageIO 可解码
        #expect(compressed.starts(with: [0xFF, 0xD8]))
        let source = CGImageSourceCreateWithData(compressed as CFData, nil)
        #expect(source != nil)
        #expect(CGImageSourceCreateImageAtIndex(source!, 0, nil) != nil)
    }

    @Test("无法解码的数据抛 unreadableImage")
    func rejectsUnreadableData() {
        let garbage = Data("not an image".utf8)
        #expect(throws: ImageCompressor.CompressorError.unreadableImage) {
            _ = try ImageCompressor.compressToJPEG(data: garbage)
        }
    }

    /// 生成逐像素随机噪点 PNG（噪点不可压缩，保证原图 > 500KB，走得到降质/缩分辨率路径）
    private func makeNoisyPNG(pixelSize: Int) throws -> Data {
        var rng = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 0, count: pixelSize * pixelSize * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = UInt8.random(in: 0...255, using: &rng)
            pixels[i + 1] = UInt8.random(in: 0...255, using: &rng)
            pixels[i + 2] = UInt8.random(in: 0...255, using: &rng)
            pixels[i + 3] = 255
        }
        let pixelData = Data(pixels)
        let image = try #require(CGImage(
            width: pixelSize, height: pixelSize,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pixelSize * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: pixelData as CFData)!,
            decode: nil, shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
