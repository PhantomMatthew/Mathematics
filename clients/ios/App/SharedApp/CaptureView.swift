import SwiftUI
import ExercitareClientCore
#if os(iOS)
import PhotosUI
import UniformTypeIdentifiers
#if canImport(VisionKit)
import VisionKit
#endif
#else
import AppKit
import UniformTypeIdentifiers
#endif

/// 录入页（ARCHITECTURE.md §4.2 Capture 模块）。
///
/// 平台差异（§4.0/§4.4）：
/// - iOS：PhotosPicker 相册选图 + VisionKit 文档相机拍照扫描（边缘检测/透视校正系统自带）
/// - macOS：桌面端无相机，NSOpenPanel 图片导入
///
/// 完整链路：
/// 选图/拍照 → 端侧 Vision 文字识别即时预览（只作预览，不写库/不同步）
/// → 上传前压缩 ≤500KB（仅超限才 JPEG 重压缩）
/// → STS 直传对象存储（POST /uploads/sts → PUT credential.url）
/// → 本地错题落库 PENDING + mutation 入队（离线优先，SYNC_PROTOCOL.md §4.1）
/// → SyncEngine 上行 → 服务端 OCR（ocr_status: NONE→RECOGNIZING→DONE）经下行回写
/// （服务端 Mathpix/PaddleOCR 为权威结果，含公式 LaTeX）
/// → 确认/修正（POST /mistakes/{id}/confirm-ocr，在线动作，确认后服务端建复习计划）。
@MainActor
final class CaptureViewModel: ObservableObject {
    /// 待上传图片（选图后预览）
    @Published private(set) var imageData: Data?
    @Published private(set) var fileExt = "jpg"
    @Published private(set) var contentType = "image/jpeg"
    /// 本地已落库的错题（ocr_status 轮询对象；nil = 尚未上传）
    @Published private(set) var mistake: Mistake?
    @Published private(set) var isBusy = false
    /// OCR 识别出的题干（DONE 后可编辑，确认时随 content 上行）
    @Published var editedStem = ""
    @Published var errorMessage: String?
    @Published var noticeMessage: String?
    /// 本次录入已确认完成（展示收尾态，可继续录入下一题）
    @Published private(set) var finished = false
    /// 学科目录（KnowledgeService.forest()，catalog 下行后本地可读；空 = 未加载到）
    @Published private(set) var subjects: [SubjectTree] = []
    @Published private(set) var subjectsLoading = false
    /// 选中的学科（必选项；未加载到目录时上传禁用）
    @Published var subjectID: Int?
    /// 难度标注 1-5（默认中等 3；随 payload 同步，与 Android 端同一语义）
    @Published var difficulty = 3
    /// 端侧识别预览文本（只作预览：不写本地库、不进同步 payload；服务端 DONE 后隐藏）
    @Published private(set) var previewText = ""
    /// 端侧识别进行中（目标 <1s；失败静默降级为无预览）
    @Published private(set) var isRecognizingOnDevice = false
    @Published private(set) var batchPageNumber = 0
    @Published private(set) var batchPageCount = 0

    private let capture: CaptureService
    private let sync: SyncTriggerService
    private let knowledge: KnowledgeService
    private let onDeviceOCR: OnDeviceTextRecognizing
    /// 选图后的本地流水线（端侧识别 + 压缩；换图/重置时取消）
    private var pipelineTask: Task<Void, Never>?
    private var initializedSubject = false

    init(capture: CaptureService, sync: SyncTriggerService, knowledge: KnowledgeService, onDeviceOCR: OnDeviceTextRecognizing) {
        self.capture = capture
        self.sync = sync
        self.knowledge = knowledge
        self.onDeviceOCR = onDeviceOCR
        loadSubjects()
    }

    /// 加载学科目录（本地库，断网可用 §9.3）；加载成功后默认选中第一个学科
    func loadSubjects() {
        guard !subjectsLoading else { return }
        subjectsLoading = true
        Task {
            defer { subjectsLoading = false }
            do {
                let forest = try await knowledge.forest()
                subjects = forest
                if subjectID == nil && !initializedSubject {
                    subjectID = forest.first?.subject.id
                    initializedSubject = subjectID != nil
                } else if !forest.contains(where: { $0.subject.id == subjectID }) {
                    subjectID = nil
                    errorMessage = CatalogSelectionError.unavailableSubject.localizedDescription
                }
            } catch {
                errorMessage = "学科目录加载失败：\(error.localizedDescription)"
            }
        }
    }

    /// 加载失败后重试学科目录
    func retryLoadSubjects() {
        errorMessage = nil
        loadSubjects()
    }

    private var batchImages: [Data] = []

    /// 单图入口（iOS PhotosPicker / macOS NSOpenPanel）
    func didPickImage(data: Data, fileExt: String, contentType: String) {
        pipelineTask?.cancel()
        batchImages = []
        batchPageNumber = 0
        batchPageCount = 0
        loadPage(data: data, fileExt: fileExt, contentType: contentType)
    }

    /// VisionKit 多页扫描：每页独立上传、识别和确认
    func didPickImages(_ images: [Data]) {
        pipelineTask?.cancel()
        batchImages = images
        batchPageNumber = images.isEmpty ? 0 : 1
        batchPageCount = images.count
        clearCurrentPage()
        guard let first = images.first else { return }
        loadPage(data: first, fileExt: "jpg", contentType: "image/jpeg")
    }

    private func loadPage(data: Data, fileExt: String, contentType: String) {
        imageData = data
        self.fileExt = fileExt
        self.contentType = contentType
        mistake = nil
        finished = false
        editedStem = ""
        errorMessage = nil
        noticeMessage = nil
        previewText = ""
        startOnDevicePipeline(data: data)
    }

    /// 选图后的本地流水线：
    /// 1. 端侧 Vision 文字识别 → 即时预览（<1s 目标；失败静默降级，等服务端权威结果）
    /// 2. 上传前压缩 ≤500KB（仅超限才 JPEG 重压缩；未超限保留原格式）
    private func startOnDevicePipeline(data: Data) {
        pipelineTask?.cancel()
        isRecognizingOnDevice = true
        pipelineTask = Task {
            let text = try? await onDeviceOCR.recognizeText(in: data)
            guard !Task.isCancelled else { return }
            isRecognizingOnDevice = false
            previewText = text ?? ""

            if data.count > ImageCompressor.maxBytes {
                // 重压缩是 CPU 密集调用：非 detached（随外层取消），起止查取消
                let compressed = try? await ImageCompressor.compressToJPEGAsync(data: data)
                guard !Task.isCancelled, let compressed else { return }
                imageData = compressed
                fileExt = "jpg"
                contentType = "image/jpeg"
            }
        }
    }

    /// 上传并识别：STS 直传 → 本地落库 PENDING 入队 → 30s 防抖同步（§9.1）
    func resumeUploadedMistake(_ mistake: Mistake) {
        self.mistake = mistake
        self.subjectID = mistake.subjectID
        self.editedStem = mistake.content.stemText ?? ""
    }

    func uploadAndRecognize() {
        guard !isBusy, imageData != nil else { return }
        guard let subjectID else {
            errorMessage = "请先选择学科"
            return
        }
        isBusy = true
        errorMessage = nil
        Task {
            defer { isBusy = false }
            // 上传前必须等压缩 pipeline 收尾（大图重压缩在途时，
            // 直接读 imageData 会拿到未压缩原图，可能超 500KB 被服务端拒）
            await pipelineTask?.value
            guard !Task.isCancelled, let data = imageData else { return }
            do {
                let forest = try await knowledge.forest()
                subjects = forest
                guard forest.contains(where: { $0.subject.id == subjectID }) else {
                    self.subjectID = nil
                    throw CatalogSelectionError.unavailableSubject
                }
                let objectKey = try await capture.uploadImage(
                    data: data, fileExt: fileExt, contentType: contentType
                )
                let created = try await capture.createLocalMistake(
                    subjectID: subjectID, difficulty: difficulty, objectKey: objectKey
                )
                mistake = created
                syncEditedStemIfNeeded()
                noticeMessage = "已入队，联网后自动同步；服务端识别完成后可在此确认"
            } catch {
                errorMessage = "上传失败：\(error.localizedDescription)"
            }
        }
    }

    /// 刷新识别状态：立即同步一轮（上行 + 下行回写 OCR 结果）后重读本地库
    func refreshStatus() {
        guard !isBusy, let id = mistake?.id else { return }
        isBusy = true
        errorMessage = nil
        Task {
            defer { isBusy = false }
            await sync.syncNow()
            do {
                if let latest = try await capture.mistake(id: id) {
                    mistake = latest
                    syncEditedStemIfNeeded()
                }
            } catch {
                errorMessage = "刷新失败：\(error.localizedDescription)"
            }
        }
    }

    /// 确认/放弃 OCR 结果（在线动作；失败提示稍后重试，不落本地队列）
    func confirm(accepted: Bool) {
        guard !isBusy, let current = mistake else { return }
        isBusy = true
        errorMessage = nil
        Task {
            defer { isBusy = false }
            do {
                var content = current.content
                content.stemText = editedStem
                let updated = try await capture.confirmOCR(
                    id: current.id, content: content,
                    kpIDs: current.kpIDs ?? [], accepted: accepted
                )
                mistake = updated
                finished = true
                noticeMessage = accepted ? "已确认，服务端将创建复习计划" : "已放弃本次识别结果"
            } catch {
                errorMessage = "确认失败（在线动作），请稍后重试：\(error.localizedDescription)"
            }
        }
    }

    /// 收尾后继续下一页；末页后恢复普通单图录入
    func reset() {
        clearCurrentPage()
        guard batchPageNumber > 0, batchPageNumber < batchPageCount else {
            batchImages = []
            batchPageNumber = 0
            batchPageCount = 0
            return
        }
        batchPageNumber += 1
        loadPage(
            data: batchImages[batchPageNumber - 1],
            fileExt: "jpg", contentType: "image/jpeg"
        )
    }

    private func clearCurrentPage() {
        pipelineTask?.cancel()
        pipelineTask = nil
        imageData = nil
        mistake = nil
        finished = false
        editedStem = ""
        previewText = ""
        isRecognizingOnDevice = false
        errorMessage = nil
        noticeMessage = nil
    }

    /// 首次观察到 DONE 时把识别出的题干填入编辑框（不覆盖用户已开始编辑的内容）
    private func syncEditedStemIfNeeded() {
        if mistake?.ocrStatus == .done, editedStem.isEmpty {
            editedStem = mistake?.content.stemText ?? ""
        }
    }
}

struct CaptureView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: CaptureViewModel?
    var initialMistake: Mistake?

    var body: some View {
        NavigationStack {
            Group {
                if let vm {
                    CaptureContent(vm: vm)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("录入")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink("整页裁切导入（在线）") { SheetImportView() }
                }
            }
        }
        .onAppear {
            if vm == nil {
                vm = CaptureViewModel(capture: env.capture, sync: env.sync,
                                      knowledge: env.knowledge, onDeviceOCR: env.onDeviceOCR)
                if let initialMistake { vm?.resumeUploadedMistake(initialMistake) }
            }
        }
    }
}

private struct CaptureContent: View {
    @ObservedObject var vm: CaptureViewModel
    #if os(iOS)
    @State private var pickedItem: PhotosPickerItem?
    #if canImport(VisionKit)
    @State private var showScanner = false
    #endif
    #endif

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if vm.batchPageCount > 0 {
                    HStack {
                        Label("第 \(vm.batchPageNumber)/\(vm.batchPageCount) 页，每页独立错题", systemImage: "doc.on.doc")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !vm.finished {
                            Button(vm.batchPageNumber < vm.batchPageCount ? "继续下一页" : "结束本批") {
                                vm.reset()
                            }
                            .font(.callout)
                            .disabled(vm.isBusy)
                        }
                    }
                    if vm.mistake != nil && !vm.finished {
                        Text("跳过仅停止当前编辑，已上传内容仍保留在错题库")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let data = vm.imageData {
                    preview(data)
                } else {
                    placeholder
                }

                if let mistake = vm.mistake {
                    ocrSection(mistake)
                } else {
                    pickerButtons.disabled(vm.isBusy)
                    metadataPickers
                    uploadButton
                }

                // 端侧识别预览：选图/拍照后即时给出纯文字预览（服务端 DONE 后隐藏，
                // 以其含公式 LaTeX 的权威结果为准；预览不写本地库、不进同步 payload）
                if vm.isRecognizingOnDevice && vm.previewText.isEmpty {
                    Label("端侧识别中…", systemImage: "text.viewfinder")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if OnDevicePreview.shouldShow(previewText: vm.previewText, ocrStatus: vm.mistake?.ocrStatus) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("端侧识别预览（公式以服务端识别为准）")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(vm.previewText)
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.secondary.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }

                if let notice = vm.noticeMessage {
                    Label(notice, systemImage: "checkmark.circle")
                        .font(.callout)
                        .foregroundStyle(.green)
                }
                if let error = vm.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .padding()
            // 宽屏（iPad 横屏/macOS）限宽居中
            .wideContentMaxWidth(640)
        }
    }

    // MARK: - 选图

    private var placeholder: some View {
        VStack(spacing: 12) {
            #if os(iOS)
            Image(systemName: "camera.viewfinder")
            #else
            Image(systemName: "photo.on.rectangle")
            #endif
            Text("选择错题图片，上传后自动识别题目与知识点")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .font(.title3)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    @ViewBuilder
    private func preview(_ data: Data) -> some View {
        #if os(iOS)
        if let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 280)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        #else
        if let nsImage = NSImage(data: data) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 280)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        #endif
    }

    @ViewBuilder
    private var pickerButtons: some View {
        #if os(iOS)
        #if canImport(VisionKit)
        // 拍照扫描：VisionKit 文档相机（边缘检测 + 透视校正系统自带，iOS 13+）。
        // 多页按顺序逐页走同一上传管线（多页拼接不做）。
        if VNDocumentCameraViewController.isSupported {
            Button {
                showScanner = true
            } label: {
                Label("拍照扫描", systemImage: "doc.text.viewfinder")
            }
            .buttonStyle(.bordered)
            .fullScreenCover(isPresented: $showScanner) {
                DocumentScannerView { pages in
                    showScanner = false
                    if !pages.isEmpty {
                        vm.didPickImages(pages)
                    }
                }
                .ignoresSafeArea()
            }
        }
        #endif
        PhotosPicker(selection: $pickedItem, matching: .images, photoLibrary: .shared()) {
            Label("从相册选择", systemImage: "photo.on.rectangle")
        }
        .buttonStyle(.borderedProminent)
        .onChange(of: pickedItem) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    let format = Self.inferFormat(of: newItem)
                    vm.didPickImage(data: data, fileExt: format.ext, contentType: format.contentType)
                } else {
                    vm.errorMessage = "图片读取失败，请换一张重试"
                }
                pickedItem = nil
            }
        }
        #else
        Button {
            pickFromDisk()
        } label: {
            Label("选择图片", systemImage: "photo.on.rectangle")
        }
        .buttonStyle(.borderedProminent)
        #endif
    }

    // MARK: - 学科 / 难度选择

    /// 学科（KnowledgeService.forest() 目录）+ 难度 1-5 标注。
    /// 目录未加载到时显示加载态/提示并禁用上传（学科为必填）。
    @ViewBuilder
    private var metadataPickers: some View {
        VStack(alignment: .leading, spacing: 12) {
            if vm.subjectsLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("加载学科目录…")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
            } else if vm.subjects.isEmpty {
                Label("学科目录未同步：请联网同步后重试", systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("重新加载学科目录") { vm.retryLoadSubjects() }
                    .buttonStyle(.bordered)
            } else {
                Picker("学科", selection: $vm.subjectID) {
                    ForEach(vm.subjects) { tree in
                        Text(tree.subject.name).tag(Int?.some(tree.subject.id))
                    }
                }
            }
            if !vm.subjects.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("难度")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker("难度", selection: $vm.difficulty) {
                        ForEach(1...5, id: \.self) { level in
                            Text("\(level)").tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var uploadButton: some View {
        Button {
            vm.uploadAndRecognize()
        } label: {
            if vm.isBusy {
                ProgressView()
            } else {
                Text("上传并识别")
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(vm.imageData == nil || vm.subjectID == nil || vm.isBusy)
    }

    // MARK: - OCR 状态与确认

    @ViewBuilder
    private func ocrSection(_ mistake: Mistake) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(ocrLabel(mistake.ocrStatus), systemImage: ocrIcon(mistake.ocrStatus))
                    .foregroundStyle(mistake.ocrStatus == .done ? .green : .secondary)
                Spacer()
                if !vm.finished {
                    Button {
                        vm.refreshStatus()
                    } label: {
                        if vm.isBusy {
                            ProgressView()
                        } else {
                            Text("刷新识别状态")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.isBusy)
                }
            }

            if mistake.ocrStatus == .done, !vm.finished {
                Text("识别结果（可修正后确认）")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextEditor(text: $vm.editedStem)
                    .frame(minHeight: 120)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.3))
                    )
                HStack(spacing: 12) {
                    Button("确认识别结果") { vm.confirm(accepted: true) }
                        .buttonStyle(.borderedProminent)
                        .disabled(vm.isBusy)
                    Button("放弃", role: .destructive) { vm.confirm(accepted: false) }
                        .buttonStyle(.bordered)
                        .disabled(vm.isBusy)
                }
            }

            if vm.finished {
                Button(vm.batchPageNumber < vm.batchPageCount ? "继续下一页" : "继续录入下一题") {
                    vm.reset()
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ocrLabel(_ status: OCRStatus?) -> String {
        switch status {
        case .done: return "识别完成"
        case .recognizing: return "识别中…（下拉刷新或点「刷新识别状态」）"
        case .failed: return "识别失败（可刷新重试）"
        default: return "待识别（已入队，等待同步上行）"
        }
    }

    private func ocrIcon(_ status: OCRStatus?) -> String {
        switch status {
        case .done: return "checkmark.circle"
        case .recognizing: return "text.viewfinder"
        case .failed: return "exclamationmark.triangle"
        default: return "clock"
        }
    }

    // MARK: - 平台选图

    #if os(iOS)
    /// 从 PhotosPickerItem 推断图片格式（file_ext 对齐 openapi.yaml /uploads/sts 枚举）
    private static func inferFormat(of item: PhotosPickerItem) -> (ext: String, contentType: String) {
        guard let utType = item.supportedContentTypes.first else {
            return ("jpg", "image/jpeg")
        }
        if utType.conforms(to: .png) { return ("png", "image/png") }
        if utType.conforms(to: .heic) { return ("heic", "image/heic") }
        // UTType.webP 系统声明需 iOS 17+，用扩展名兜底
        if utType.preferredFilenameExtension?.lowercased() == "webp" { return ("webp", "image/webp") }
        return ("jpg", "image/jpeg")
    }
    #else
    /// macOS 桌面端：NSOpenPanel 导入图片文件
    private func pickFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic, UTType(filenameExtension: "webp")]
            .compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            var ext = url.pathExtension.lowercased()
            if !["jpg", "jpeg", "png", "heic", "webp"].contains(ext) { ext = "jpg" }
            if ext == "jpeg" { ext = "jpg" }
            vm.didPickImage(data: data, fileExt: ext, contentType: Self.contentType(forExt: ext))
        } catch {
            vm.errorMessage = "图片读取失败：\(error.localizedDescription)"
        }
    }

    private static func contentType(forExt ext: String) -> String {
        switch ext {
        case "png": return "image/png"
        case "heic": return "image/heic"
        case "webp": return "image/webp"
        default: return "image/jpeg"
        }
    }
    #endif
}

#Preview {
    CaptureView().environmentObject(AppEnvironment.mock)
}
