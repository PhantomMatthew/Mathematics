import Cocoa
import FlutterMacOS
import ImageIO
import PDFKit
import Vision

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let channel = FlutterMethodChannel(name: "exercitare/textbook_ocr", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { call, result in
      if call.method == "pdfPageCount", let arguments = call.arguments as? [String: Any],
         let path = arguments["path"] as? String {
        result(PDFDocument(url: URL(fileURLWithPath: path))?.pageCount ?? 0)
        return
      }
      guard let bytes = call.arguments as? [String: Any],
            let data = (bytes["bytes"] as? FlutterStandardTypedData)?.data else {
        result(FlutterMethodNotImplemented)
        return
      }
      if call.method == "extractPdf" {
        DispatchQueue.global(qos: .userInitiated).async {
          guard let document = PDFDocument(data: data) else {
            result(FlutterError(code: "INVALID_PDF", message: "无法打开 PDF", details: nil))
            return
          }
          result(document.string ?? "")
        }
        return
      }
      guard call.method == "recognize" else {
        result(FlutterMethodNotImplemented)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
          result(FlutterError(code: "INVALID_IMAGE", message: "无法解码图片", details: nil))
          return
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        do {
          try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
          let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
          result(text)
        } catch {
          result(FlutterError(code: "OCR_FAILED", message: error.localizedDescription, details: nil))
        }
      }
    }

    super.awakeFromNib()
  }
}
