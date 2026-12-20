import SwiftUI
import ExercitareClientCore

/// 练习页（ARCHITECTURE.md §4.2 Practice 模块：举一反三套卷）。
///
/// 接线要点：
/// - 全部走即时 REST（openapi.yaml /practice/*）：创建套卷 202 受理异步生成，
///   客户端按 2.5s 间隔轮询答题视图，READY/IN_PROGRESS 都视为可答题
///   （已知服务端行为：首次 GET 会使 READY→IN_PROGRESS）。
/// - 答题视图判分前不含答案/解析；交卷后主观题进 LLM 判分队列
///   （成绩单 is_correct=null 表示判分中，可手动刷新）。
/// - 答错变式题可一键转错题，经 sync 下行入本地库（SYNC_PROTOCOL.md §7）。
/// - 状态机：PracticeViewModel.stage 枚举管理 列表/答题/已交卷/成绩单 四态；
///   创建套卷为列表态上的 sheet。

// MARK: - 套卷列表 / 状态机

/// 练习页主状态机
enum PracticeStage: Equatable {
    /// 套卷列表
    case list
    /// 答题模式
    case answering(UUID)
    /// 已交卷（展示初步成绩，主观题可能仍在 LLM 判分）
    case submitted(UUID, PracticeSubmitResult)
    /// 成绩单
    case result(UUID)
}

/// 轮询工具：创建后等待异步生成完成（GENERATING → READY/IN_PROGRESS）。
enum PracticePolling {
    /// 生成超时（服务端卡 GENERATING）：达到最大轮询次数后抛出，由调用方提示
    enum PollingError: Error, Equatable, LocalizedError {
        case generatingTimeout
        case generationFailed
        var errorDescription: String? {
            switch self {
            case .generatingTimeout: "套卷生成超时，请稍后重试"
            case .generationFailed: "套卷生成失败，请重新创建"
            }
        }
    }

    /// 默认轮询上限：120 次 × 2.5s ≈ 5 分钟（生成链路 LLM 耗时的合理上界）
    static let defaultMaxAttempts = 120

    /// 轮询答题视图直到题目就绪；每次拿到快照都回调 onUpdate（用于刷新列表行）。
    /// READY/IN_PROGRESS 都接受；FINISHED（服务端异常快进）也直接返回。
    /// 超过 maxAttempts 次仍 GENERATING 抛 generatingTimeout（防无限轮询）。
    static func waitUntilAnswerable(
        service: PracticeService,
        setID: UUID,
        interval: TimeInterval,
        maxAttempts: Int = defaultMaxAttempts,
        onUpdate: @MainActor (PracticeSetDetail) -> Void
    ) async throws -> PracticeSetDetail {
        for _ in 0..<maxAttempts {
            try Task.checkCancellation()
            let detail = try await service.set(id: setID)
            await onUpdate(detail)
            let status = detail.set.status ?? .generating
            if status == .failed {
                throw PollingError.generationFailed
            }
            if status.isAnswerable || status == .finished {
                return detail
            }
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
        throw PollingError.generatingTimeout
    }
}

@MainActor
final class PracticeViewModel: ObservableObject {
    @Published private(set) var stage: PracticeStage = .list
    @Published private(set) var sets: [PracticeSet] = []
    /// CursorPage 分页游标（nil = 没有更多）
    @Published private(set) var nextCursor: String?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var showCreateSheet = false

    let service: PracticeService
    /// MANUAL 选题用本地错题库（SSOT，离线可读 §9.3）
    let mistakes: MistakeService
    /// 生成中轮询间隔（秒）
    private let pollInterval: TimeInterval
    private var pollTasks: [UUID: Task<Void, Never>] = [:]

    init(service: PracticeService, mistakes: MistakeService, pollInterval: TimeInterval = 2.5) {
        self.service = service
        self.mistakes = mistakes
        self.pollInterval = pollInterval
    }

    /// 首页加载 / 下拉刷新（刷新走同一入口，游标重置）
    func load() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let page = try await service.listSets(cursor: nil)
                sets = page.items
                nextCursor = Self.nextCursor(from: page)
                // 历史里的 GENERATING 套卷继续轮询（App 重启后恢复）
                for set in page.items where set.status == .generating {
                    startPolling(setID: set.id)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func refresh() async {
        do {
            let page = try await service.listSets(cursor: nil)
            sets = page.items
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
                let page = try await service.listSets(cursor: cursor)
                sets.append(contentsOf: page.items)
                nextCursor = Self.nextCursor(from: page)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 创建套卷（在线动作）：成功后在列表顶部插入占位行并开始轮询生成进度。
    /// 抛错由创建弹层捕获展示。
    func createSet(source: PracticeSet.Source, mistakeIDs: [UUID]?, kpID: Int64?, perMistake: Int, timeLimitS: Int?) async throws {
        let result = try await service.createSet(
            source: source, mistakeIDs: mistakeIDs, kpID: kpID, perMistake: perMistake, timeLimitS: timeLimitS
        )
        let title = source == .smart ? "智能组卷" : source == .kp ? "知识点专项" : "错题变式练习"
        let placeholder = PracticeSet(
            id: result.setID,
            title: title,
            source: source,
            status: result.status ?? .generating,
            timeLimitS: timeLimitS,
            createdAt: Date()
        )
        sets.insert(placeholder, at: 0)
        startPolling(setID: result.setID)
    }

    /// 列表行点击：READY/IN_PROGRESS → 答题；FINISHED → 成绩单；GENERATING 不可点
    func open(_ set: PracticeSet) {
        switch set.status {
        case .ready, .inProgress:
            stage = .answering(set.id)
        case .finished:
            stage = .result(set.id)
        default:
            break
        }
    }

    /// 作业等外部入口：直接进入指定练习集的答题页
    func openSet(id: UUID) {
        stage = .answering(id)
    }

    func backToList() {
        stage = .list
        stopAllPolling()
        Task { await refresh() }
    }

    /// 交卷成功：进入初步成绩页
    func didSubmit(setID: UUID, result: PracticeSubmitResult) {
        stage = .submitted(setID, result)
    }

    func showResult(setID: UUID) {
        stage = .result(setID)
    }

    /// GENERATING 轮询：就绪后停止（PracticeSet.Status.isAnswerable 涵盖 READY/IN_PROGRESS）
    private func startPolling(setID: UUID) {
        pollTasks[setID]?.cancel()
        pollTasks[setID] = Task { [service, pollInterval] in
            do {
                _ = try await PracticePolling.waitUntilAnswerable(
                    service: service, setID: setID, interval: pollInterval
                ) { [weak self] detail in
                    self?.applySnapshot(detail.set)
                }
            } catch is CancellationError {
                // 视图销毁/刷新时取消，静默
            } catch let error as PracticePolling.PollingError {
                errorMessage = error.errorDescription
            } catch {
                errorMessage = error.localizedDescription
            }
            pollTasks[setID] = nil
        }
    }

    private func applySnapshot(_ set: PracticeSet) {
        if let index = sets.firstIndex(where: { $0.id == set.id }) {
            sets[index] = set
        }
    }

    func stopAllPolling() {
        pollTasks.values.forEach { $0.cancel() }
        pollTasks.removeAll()
    }

    private static func nextCursor(from page: PracticeSetPage) -> String? {
        (page.hasMore ?? (page.nextCursor != nil)) ? page.nextCursor : nil
    }
}

// MARK: - 答题会话

@MainActor
final class PracticeSessionViewModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case answering
        case submitting
        case failed(String)
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var set: PracticeSet?
    @Published private(set) var items: [PracticeItemView] = []
    @Published private(set) var currentIndex = 0
    /// 作答记录（题干文本/选项 + 每题耗时），交卷时生成提交载荷
    @Published private(set) var sheet = PracticeAnswerSheet()
    /// 倒计时剩余秒（nil = 不限时）
    @Published private(set) var remainingSeconds: Int?
    @Published var errorMessage: String?

    /// 交卷成功回调（交父状态机切换阶段）
    let onSubmitted: (PracticeSubmitResult) -> Void

    private let service: PracticeService
    private let setID: UUID
    private let pollInterval: TimeInterval
    private var countdownTask: Task<Void, Never>?

    init(service: PracticeService, setID: UUID, pollInterval: TimeInterval = 2.5,
         onSubmitted: @escaping (PracticeSubmitResult) -> Void) {
        self.service = service
        self.setID = setID
        self.pollInterval = pollInterval
        self.onSubmitted = onSubmitted
    }

    var current: PracticeItemView? {
        guard items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex]
    }

    var progressText: String {
        items.isEmpty ? "0 / 0" : "\(currentIndex + 1) / \(items.count)"
    }

    var isLast: Bool { currentIndex >= items.count - 1 }

    var answeredCount: Int { sheet.answeredCount }

    /// 加载答题视图；若套卷仍在 GENERATING（列表占位行直接进入等场景）先轮询等待
    func load() {
        phase = .loading
        Task {
            do {
                var detail = try await service.set(id: setID)
                if !(detail.set.status ?? .generating).isAnswerable, detail.set.status != .finished {
                    detail = try await PracticePolling.waitUntilAnswerable(
                        service: service, setID: setID, interval: pollInterval
                    ) { _ in }
                }
                set = detail.set
                items = detail.items.sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }
                currentIndex = 0
                phase = .answering
                if let first = items.first {
                    sheet.begin(itemID: first.itemID)
                }
                startCountdownIfNeeded()
            } catch is CancellationError {
                phase = .failed("已取消")
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// 选择题单选：记录选项 key
    func selectOption(_ key: String) {
        guard let item = current else { return }
        sheet.setAnswer(itemID: item.itemID, text: key)
    }

    /// 主观题文本作答
    func updateText(_ text: String) {
        guard let item = current else { return }
        sheet.setAnswer(itemID: item.itemID, text: text)
    }

    func goTo(_ index: Int) {
        guard items.indices.contains(index), index != currentIndex else { return }
        if let current { sheet.end(itemID: current.itemID) }
        currentIndex = index
        if let current { sheet.begin(itemID: current.itemID) }
    }

    func next() { goTo(currentIndex + 1) }
    func prev() { goTo(currentIndex - 1) }

    /// 交卷：结算当前题耗时 → 提交载荷；倒计时停止
    func submit() {
        guard phase == .answering else { return }
        phase = .submitting
        countdownTask?.cancel()
        if let current { sheet.end(itemID: current.itemID) }
        let payload = sheet.payload(itemIDs: items.map(\.itemID))
        Task {
            do {
                let result = try await service.submitAnswers(setID: setID, answers: payload)
                onSubmitted(result)
            } catch {
                phase = .answering
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 返回列表（不判卷，套卷保持 IN_PROGRESS 可下次继续）
    func cancelSession() {
        countdownTask?.cancel()
    }

    /// 倒计时：按 deadline 时间戳每 tick 重算（App 挂起恢复后不失真，
    /// 旧实现逐 tick 递减在挂起期间停走，恢复后剩余时间被高估）
    private func startCountdownIfNeeded() {
        guard let limit = set?.timeLimitS, limit > 0 else { return }
        let deadline = Date().addingTimeInterval(TimeInterval(limit))
        remainingSeconds = limit
        countdownTask = Task {
            while !Task.isCancelled {
                let remaining = max(0, Int(deadline.timeIntervalSinceNow.rounded()))
                remainingSeconds = remaining
                guard remaining > 0 else {
                    // 计时结束自动交卷
                    submit()
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}

// MARK: - 成绩单

@MainActor
final class PracticeResultViewModel: ObservableObject {
    @Published private(set) var set: PracticeSet?
    @Published private(set) var items: [PracticeResultItem] = []
    /// 「得分 3.5 / 5」；服务端未返回 earned/total 时为 nil（回退整套 score）
    @Published private(set) var earnedText: String?
    @Published var isLoading = false
    @Published var errorMessage: String?
    /// 已成功转错题的 item_id（按钮防重复）
    @Published private(set) var addedItemIDs: Set<UUID> = []
    @Published private(set) var reportedProblemIDs: Set<UUID> = []

    private let service: PracticeService
    private let setID: UUID

    init(service: PracticeService, setID: UUID) {
        self.service = service
        self.setID = setID
    }

    /// 有主观题仍在 LLM 判分（is_correct = null）
    var hasPendingGrading: Bool {
        items.contains { $0.isCorrect == nil }
    }

    var sortedItems: [PracticeResultItem] {
        items.sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }
    }

    func load() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let result = try await service.result(setID: setID)
                set = result.set
                items = result.items
                earnedText = result.earnedText
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func reportProblem(
        problemID: UUID,
        reason: String,
        categories: Set<PracticeProblemReport.Category>
    ) async throws {
        guard !reportedProblemIDs.contains(problemID) else { return }
        try await service.reportProblem(
            problemID: problemID,
            reason: reason,
            categories: PracticeProblemReport.Category.allCases.filter { categories.contains($0) }
        )
        reportedProblemIDs.insert(problemID)
    }

    /// 答错变式题一键转错题（201；新错题经 sync 下行入本地库）
    func addToMistake(_ itemID: UUID) {
        guard !addedItemIDs.contains(itemID) else { return }
        Task {
            do {
                _ = try await service.itemToMistake(itemID: itemID)
                addedItemIDs.insert(itemID)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - 视图

struct PracticeView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: PracticeViewModel?
    var initialSetID: UUID?

    var body: some View {
        NavigationStack {
            Group {
                if let vm {
                    PracticeRootContent(vm: vm)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("练习")
        }
        .onAppear {
            if vm == nil {
                let viewModel = PracticeViewModel(service: env.practice, mistakes: env.mistakes)
                vm = viewModel
                viewModel.load()
                if let initialSetID { viewModel.openSet(id: initialSetID) }
            }
            consumePending()
        }
        .onChange(of: env.pendingPracticeSetID) { _ in consumePending() }
    }
}

extension PracticeView {
    fileprivate func consumePending() {
        guard let id = env.pendingPracticeSetID, let vm else { return }
        env.pendingPracticeSetID = nil
        vm.openSet(id: id)
    }
}

/// 按主状态机切换四个阶段
private struct PracticeRootContent: View {
    @ObservedObject var vm: PracticeViewModel

    var body: some View {
        Group {
            switch vm.stage {
            case .list:
                PracticeSetListView(vm: vm)
            case .answering(let setID):
                PracticeSessionContainer(vm: vm, setID: setID)
                    .id(setID)
            case .submitted(let setID, let result):
                PracticeSubmittedView(vm: vm, setID: setID, result: result)
            case .result(let setID):
                PracticeResultContainer(vm: vm, setID: setID)
                    .id(setID)
            }
        }
        // 宽屏（iPad 横屏/macOS）限宽居中，答题卡片不全宽拉伸
        .wideContentMaxWidth(900)
    }
}

// MARK: 套卷列表

private struct PracticeSetListView: View {
    @ObservedObject var vm: PracticeViewModel

    var body: some View {
        List {
            if let error = vm.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            ForEach(vm.sets) { set in
                Button {
                    vm.open(set)
                } label: {
                    PracticeSetRow(set: set)
                }
                .buttonStyle(.plain)
                .disabled(!(set.status?.isAnswerable ?? false) && set.status != .finished)
            }
            if vm.nextCursor != nil {
                Button("加载更多") { vm.loadMore() }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.plain)
        .overlay {
            if vm.sets.isEmpty && !vm.isLoading {
                EmptyStateView(
                    title: "还没有练习套卷",
                    systemImage: "pencil.and.list.clipboard",
                    description: "基于错题生成变式题，举一反三（需在线）"
                ) {
                    Button("创建套卷") { vm.showCreateSheet = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .refreshable { await vm.refresh() }
        .toolbar {
            ToolbarItem(placement: .secondaryAction) {
                NavigationLink {
                    CompetitionWorkspace()
                } label: {
                    Label("竞赛题库", systemImage: "trophy")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    vm.showCreateSheet = true
                } label: {
                    Label("创建套卷", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $vm.showCreateSheet) {
            CreatePracticeSheet(vm: vm)
        }
        .onDisappear { vm.stopAllPolling() }
    }
}

private struct PracticeSetRow: View {
    let set: PracticeSet

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(set.title ?? "练习套卷")
                    .font(.body)
                Spacer()
                statusBadge
            }
            HStack(spacing: 8) {
                if let total = set.totalCount {
                    Text("\(total) 题")
                }
                if let limit = set.timeLimitS {
                    Label("限时 \(limit / 60) 分钟", systemImage: "timer")
                }
                if let score = set.score, set.status == .finished {
                    Text("得分 \(Self.scoreText(score))")
                        .foregroundStyle(.secondary)
                }
                if let created = set.createdAt {
                    Spacer()
                    Text(created, style: .date)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch set.status {
        case .generating:
            HStack(spacing: 4) {
                ProgressView().controlSize(.small)
                Text("生成中")
            }
            .foregroundStyle(.orange)
        case .ready:
            Text("待作答").foregroundStyle(.blue)
        case .inProgress:
            Text("作答中").foregroundStyle(.orange)
        case .finished:
            Text("已完成").foregroundStyle(.green)
        case .failed:
            Text("生成失败").foregroundStyle(.red)
        case nil:
            EmptyView()
        }
    }

    static func scoreText(_ score: Double) -> String {
        score == score.rounded() ? String(format: "%.0f", score) : String(format: "%.1f", score)
    }
}

// MARK: 创建套卷

private struct CreatePracticeSheet: View {
    @ObservedObject var vm: PracticeViewModel
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var source: PracticeSet.Source = .manual
    @State private var perMistake = 2
    @State private var isTimed = false
    @State private var minutes = 30
    @State private var localMistakes: [Mistake] = []
    @State private var showArchived = false
    @State private var localForest: [SubjectTree] = []
    @State private var selectedIDs: Set<UUID> = []
    @State private var selectedKpID: Int64?
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    private var knowledgePoints: [KnowledgePoint] {
        func flatten(_ nodes: [KnowledgeNode]) -> [KnowledgePoint] {
            nodes.flatMap { [$0.point] + flatten($0.children) }
        }
        return localForest.flatMap { flatten($0.roots) }
    }

    private var canSubmit: Bool {
        guard !localForest.isEmpty else { return false }
        switch source {
        case .manual:
            return !selectedIDs.isEmpty && selectedIDs.allSatisfy { id in
                localMistakes.contains { mistake in
                    mistake.id == id && localForest.contains { $0.subject.id == mistake.subjectID }
                }
            }
        case .kp: return knowledgePoints.contains { $0.id == selectedKpID }
        case .smart: return true
        case .bank: return false // BANK 由竞赛题库专用入口创建，不走普通组卷表单
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if localForest.isEmpty {
                    Text("暂无学科目录，请先同步知识目录").foregroundStyle(.secondary)
                }
                Picker("组卷方式", selection: $source) {
                    Text("从错题选择").tag(PracticeSet.Source.manual)
                    Text("按知识点").tag(PracticeSet.Source.kp)
                    Text("智能组卷").tag(PracticeSet.Source.smart)
                }
                .pickerStyle(.segmented)

                Text("体育、艺术、劳动、技术等实践类学科的文字练习仅用于知识理解与反思，不自动评定体能、艺术表现或操作技能。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if source == .manual {
                    Section("选择错题（\(selectedIDs.count) 道）") {
                        Toggle("显示已归档", isOn: $showArchived)
                        if localMistakes.isEmpty {
                            Text("本地错题库为空，先去「录入」拍错题")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(localMistakes.filter { showArchived || !$0.isArchived || selectedIDs.contains($0.id) }) { mistake in
                            Button {
                                toggle(mistake.id)
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: selectedIDs.contains(mistake.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedIDs.contains(mistake.id) ? Color.accentColor : Color.secondary)
                                    Text(mistake.content.stemText ?? "（图片题干待识别）")
                                        .font(.callout)
                                        .lineLimit(2)
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                        }
                    }
                } else if source == .kp {
                    Section("选择知识点") {
                        if knowledgePoints.isEmpty {
                            Text("本地知识目录为空，请先同步知识目录")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("知识点", selection: $selectedKpID) {
                                Text("请选择").tag(Int64?.none)
                                ForEach(knowledgePoints) { point in
                                    Text(point.name).tag(Int64?.some(point.id))
                                }
                            }
                        }
                    }
                }

                Section("生成参数") {
                    Stepper("每道错题生成 \(perMistake) 道变式", value: $perMistake, in: 1...5)
                    Toggle("计时模式", isOn: $isTimed)
                    if isTimed {
                        Stepper("限时 \(minutes) 分钟", value: $minutes, in: 5...180, step: 5)
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle("创建套卷")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "创建中…" : "创建") { submit() }
                        .disabled(isSubmitting || !canSubmit)
                }
            }
            .task {
                localMistakes = (try? await vm.mistakes.list()) ?? []
                localForest = (try? await env.knowledge.forest()) ?? []
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func toggle(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func submit() {
        guard !isSubmitting, canSubmit else { return }
        isSubmitting = true
        errorMessage = nil
        let timeLimitS = isTimed ? minutes * 60 : nil
        Task {
            do {
                localForest = try await env.knowledge.forest()
                localMistakes = try await vm.mistakes.list()
                guard canSubmit else { throw CatalogSelectionError.unavailableSubject }
                try await vm.createSet(
                    source: source,
                    mistakeIDs: source == .manual ? Array(selectedIDs) : nil,
                    kpID: source == .kp ? selectedKpID : nil,
                    perMistake: perMistake,
                    timeLimitS: timeLimitS
                )
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSubmitting = false
            }
        }
    }
}

// MARK: 答题模式

/// 容器：按 setID 创建会话 ViewModel（.id(setID) 保证切卷重建）
private struct PracticeSessionContainer: View {
    @ObservedObject var vm: PracticeViewModel
    let setID: UUID
    @StateObject private var session: PracticeSessionViewModel

    init(vm: PracticeViewModel, setID: UUID) {
        self.vm = vm
        self.setID = setID
        _session = StateObject(wrappedValue: PracticeSessionViewModel(
            service: vm.service, setID: setID,
            onSubmitted: { [weak vm] result in vm?.didSubmit(setID: setID, result: result) }
        ))
    }

    var body: some View {
        PracticeSessionView(session: session) {
            session.cancelSession()
            vm.backToList()
        }
        .onAppear { session.load() }
    }
}

private struct PracticeSessionView: View {
    @ObservedObject var session: PracticeSessionViewModel
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            switch session.phase {
            case .loading:
                Spacer()
                ProgressView("加载题目…")
                Spacer()
            case .failed(let message):
                EmptyStateView(
                    title: "加载失败",
                    systemImage: "exclamationmark.triangle",
                    description: message
                ) {
                    Button("重试") { session.load() }
                        .buttonStyle(.bordered)
                }
            case .answering, .submitting:
                if let item = session.current {
                    headerBar
                    questionCard(item)
                    navigationBar
                }
            }
        }
        .padding()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("返回", action: onBack)
            }
            ToolbarItem(placement: .primaryAction) {
                Text(session.progressText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 顶部：倒计时（计时模式）+ 作答进度
    private var headerBar: some View {
        HStack {
            Text("已作答 \(session.answeredCount) / \(session.items.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if let remaining = session.remainingSeconds {
                Label(Self.clockText(remaining), systemImage: "timer")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(remaining <= 60 ? .red : .secondary)
            }
        }
    }

    private func questionCard(_ item: PracticeItemView) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let seq = item.seq {
                    Text("第 \(seq) 题 \(item.partLabel ?? "") · \(item.maxScore ?? 0, format: .number) 分")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text(item.problem?.stemText ?? "（无题干）")
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let latex = item.problem?.stemLatex, !latex.isEmpty {
                    MathFormulaView(latex: latex)
                }
                if let prompt = item.problem?.partPromptText, !prompt.isEmpty {
                    Text(prompt).font(.headline)
                }
                if let latex = item.problem?.partPromptLatex, !latex.isEmpty {
                    MathFormulaView(latex: latex)
                }
                ForEach(item.problem?.images ?? [], id: \.self) { reference in
                    ProtectedImageView(reference: reference)
                }
                ForEach(item.problem?.codeBlocks ?? [], id: \.self) { block in
                    Text(block.source ?? "")
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color.secondary.opacity(0.08))
                }

                if let options = item.problem?.options, !options.isEmpty {
                    // 客观题：选项单选
                    ForEach(options.indices, id: \.self) { index in
                        optionRow(item: item, option: options[index])
                    }
                } else {
                    // 主观题：文本输入（进 LLM 判分队列）
                    TextEditor(text: Binding(
                        get: { session.sheet.answer(for: item.itemID) ?? "" },
                        set: { session.updateText($0) }
                    ))
                    .frame(minHeight: 120)
                    .padding(4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.3))
                    )
                }
            }
            .padding()
        }
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 2)
    }

    private func optionRow(item: PracticeItemView, option: MistakeContent.Option) -> some View {
        let key = option.key ?? ""
        let selected = session.sheet.answer(for: item.itemID) == key
        return Button {
            session.selectOption(key)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                Text("\(key). \(option.text ?? "")")
                    .font(.body)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer()
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    private var navigationBar: some View {
        HStack(spacing: 12) {
            Button("上一题") { session.prev() }
                .buttonStyle(.bordered)
                .disabled(session.currentIndex == 0)

            if session.isLast {
                Button(session.phase == .submitting ? "交卷中…" : "交卷") { session.submit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.phase == .submitting)
                    .frame(maxWidth: .infinity)
            } else {
                Button("下一题") { session.next() }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    static func clockText(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

// MARK: 交卷结果（初步成绩）

private struct PracticeSubmittedView: View {
    @ObservedObject var vm: PracticeViewModel
    let setID: UUID
    let result: PracticeSubmitResult

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 48))
                .foregroundStyle(.green)
            Text("交卷成功")
                .font(.title3.bold())
            if let score = result.preliminaryScore {
                Text("初步得分 \(PracticeSetRow.scoreText(score))")
                    .font(.title2)
            }
            if let pending = result.pendingLLM, pending > 0 {
                Text("\(pending) 道主观题正在 AI 判分中，稍后可在成绩单刷新查看")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("查看成绩单") { vm.showResult(setID: setID) }
                .buttonStyle(.borderedProminent)
            Button("返回列表") { vm.backToList() }
                .buttonStyle(.bordered)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: 成绩单

private struct PracticeResultContainer: View {
    @ObservedObject var vm: PracticeViewModel
    let setID: UUID
    @StateObject private var result: PracticeResultViewModel

    init(vm: PracticeViewModel, setID: UUID) {
        self.vm = vm
        self.setID = setID
        _result = StateObject(wrappedValue: PracticeResultViewModel(service: vm.service, setID: setID))
    }

    var body: some View {
        PracticeResultView(vm: vm, result: result)
            .onAppear { result.load() }
    }
}

private struct PracticeResultView: View {
    @ObservedObject var vm: PracticeViewModel
    @ObservedObject var result: PracticeResultViewModel
    @State private var reportProblemID: UUID?

    var body: some View {
        List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(result.set?.title ?? "成绩单")
                            .font(.headline)
                        if let earned = result.earnedText {
                            Text("得分 \(earned)" + (result.set?.score.map { "（\(PracticeSetRow.scoreText($0)) 分）" } ?? ""))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else if let score = result.set?.score {
                            Text("得分 \(PracticeSetRow.scoreText(score))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if result.hasPendingGrading {
                        Button {
                            result.load()
                        } label: {
                            Label("刷新判分", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            if let error = result.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            ForEach(result.sortedItems) { item in
                PracticeResultRow(
                    item: item,
                    finished: result.set?.status == .finished,
                    added: result.addedItemIDs.contains(item.itemID),
                    reported: item.problem.map { result.reportedProblemIDs.contains($0.id) } ?? false,
                    onAddToMistake: { result.addToMistake(item.itemID) },
                    onReport: { reportProblemID = item.problem?.id }
                )
            }
        }
        .listStyle(.plain)
        .overlay {
            if result.items.isEmpty && !result.isLoading {
                ProgressView("加载成绩单…")
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("返回") { vm.backToList() }
            }
        }
        .sheet(isPresented: Binding(
            get: { reportProblemID != nil },
            set: { isPresented in
                if !isPresented { reportProblemID = nil }
            }
        )) {
            if let reportProblemID {
                PracticeProblemReportSheet(problemID: reportProblemID, result: result)
            }
        }
    }
}

private struct PracticeResultRow: View {
    let item: PracticeResultItem
    let finished: Bool
    let added: Bool
    let reported: Bool
    let onAddToMistake: () -> Void
    let onReport: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("第 \(item.seq ?? 0) 题 \(item.partLabel ?? "") · \(item.maxScore ?? 0, format: .number) 分")
                    .font(.subheadline.bold())
                Spacer()
                verdictBadge
            }

            Text(item.problem?.content?.stemText ?? "（无题干）")
                .font(.callout)

            if let latex = item.problem?.content?.stemLatex, !latex.isEmpty {
                MathFormulaView(latex: latex)
            }
            if let prompt = item.problem?.content?.partPromptText, !prompt.isEmpty {
                Text("小问：\(prompt)")
            }
            ForEach(item.problem?.content?.codeBlocks ?? [], id: \.self) { block in
                Text(block.source ?? "")
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            if item.provisional == true {
                Text("暂定得分，可能仍需人工复核").font(.caption).foregroundStyle(.orange)
            }
            if let review = item.review {
                Text("教师评分：\(review.scoreRatio * 100, format: .number)％ · \(review.comment ?? "")")
                    .font(.caption)
            }

            HStack(alignment: .top, spacing: 8) {
                Label("我的作答：\(item.userAnswer ?? "（未作答）")", systemImage: "person")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let feedback = item.visibleGradingComment(finished: finished) {
                Text("判分反馈：\(feedback)")
                    .font(.caption)
            }
            if finished, item.verdict == .partial, let rubric = item.rubric, !rubric.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("得分点").font(.caption.bold())
                    ForEach(Array(rubric.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: point.awarded ? "checkmark.square.fill" : "square")
                                .foregroundStyle(point.awarded ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(point.point)
                                if let reason = point.reason, !reason.isEmpty {
                                    Text(reason).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .font(.caption)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(point.point)，\(point.awarded ? "得分" : "未得分")" + (point.reason.map { "，\($0)" } ?? ""))
                    }
                }
            }
            if finished, let answer = item.problem?.content?.answer {
                Label("正确答案：\(answer)", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            if finished, let analysis = item.problem?.content?.analysis {
                Text(analysis)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                if let gradedBy = item.gradedBy {
                    Text(gradedBy == .llm ? "AI 判分" : "自动判分")
                }
                if let duration = item.durationMS {
                    Text("用时 \(duration / 1000)s")
                }
                Spacer()
                if item.isCorrect == false {
                    if added {
                        Label("已加入错题本", systemImage: "checkmark")
                            .foregroundStyle(.green)
                    } else {
                        Button("加入错题本", action: onAddToMistake)
                            .buttonStyle(.bordered)
                    }
                }
                if item.problem != nil {
                    Button(reported ? "已举报" : "举报题目", action: onReport)
                        .buttonStyle(.bordered)
                        .disabled(reported)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var verdictBadge: some View {
        Group {
            switch item.verdict {
            case .correct:
                Label("正确", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .partial:
                Label("部分正确 \(item.scorePercentText ?? "")", systemImage: "circle.lefthalf.filled")
                    .foregroundStyle(.yellow)
            case .incorrect:
                Label("错误", systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
            case .pending:
                // is_correct = null：LLM 判分中
                Label("判分中", systemImage: "hourglass")
                    .foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.verdictAccessibilityText)
    }
}

private struct PracticeProblemReportSheet: View {
    let problemID: UUID
    @ObservedObject var result: PracticeResultViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var categories: Set<PracticeProblemReport.Category> = [.other]
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("问题类别") {
                    reportCategory(.wrongAnswer, label: "答案错误")
                    reportCategory(.badStem, label: "题干问题")
                    reportCategory(.duplicate, label: "重复题目")
                    reportCategory(.other, label: "其他")
                }
                Section("补充说明（可选）") {
                    TextEditor(text: $reason)
                        .frame(minHeight: 100)
                        .disabled(isSubmitting)
                    Text("\(reason.count) / 500")
                        .font(.caption)
                        .foregroundStyle(reason.count > 500 ? .red : .secondary)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle("举报题目")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "提交中…" : "提交举报", action: submit)
                        .disabled(isSubmitting || categories.isEmpty || reason.count > 500)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func reportCategory(_ category: PracticeProblemReport.Category, label: String) -> some View {
        Toggle(label, isOn: Binding(
            get: { categories.contains(category) },
            set: { selected in
                if selected { categories.insert(category) } else { categories.remove(category) }
            }
        ))
        .disabled(isSubmitting)
    }

    private func submit() {
        guard !isSubmitting, !categories.isEmpty, reason.count <= 500 else { return }
        isSubmitting = true
        errorMessage = nil
        Task {
            do {
                try await result.reportProblem(problemID: problemID, reason: reason, categories: categories)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSubmitting = false
            }
        }
    }
}

#Preview {
    PracticeView().environmentObject(AppEnvironment.mock)
}
