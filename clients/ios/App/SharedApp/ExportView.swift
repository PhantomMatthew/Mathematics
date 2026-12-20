import SwiftUI
import ExercitareClientCore
/// 导出页（openapi.yaml /exports）：错题本/再测试卷 PDF。
///
/// 链路：创建（202 受理，PENDING）→ 2.5s 轮询 /exports/{id} 至 DONE/FAILED
/// → DONE 行「预览」：应用内下载 PDF（过期则刷新任务重试）并以 PDFKit 预览/分享/存储/打印。download_url 是对象存储预签名 GET
/// （1 小时有效），免 Bearer 直接打开——含 X-Amz-Signature 的 URL 带双鉴权
/// 会被 S3 拒（同 APIClient.uploadToSTS 的免鉴权先例），故不经 APIClient。
/// local dev 模式下 download_url 可能是服务器本地文件路径（非 http），
/// 此时显示路径文本提示而非打开。
@MainActor
final class ExportViewModel: ObservableObject {
    // 创建表单
    @Published var type: ExportType = .workbook
    /// 学科筛选（nil = 全部学科）；切换时会剪掉不属于该学科的知识点勾选
    @Published var subjectID: Int? {
        didSet { pruneKpSelection() }
    }
    /// 知识点筛选（空 = 不限；勾选父节点等价于整棵子树）
    @Published var selectedKpIDs: Set<Int64> = []
    /// 掌握度筛选（空 = 不限）
    @Published var selectedMastery: Set<Mastery> = []
    /// 日期范围开关（关 = 不限；date_from/date_to 按错题创建日期筛选）
    @Published var dateRangeEnabled = false
    @Published var dateFrom = Date()
    @Published var dateTo = Date()
    @Published var includeAnswers = false
    @Published var shuffle = true
    /// 学科列表（KnowledgeService.forest()，catalog 下行后本地可读；空 = 未加载到）
    @Published private(set) var subjects: [SubjectTree] = []
    @Published private(set) var subjectsLoaded = false

    // 历史列表
    @Published private(set) var jobs: [ExportJob] = []
    /// CursorPage 分页游标（nil = 没有更多）
    @Published private(set) var nextCursor: String?
    @Published var isCreating = false
    @Published var isLoading = false
    @Published var errorMessage: String?
    /// 提示（创建成功 / dev 模式本地路径展示）
    @Published var noticeMessage: String?
    /// 正在应用内预览的任务
    @Published var previewJob: ExportJob?

    private let service: ExportService
    private let knowledge: KnowledgeService
    /// 渲染中轮询间隔（秒）
    private let pollInterval: TimeInterval
    private var pollTasks: [UUID: Task<Void, Never>] = [:]

    init(service: ExportService, knowledge: KnowledgeService, pollInterval: TimeInterval = 2.5) {
        self.service = service
        self.knowledge = knowledge
        self.pollInterval = pollInterval
    }

    /// 首页加载：学科选项 + 历史首页；历史里未完成的任务恢复轮询（App 重启后）
    func load() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                subjects = try await knowledge.forest()
                subjectsLoaded = true
                let page = try await service.list(cursor: nil)
                jobs = page.items
                nextCursor = Self.nextCursor(from: page)
                for job in page.items where job.status?.isTerminal == false {
                    startPolling(jobID: job.id)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func refresh() async {
        do {
            let page = try await service.list(cursor: nil)
            jobs = page.items
            nextCursor = Self.nextCursor(from: page)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 分页加载更多
    func loadMore() {
        guard let cursor = nextCursor, !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let page = try await service.list(cursor: cursor)
                jobs.append(contentsOf: page.items)
                nextCursor = Self.nextCursor(from: page)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 创建导出任务：202 受理后插入历史顶部并开始轮询
    func create() {
        guard !isCreating else { return }
        isCreating = true
        errorMessage = nil
        noticeMessage = nil
        Task {
            defer { isCreating = false }
            do {
                let result = try await service.create(
                    type: type, filters: buildFilters(),
                    includeAnswers: includeAnswers, shuffle: shuffle, questionLimit: nil
                )
                noticeMessage = "已创建导出任务，渲染完成后可下载"
                startPolling(jobID: result.exportID)
                await refresh()
            } catch {
                errorMessage = "创建失败：\(error.localizedDescription)"
            }
        }
    }

    /// 组装筛选：空集合置 nil（缺省不限制）；掌握度按状态机固定序输出保证稳定
    func buildFilters() -> ExportFilters {
        var filters = ExportFilters(subjectID: subjectID)
        if !selectedKpIDs.isEmpty {
            filters.kpIDs = selectedKpIDs.sorted()
        }
        if !selectedMastery.isEmpty {
            filters.mastery = Self.masteryOrder.filter { selectedMastery.contains($0) }.map(\.rawValue)
        }
        if dateRangeEnabled {
            let to = max(dateFrom, dateTo)
            filters.dateFrom = ExportFilters.dayString(dateFrom)
            filters.dateTo = ExportFilters.dayString(to)
        }
        return filters
    }

    /// 掌握度展示/输出顺序（与状态机 UNMASTERED → REVIEWING → MASTERED 一致）
    static let masteryOrder: [Mastery] = [.unmastered, .reviewing, .mastered]

    /// 知识点树显示范围：选了学科只看该学科，否则全部学科
    var visibleTrees: [SubjectTree] {
        guard let subjectID else { return subjects }
        return subjects.filter { $0.subject.id == subjectID }
    }

    /// 学科切换后剪掉不在该学科树内的勾选（避免 subject_id 与 kp_ids 互相矛盾导出为空）
    private func pruneKpSelection() {
        guard let subjectID else { return }
        let valid = Self.collectKpIDs(in: subjects.filter { $0.subject.id == subjectID })
        selectedKpIDs.formIntersection(valid)
    }

    /// 收集若干学科树内的全部知识点 id
    private static func collectKpIDs(in trees: [SubjectTree]) -> Set<Int64> {
        var ids = Set<Int64>()
        var stack = trees.flatMap(\.roots)
        while let node = stack.popLast() {
            ids.insert(node.id)
            stack.append(contentsOf: node.children)
        }
        return ids
    }

    /// 预览：http(s) 预签名 URL 走应用内下载 + PDFKit 预览；
    /// 非 http（local dev 服务器本地路径）显示路径文本提示
    func open(_ job: ExportJob) {
        do {
            _ = try ExportPDFDownloader.resolveURL(job)
            previewJob = job
        } catch let error as ExportDownloadError {
            if case .localPath = error {
                noticeMessage = error.localizedDescription
            } else {
                errorMessage = error.localizedDescription
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stopPolling() {
        pollTasks.values.forEach { $0.cancel() }
        pollTasks.removeAll()
    }

    /// 回到页面时恢复未完成任务的轮询（切 tab 的 onDisappear 会 stopPolling）
    func resumePolling() {
        for job in jobs where job.status?.isTerminal == false {
            startPolling(jobID: job.id)
        }
    }

    /// 状态轮询：PENDING/RENDERING 每 2.5s 查询一次直到 DONE/FAILED
    private func startPolling(jobID: UUID) {
        guard pollTasks[jobID] == nil else { return }
        pollTasks[jobID] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    try await Task.sleep(nanoseconds: UInt64(self.pollInterval * 1_000_000_000))
                    try Task.checkCancellation()
                    let job = try await self.service.job(id: jobID)
                    if let index = self.jobs.firstIndex(where: { $0.id == jobID }) {
                        self.jobs[index] = job
                    } else {
                        self.jobs.insert(job, at: 0)
                    }
                    if job.status?.isTerminal ?? true { break }
                } catch is CancellationError {
                    break
                } catch {
                    // 单轮失败不致命：等下个间隔重试（429/5xx 已在 APIClient 内退避）
                }
            }
            self?.pollTasks[jobID] = nil
        }
    }

    private static func nextCursor(from page: ExportJobPage) -> String? {
        (page.hasMore ?? false) ? page.nextCursor : nil
    }
}

struct ExportView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: ExportViewModel?

    var body: some View {
        NavigationStack {
            Group {
                if let vm {
                    ExportContent(vm: vm)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("导出")
        }
        .onAppear {
            if vm == nil {
                let viewModel = ExportViewModel(service: env.export, knowledge: env.knowledge)
                vm = viewModel
                viewModel.load()
            } else {
                vm?.resumePolling()
            }
        }
        .onDisappear { vm?.stopPolling() }
    }
}

private struct ExportContent: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject var vm: ExportViewModel

    var body: some View {
        List {
            createSection
            historySection
        }
        .sheet(item: $vm.previewJob) { job in
            PDFPreviewScreen(job: job, service: env.export)
        }
        .refreshable { await vm.refresh() }
        // 宽屏限宽居中
        .wideContentMaxWidth()
    }

    // MARK: - 创建表单

    private var createSection: some View {
        Section("新建导出") {
            Picker("类型", selection: $vm.type) {
                Text("错题本（含解答）").tag(ExportType.workbook)
                Text("再测试卷（无答案）").tag(ExportType.retestPaper)
            }
            if vm.subjectsLoaded && vm.subjects.isEmpty {
                // catalog 尚未下行：筛选不可用但不阻塞导出（全部学科）
                Label("学科目录未同步，暂按全部学科导出", systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Picker("学科", selection: $vm.subjectID) {
                    Text("全部学科").tag(Int?.none)
                    ForEach(vm.subjects) { tree in
                        Text(tree.subject.name).tag(Int?.some(tree.subject.id))
                    }
                }
                kpFilter
            }
            masteryFilter
            dateRangeFilter
            Toggle("附答案", isOn: $vm.includeAnswers)
            Toggle("打乱题目顺序", isOn: $vm.shuffle)
            Button {
                vm.create()
            } label: {
                if vm.isCreating {
                    ProgressView()
                } else {
                    Text("创建导出任务")
                }
            }
            .disabled(vm.isCreating)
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
    }

    // MARK: - 知识点筛选（DisclosureGroup 树形多选；勾选父节点 = 整棵子树）

    private var kpFilter: some View {
        DisclosureGroup {
            ForEach(vm.visibleTrees) { tree in
                // 单学科（含已选学科）时省略学科一层分组
                if vm.visibleTrees.count == 1 {
                    ForEach(tree.roots) { node in
                        KpFilterRow(node: node, selected: $vm.selectedKpIDs)
                    }
                } else {
                    DisclosureGroup(tree.subject.name) {
                        ForEach(tree.roots) { node in
                            KpFilterRow(node: node, selected: $vm.selectedKpIDs)
                        }
                    }
                }
            }
        } label: {
            Text(vm.selectedKpIDs.isEmpty ? "知识点（不限）" : "知识点（已选 \(vm.selectedKpIDs.count)）")
        }
    }

    // MARK: - 掌握度筛选（多选 chips，空 = 不限；样式同错题列表的标签筛选 chips）

    private var masteryFilter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(vm.selectedMastery.isEmpty ? "掌握度（不限）" : "掌握度（已选 \(vm.selectedMastery.count)）")
                .font(.callout)
            HStack(spacing: 8) {
                ForEach(ExportViewModel.masteryOrder, id: \.self) { mastery in
                    let selected = vm.selectedMastery.contains(mastery)
                    Button {
                        if selected {
                            vm.selectedMastery.remove(mastery)
                        } else {
                            vm.selectedMastery.insert(mastery)
                        }
                    } label: {
                        Text(masteryLabel(mastery))
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(selected ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.12))
                            .foregroundStyle(selected ? Color.accentColor : Color.primary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func masteryLabel(_ mastery: Mastery) -> String {
        switch mastery {
        case .unmastered: return "未掌握"
        case .reviewing: return "复习中"
        case .mastered: return "已掌握"
        }
    }

    // MARK: - 日期范围筛选（关 = 不限；结束日期不早于起始日期）

    private var dateRangeFilter: some View {
        Group {
            Toggle("限定日期范围", isOn: $vm.dateRangeEnabled)
            if vm.dateRangeEnabled {
                DatePicker("起始日期", selection: $vm.dateFrom, displayedComponents: .date)
                DatePicker("结束日期", selection: $vm.dateTo, in: vm.dateFrom..., displayedComponents: .date)
            }
        }
    }

    // MARK: - 导出历史

    private var historySection: some View {
        Section("导出历史") {
            if vm.jobs.isEmpty && !vm.isLoading {
                Text("还没有导出记录")
                    .foregroundStyle(.secondary)
            }
            ForEach(vm.jobs) { job in
                ExportJobRow(job: job) {
                    vm.open(job)
                }
            }
            if vm.nextCursor != nil {
                Button("加载更多") { vm.loadMore() }
                    .disabled(vm.isLoading)
            }
        }
    }
}

private struct ExportJobRow: View {
    let job: ExportJob
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(typeLabel)
                    .font(.body)
                HStack(spacing: 8) {
                    if let created = job.createdAt {
                        Text(created, style: .date)
                    }
                    if let pages = job.pageCount {
                        Text("\(pages) 页")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            statusView
        }
        .padding(.vertical, 2)
    }

    private var typeLabel: String {
        switch job.type {
        case .workbook: return "错题本"
        case .retestPaper: return "再测试卷"
        case nil: return "导出"
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch job.status {
        case .pending, .rendering:
            HStack(spacing: 6) {
                ProgressView()
                Text(job.status == .rendering ? "渲染中" : "排队中")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        case .done:
            Button("预览", action: onOpen)
                .buttonStyle(.borderedProminent)
                .disabled(job.downloadURL?.isEmpty ?? true)
        case .failed:
            Text("失败")
                .font(.caption)
                .foregroundStyle(.red)
        case nil:
            EmptyView()
        }
    }
}

/// 知识点树形多选行（递归 DisclosureGroup）：点名称勾选/取消，父节点勾选等价于整棵子树
private struct KpFilterRow: View {
    let node: KnowledgeNode
    @Binding var selected: Set<Int64>

    var body: some View {
        if node.children.isEmpty {
            toggleLabel
        } else {
            DisclosureGroup {
                ForEach(node.children) { child in
                    KpFilterRow(node: child, selected: $selected)
                }
            } label: {
                toggleLabel
            }
        }
    }

    private var toggleLabel: some View {
        Button {
            toggle()
        } label: {
            HStack {
                Text(node.point.name)
                    .foregroundStyle(.primary)
                Spacer()
                if selected.contains(node.id) {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 勾选/取消自身及全部子孙（父节点语义 = 子树整体）
    private func toggle() {
        var ids: [Int64] = [node.id]
        var stack = node.children
        while let child = stack.popLast() {
            ids.append(child.id)
            stack.append(contentsOf: child.children)
        }
        if selected.contains(node.id) {
            selected.subtract(ids)
        } else {
            selected.formUnion(ids)
        }
    }
}

#Preview {
    ExportView().environmentObject(AppEnvironment.mock)
}
