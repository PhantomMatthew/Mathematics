#if canImport(VisionKit)
import SwiftUI
import VisionKit

/// 拍照扫描（录入页「拍照扫描」入口，iOS 专属；macOS 无相机保持图片导入）。
///
/// VNDocumentCameraViewController 文档相机：边缘检测 + 透视校正由系统自带（iOS 13+）。
/// 扫描结果按页转 JPEG，逐页走既有上传管线（多页拼接不做）。
struct DocumentScannerView: UIViewControllerRepresentable {
    /// 完成回调：全部页面的 JPEG 数据；空数组 = 用户取消或扫描失败
    let onFinish: ([Data]) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let onFinish: ([Data]) -> Void

        init(onFinish: @escaping ([Data]) -> Void) {
            self.onFinish = onFinish
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            let pages = (0..<scan.pageCount).compactMap {
                scan.imageOfPage(at: $0).jpegData(compressionQuality: 0.9)
            }
            onFinish(pages)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onFinish([])
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFailWithError error: Error
        ) {
            onFinish([])
        }
    }
}
#endif
