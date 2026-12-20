import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import ExercitareClientCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// PDFView 的跨平台包装
struct PDFKitView: View {
    let document: PDFDocument

    var body: some View { PDFKitRepresentable(document: document) }
}

#if os(iOS)
private struct PDFKitRepresentable: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}
#else
private struct PDFKitRepresentable: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}
#endif

/// 「存储到文件」用的只读 PDF 文档
struct PDFFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

enum PDFPrinter {
    /// iOS：UIPrintInteractionController；macOS：NSPrintOperation
    @MainActor
    static func printPDF(at url: URL, jobName: String) {
        #if os(iOS)
        guard UIPrintInteractionController.canPrint(url) else { return }
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = jobName
        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.printingItem = url
        controller.present(animated: true, completionHandler: nil)
        #else
        guard let document = PDFDocument(url: url),
              let operation = document.printOperation(for: NSPrintInfo.shared, scalingMode: .pageScaleDownToFit, autoRotate: true)
        else { return }
        operation.jobTitle = jobName
        operation.run()
        #endif
    }
}

@MainActor
final class PDFPreviewViewModel: ObservableObject {
    @Published private(set) var state = ExportDownloadState.idle
    @Published private(set) var document: PDFDocument?
    let job: ExportJob
    private let service: ExportService
    private let session: URLSession

    init(job: ExportJob, service: ExportService, session: URLSession = .shared) {
        self.job = job
        self.service = service
        self.session = session
    }

    var title: String {
        job.type == .retestPaper ? "再测试卷" : "错题本"
    }

    /// 下载（链接过期时刷新任务重试一次）并载入 PDFDocument
    func load() {
        guard !state.isBusy else { return }
        state = state.reduce(.start)
        let job = job
        let service = service
        let session = session
        Task {
            do {
                let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("exports", isDirectory: true)
                let file = try await ExportPDFDownloader.downloadRefreshingOnExpiry(
                    job: job, to: directory, session: session
                ) { id in try await service.job(id: id) }
                guard let doc = PDFDocument(url: file) else { throw ExportDownloadError.invalidPDF }
                document = doc
                state = state.reduce(.succeeded(file))
            } catch let error as ExportDownloadError {
                state = state.reduce(.failed(error))
            } catch {
                state = state.reduce(.failed(.network(error.localizedDescription)))
            }
        }
    }
}

struct PDFPreviewScreen: View {
    @StateObject private var vm: PDFPreviewViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false

    init(job: ExportJob, service: ExportService) {
        _vm = StateObject(wrappedValue: PDFPreviewViewModel(job: job, service: service))
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(vm.title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                    if case .ready(let url) = vm.state {
                        ToolbarItemGroup(placement: .primaryAction) {
                            ShareLink(item: url)
                            Button { saving = true } label: { Label("存储", systemImage: "square.and.arrow.down") }
                            Button { PDFPrinter.printPDF(at: url, jobName: vm.title) } label: {
                                Label("打印", systemImage: "printer")
                            }
                        }
                    }
                }
                .fileExporter(
                    isPresented: $saving,
                    document: readyData.map(PDFFileDocument.init(data:)),
                    contentType: .pdf,
                    defaultFilename: vm.title
                ) { _ in }
        }
        .onAppear { vm.load() }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 640)
        #endif
    }

    private var readyData: Data? {
        guard case .ready(let url) = vm.state else { return nil }
        return try? Data(contentsOf: url)
    }

    @ViewBuilder
    private var content: some View {
        switch vm.state {
        case .idle, .downloading:
            VStack(spacing: 12) {
                ProgressView()
                Text("正在下载…").font(.callout).foregroundStyle(.secondary)
            }
        case .failed(let error):
            EmptyStateView(title: "无法预览", systemImage: "exclamationmark.triangle",
                           description: error.localizedDescription) {
                if case .localPath = error {
                    EmptyView()
                } else {
                    Button("重试") { vm.load() }.buttonStyle(.borderedProminent)
                }
            }
        case .ready:
            if let document = vm.document {
                PDFKitView(document: document)
            }
        }
    }
}
