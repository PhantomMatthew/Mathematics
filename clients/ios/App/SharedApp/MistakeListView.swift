import SwiftUI
import ExercitareClientCore

/// 错题列表页：浏览、全文搜索和组合筛选全部直读本地库（离线可用，§9.3）。
@MainActor
final class MistakeListViewModel: ObservableObject {
    @Published private(set) var mistakes: [Mistake] = []
    @Published private(set) var tags: [Tag] = []
    @Published private(set) var subjects: [Subject] = []
    @Published private(set) var knowledgePoints: [KnowledgePoint] = []
    @Published private(set) var deadLetters: [DeadMutation] = []
    @Published private(set) var selectedTagIDs: [UUID] = []
    @Published var archivedMode: ArchivedMode = .exclude
    @Published var createdFromDay: Date?
    @Published var createdToDay: Date?
    @Published var isSelecting = false
    @Published var selectedIDs: Set<UUID> = []
    @Published var batchNotice: String?
    @Published var selectedSubjectID: Int?
    @Published var selectedKnowledgePointID: Int64?
    @Published var selectedMastery: Mastery?
    @Published var searchText = "" {
        didSet {
            if searchText.count > MistakeFilter.maxQueryLength {
                searchText = String(searchText.prefix(MistakeFilter.maxQueryLength))
            }
        }
    }
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let service: MistakeService
    private let tagService: TagService
    private let deadLetterService: DeadLetterService
    private let knowledgeService: KnowledgeService

    init(service: MistakeService, tags: TagService, deadLetters: DeadLetterService, knowledge: KnowledgeService) {
        self.service = service
        self.tagService = tags
        self.deadLetterService = deadLetters
        self.knowledgeService = knowledge
    }

    var filter: MistakeFilter {
        let range = CreatedRange.bounds(fromDay: createdFromDay, toDay: createdToDay)
        return MistakeFilter(query: searchText, subjectID: selectedSubjectID,
                      knowledgePointID: selectedKnowledgePointID,
                      mastery: selectedMastery, tagIDs: selectedTagIDs, archived: archivedMode,
                      createdFrom: range.from, createdTo: range.to)
    }

    var filtered: [Mistake] {
        filter.apply(to: mistakes, kpNames: Dictionary(knowledgePoints.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }))
    }

    var availableKnowledgePoints: [KnowledgePoint] {
        knowledgePoints.filter { selectedSubjectID == nil || $0.subjectID == selectedSubjectID }
    }

    /// 标签筛选多选（AND，≤10）；传 nil 清空
    func selectTag(_ tagID: UUID?) {
        guard let tagID else { selectedTagIDs = []; return }
        if let index = selectedTagIDs.firstIndex(of: tagID) {
            selectedTagIDs.remove(at: index)
        } else if selectedTagIDs.count < MistakeFilter.maxTagFilters {
            selectedTagIDs.append(tagID)
        }
    }

    func toggleSelecting() {
        isSelecting.toggle()
        selectedIDs = []
    }

    func toggleSelected(_ id: UUID) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    func selectAllVisible() {
        selectedIDs = Set(filtered.prefix(TagRules.maxBatchIDs).map(\.id))
    }

    /// 批量操作（本地 + 同步）；超过 100 道自动分批
    func runBatch(_ action: MistakeBatchAction) {
        let ids = filtered.map(\.id).filter(selectedIDs.contains)
        guard !ids.isEmpty else { return }
        Task {
            var succeeded = 0, failed = 0
            var firstFailure: String?
            do {
                for start in stride(from: 0, to: ids.count, by: TagRules.maxBatchIDs) {
                    let chunk = Array(ids[start..<min(start + TagRules.maxBatchIDs, ids.count)])
                    let result = try await service.batch(ids: chunk, action: action)
                    succeeded += result.succeeded
                    failed += result.failed
                    firstFailure = firstFailure ?? result.firstFailureMessage
                }
                batchNotice = failed == 0 ? "已处理 \(succeeded) 道错题" : "成功 \(succeeded) 道，失败 \(failed) 道：\(firstFailure ?? "")"
            } catch {
                batchNotice = error.localizedDescription
            }
            selectedIDs = []
            mistakes = (try? await service.list()) ?? mistakes
        }
    }

    func selectSubject(_ subjectID: Int?) {
        selectedSubjectID = subjectID
        if let selectedKnowledgePointID,
           !availableKnowledgePoints.contains(where: { $0.id == selectedKnowledgePointID }) {
            self.selectedKnowledgePointID = nil
        }
    }

    func load() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                mistakes = try await service.list()
                tags = try await tagService.list()
                deadLetters = try await deadLetterService.list()
                let forest = try await knowledgeService.forest()
                subjects = forest.map(\.subject)
                knowledgePoints = Self.flatten(forest)
                if !subjects.contains(where: { $0.id == selectedSubjectID }) {
                    selectedSubjectID = nil
                }
                if !availableKnowledgePoints.contains(where: { $0.id == selectedKnowledgePointID }) {
                    selectedKnowledgePointID = nil
                }
                selectedTagIDs = selectedTagIDs.filter { id in tags.contains { $0.id == id } }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func create(subjectID: Int, content: MistakeContent, difficulty: Int, kpIDs: [Int64], tagIDs: [UUID]) async throws {
        _ = try await service.create(subjectID: subjectID, content: content, difficulty: difficulty, kpIDs: kpIDs, tagIDs: tagIDs)
        mistakes = try await service.list()
    }

    func delete(id: UUID) async throws {
        try await service.delete(id: id)
        mistakes = try await service.list()
    }

    func retryDeadLetter(_ mutationID: UUID) {
        Task {
            try? await deadLetterService.retry(mutationID)
            deadLetters = (try? await deadLetterService.list()) ?? deadLetters
        }
    }

    func discardDeadLetter(_ mutationID: UUID) {
        Task {
            try? await deadLetterService.discard(mutationID)
            deadLetters = (try? await deadLetterService.list()) ?? deadLetters
        }
    }

    private static func flatten(_ forest: [SubjectTree]) -> [KnowledgePoint] {
        func walk(_ node: KnowledgeNode) -> [KnowledgePoint] {
            [node.point] + node.children.flatMap(walk)
        }
        return forest.flatMap { $0.roots.flatMap(walk) }
    }
}

struct MistakeListView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: MistakeListViewModel?
    /// 双栏模式下选中的错题 id（右栏详情；窄屏为 nil）
    @State private var selectedMistakeID: UUID?

    var body: some View {
        // 宽屏（iPad 横屏 / macOS 窗口）切双栏，窄屏保持单栏导航栈。
        // NavigationSplitView 需 iOS 16 / macOS 13，与部署下限一致。
        GeometryReader { proxy in
            if proxy.size.width >= WideLayout.splitViewMinWidth {
                splitBody
            } else {
                stackBody
            }
        }
        .onAppear {
            if vm == nil {
                let viewModel = MistakeListViewModel(
                    service: env.mistakes, tags: env.tags, deadLetters: env.deadLetters,
                    knowledge: env.knowledge
                )
                vm = viewModel
                viewModel.load()
            }
        }
    }

    /// 窄屏（iPhone / iPad 竖屏窄窗）：单栏导航栈（既有行为不变）
    private var stackBody: some View {
        NavigationStack {
            Group {
                if let vm {
                    MistakeListContent(vm: vm)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("错题本")
        }
    }

    /// 宽屏：NavigationSplitView 双栏（左列表 + 右详情）
    private var splitBody: some View {
        NavigationSplitView {
            Group {
                if let vm {
                    MistakeListContent(vm: vm, selection: $selectedMistakeID)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("错题本")
        } detail: {
            // 用全量列表查找：搜索/标签筛选变化不隐藏右侧详情
            if let vm, let selectedMistakeID,
               let mistake = vm.mistakes.first(where: { $0.id == selectedMistakeID }) {
                MistakeDetailView(mistake: mistake)
                    .id(selectedMistakeID)
            } else {
                EmptyStateView(
                    title: "选择一道错题",
                    systemImage: "book.closed",
                    description: "从左侧列表选择错题查看详情"
                )
            }
        }
    }
}

private struct MistakeListContent: View {
    @ObservedObject var vm: MistakeListViewModel
    /// 双栏模式的行选中绑定（非 nil 时用 List(selection:) 取代 NavigationLink 跳转）
    var selection: Binding<UUID?>? = nil
    @State private var showDeadLetters = false
    @State private var showTagManagement = false
    @State private var showDateRange = false
    @State private var showCreate = false
    @State private var showBatchTag: BatchTagMode?
    @State private var confirmDelete = false

    enum BatchTagMode: Identifiable {
        case add, remove
        var id: Int { self == .add ? 0 : 1 }
    }

    var body: some View {
        VStack(spacing: 0) {
            advancedFilters
            tagFilterChips
            if let notice = vm.batchNotice {
                Text(notice).font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            }
            if vm.isSelecting {
                List(vm.filtered) { mistake in
                    Button { vm.toggleSelected(mistake.id) } label: {
                        HStack {
                            Image(systemName: vm.selectedIDs.contains(mistake.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(vm.selectedIDs.contains(mistake.id) ? Color.accentColor : .secondary)
                            MistakeRow(mistake: mistake)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(vm.selectedIDs.contains(mistake.id) ? .isSelected : [])
                }
                batchBar
            } else if let selection {
                // 双栏：选中驱动右侧详情栏（显式 tag，与 selectedMistakeID 对应）
                List(selection: selection) {
                    ForEach(vm.filtered) { mistake in
                        MistakeRow(mistake: mistake)
                            .tag(mistake.id)
                    }
                }
            } else {
                List(vm.filtered) { mistake in
                    NavigationLink {
                        MistakeDetailView(mistake: mistake)
                    } label: {
                        MistakeRow(mistake: mistake)
                    }
                }
            }
        }
        .searchable(text: $vm.searchText, prompt: "搜索题干、解析、我的答案、知识点（本地离线，≤50 字）")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(vm.isSelecting ? "完成" : "多选") { vm.toggleSelecting() }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("归档", selection: $vm.archivedMode) {
                        Text("不含归档").tag(ArchivedMode.exclude)
                        Text("仅归档").tag(ArchivedMode.only)
                        Text("全部").tag(ArchivedMode.include)
                    }
                } label: {
                    Label(vm.archivedMode == .exclude ? "归档" : "归档（已筛选）", systemImage: "archivebox")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showDateRange = true } label: {
                    Label(vm.createdFromDay == nil && vm.createdToDay == nil ? "日期" : "日期（已筛选）",
                          systemImage: "calendar")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showCreate = true } label: { Label("新建", systemImage: "plus") }
            }
            // 标签管理入口（自由标签：新建/重命名/删除，§7）
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showTagManagement = true
                } label: {
                    Label("标签", systemImage: "tag")
                }
            }
            // 死信角标（§9.2：FAILED 不阻塞后续同步，UI 提示手动处理）
            if !vm.deadLetters.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showDeadLetters = true
                    } label: {
                        Label("\(vm.deadLetters.count) 条同步失败", systemImage: "exclamationmark.arrow.circlepath")
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .sheet(isPresented: $showCreate) {
            MistakeCreateView(subjects: vm.subjects, knowledgePoints: vm.knowledgePoints, tags: vm.tags) {
                try await vm.create(subjectID: $0, content: $1, difficulty: $2, kpIDs: $3, tagIDs: $4)
            }
        }
        .sheet(isPresented: $showDateRange) {
            CreatedRangeSheet(from: $vm.createdFromDay, to: $vm.createdToDay)
        }
        .sheet(isPresented: $showTagManagement) {
            // 关闭后重载：标签可能已增删改，列表筛选 chips 同步刷新
            TagManagementView()
                .onDisappear { vm.load() }
        }
        .sheet(isPresented: $showDeadLetters) {
            DeadLetterListView(vm: vm)
        }
        .sheet(item: $showBatchTag) { mode in
            BatchTagPicker(tags: vm.tags, title: mode == .add ? "打标签" : "去标签") { tagID in
                vm.runBatch(mode == .add ? .addTag(tagID) : .removeTag(tagID))
            }
        }
        .confirmationDialog("删除选中的 \(vm.selectedIDs.count) 道错题？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { vm.runBatch(.delete) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法恢复。")
        }
        .overlay {
            if vm.filtered.isEmpty && !vm.isLoading {
                EmptyStateView(
                    title: vm.mistakes.isEmpty ? "还没有错题" : "当前筛选无匹配",
                    systemImage: vm.mistakes.isEmpty ? "tray" : "magnifyingglass",
                    description: vm.mistakes.isEmpty ? "去「录入」拍第一道错题，或点击新建" : "请调整搜索词或筛选条件"
                )
            }
        }
        // 详情页编辑返回后重读本地库（SSOT），列表即时反映本地修改
        .onAppear { vm.load() }
        .refreshable { vm.load() }
    }

    private var advancedFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Picker("学科", selection: Binding(get: { vm.selectedSubjectID }, set: { vm.selectSubject($0) })) {
                    Text("全部学科").tag(nil as Int?)
                    ForEach(vm.subjects) { Text($0.name).tag($0.id as Int?) }
                }
                Picker("知识点", selection: $vm.selectedKnowledgePointID) {
                    Text("全部知识点").tag(nil as Int64?)
                    ForEach(vm.availableKnowledgePoints) { Text($0.name).tag($0.id as Int64?) }
                }
                Picker("掌握度", selection: $vm.selectedMastery) {
                    Text("全部掌握度").tag(nil as Mastery?)
                    Text("未掌握").tag(Mastery.unmastered as Mastery?)
                    Text("复习中").tag(Mastery.reviewing as Mastery?)
                    Text("已掌握").tag(Mastery.mastered as Mastery?)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }

    // MARK: - 标签筛选 chips（单选，本地过滤 tag_ids）

    @ViewBuilder
    private var tagFilterChips: some View {
        if !vm.tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(title: "全部", selected: vm.selectedTagIDs.isEmpty) {
                        vm.selectTag(nil)
                    }
                    ForEach(vm.tags) { tag in
                        filterChip(title: tag.name, selected: vm.selectedTagIDs.contains(tag.id)) {
                            vm.selectTag(tag.id)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
        }
    }

    private var batchBar: some View {
        HStack(spacing: 12) {
            Text("已选 \(vm.selectedIDs.count)").font(.footnote)
            Button("全选") { vm.selectAllVisible() }
            Spacer()
            Button("打标签") { showBatchTag = .add }
            Button("去标签") { showBatchTag = .remove }
            Button(vm.archivedMode == .only ? "取消归档" : "归档") {
                vm.runBatch(vm.archivedMode == .only ? .unarchive : .archive)
            }
            Button("删除", role: .destructive) { confirmDelete = true }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(vm.selectedIDs.isEmpty)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func filterChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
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

private struct CreatedRangeSheet: View {
    @Binding var from: Date?
    @Binding var to: Date?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                dayRow("起始日期", day: $from)
                dayRow("结束日期（含）", day: $to)
                if let message = CreatedRange.validationMessage(fromDay: from, toDay: to) {
                    Text(message).foregroundStyle(.red)
                }
                Button("清除") { from = nil; to = nil }
                    .disabled(from == nil && to == nil)
            }
            .navigationTitle("创建时间范围")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }

    private func dayRow(_ title: String, day: Binding<Date?>) -> some View {
        Section {
            Toggle(title, isOn: Binding(get: { day.wrappedValue != nil },
                                        set: { day.wrappedValue = $0 ? Date() : nil }))
            if let value = day.wrappedValue {
                DatePicker(title, selection: Binding(get: { value }, set: { day.wrappedValue = $0 }),
                           displayedComponents: .date)
            }
        }
    }
}

private struct BatchTagPicker: View {
    let tags: [Tag]
    let title: String
    let onPick: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(tags) { tag in
                Button(tag.name) { onPick(tag.id); dismiss() }
            }
            .overlay { if tags.isEmpty { Text("还没有标签，请先在标签管理中新建").foregroundStyle(.secondary) } }
            .navigationTitle(title)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

/// 死信列表弹层（§9.2）：逐条重试 / 丢弃
private struct DeadLetterListView: View {
    @ObservedObject var vm: MistakeListViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(vm.deadLetters) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(entityLabel(entry))
                            .font(.body)
                        Spacer()
                        Text(entry.clientUpdatedAt, style: .relative)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        Text(opLabel(entry.op))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let reason = entry.reasonText {
                            Text(reason).font(.caption).foregroundStyle(.red)
                        }
                        Spacer()
                        Button("重试") { vm.retryDeadLetter(entry.mutationID) }
                            .buttonStyle(.bordered)
                        Button("丢弃", role: .destructive) { vm.discardDeadLetter(entry.mutationID) }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 2)
            }
            .overlay {
                if vm.deadLetters.isEmpty {
                    EmptyStateView(
                        title: "没有同步失败条目",
                        systemImage: "checkmark.circle",
                        description: "所有本地修改都已成功上行"
                    )
                }
            }
            .navigationTitle("同步失败")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func entityLabel(_ entry: DeadMutation) -> String {
        switch entry.entityType {
        case "mistake", "mistakes": return "错题"
        case "tag", "tags": return "标签"
        case "review_log", "review_logs": return "复习记录"
        case "practice_attempt", "practice_attempts": return "练习作答"
        default: return entry.entityType
        }
    }

    private func opLabel(_ op: MutationOp) -> String {
        switch op {
        case .create: return "新建"
        case .update: return "修改"
        case .delete: return "删除"
        }
    }
}

private struct MistakeRow: View {
    let mistake: Mistake
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(mistake.content.stemText ?? "（图片题干待识别）")
                .lineLimit(2)
            HStack(spacing: 8) {
                if let source = mistake.source {
                    Text(source)
                }
                if mistake.isArchived {
                    Label("已归档", systemImage: "archivebox")
                }
                if let created = mistake.createdAt {
                    Text(created, style: .date)
                }
                Spacer()
                masteryText
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        #if os(macOS)
        // 桌面独有交互（§4.4）：右键「在独立窗口打开」详情（宽屏双栏/窄窗口均可用）
        .contextMenu {
            Button("在独立窗口打开") {
                openWindow(id: "mistake-detail", value: mistake.id)
            }
        }
        #endif
    }

    @ViewBuilder
    private var masteryText: some View {
        switch mistake.mastery {
        case .mastered:
            Text("已掌握").foregroundStyle(.green)
        case .reviewing:
            Text("复习中").foregroundStyle(.orange)
        default:
            Text("未掌握").foregroundStyle(.red)
        }
    }
}

/// 错题详情：完整内容 + 知识点标签（kp_ids → 名称，catalog 树本地映射）
/// + 历史版本（local_snapshots，冲突时被覆盖的本地版本，§6.3）+ 编辑入口
/// （离线优先：本地库回写 PENDING + update mutation 入队，30s 防抖上行）。
@MainActor
final class MistakeDetailViewModel: ObservableObject {
    @Published private(set) var mistake: Mistake
    /// kp_id → 名称（KnowledgeService.forest() 树种展开，本地库断网可用 §9.3）
    @Published private(set) var kpNames: [Int64: String] = [:]
    /// 全部标签（编辑弹层多选 + 详情展示；本地 tags 表，§7）
    @Published private(set) var tags: [Tag] = []
    @Published private(set) var snapshots: [LocalSnapshot] = []
    @Published var showEditor = false
    @Published var errorMessage: String?
    @Published var noticeMessage: String?

    private let service: MistakeService
    private let tagService: TagService
    private let knowledge: KnowledgeService

    init(mistake: Mistake, service: MistakeService, tags: TagService, knowledge: KnowledgeService) {
        self.mistake = mistake
        self.service = service
        self.tagService = tags
        self.knowledge = knowledge
    }

    /// 当前错题已打标签（tag_ids → Tag，保持标签表排序）
    var selectedTags: [Tag] {
        let ids = Set(mistake.tagIDs ?? [])
        return tags.filter { ids.contains($0.id) }
    }

    func load() {
        Task {
            // 知识点名称映射：树形展开成 id→name（加载失败不阻塞详情展示）
            if let forest = try? await knowledge.forest() {
                kpNames = Self.kpNameMap(forest)
            }
            tags = (try? await tagService.list()) ?? []
            snapshots = (try? await service.snapshots(mistakeID: mistake.id)) ?? []
            // 重读本地库（SSOT）：可能有下行的 OCR 回写/冲突覆盖
            if let latest = try? await service.detail(id: mistake.id) {
                mistake = latest
            }
        }
    }

    /// 保存编辑：本地库回写 + op=update mutation 入队（离线优先）；
    /// tag_ids 全量随 update mutation 上行（§4.1 全量 payload，服务端
    /// ReplaceMistakeTags 按全量替换处理）。
    /// 返回值为落库后的错题，视图即时反映本地修改（本地库 SSOT）
    func save(stem: String, answer: String?, myAnswer: String?, analysis: String?, difficulty: Int?, tagIDs: [UUID]) {
        errorMessage = nil
        noticeMessage = nil
        Task {
            var edited = mistake
            edited.content.stemText = stem
            edited.content.answer = answer
            edited.content.myAnswer = myAnswer
            edited.content.analysis = analysis
            edited.difficulty = difficulty
            edited.tagIDs = tagIDs
            edited.updatedAt = Date()
            do {
                mistake = try await service.update(edited)
                noticeMessage = "已保存，联网后自动同步"
            } catch {
                errorMessage = "保存失败：\(error.localizedDescription)"
            }
        }
    }

    /// SubjectTree 森林 → kp_id 名称平铺映射
    static func kpNameMap(_ forest: [SubjectTree]) -> [Int64: String] {
        var map: [Int64: String] = [:]
        func walk(_ node: KnowledgeNode) {
            map[node.point.id] = node.point.name
            node.children.forEach(walk)
        }
        forest.forEach { $0.roots.forEach(walk) }
        return map
    }
}

/// 错题详情（完整内容 + 知识点标签 + 历史版本 + 编辑入口）。
/// macOS 桌面端同时被「错题详情独立窗口」（WindowGroup(id:for:)）复用。
struct MistakeDetailView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let mistake: Mistake
    @State private var vm: MistakeDetailViewModel?
    @State private var showDeleteConfirmation = false
    @State private var isDeleting = false
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        ScrollView {
            if let vm {
                MistakeDetailContent(vm: vm)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("错题详情")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink("档案 / 重做 / 错因 / 提示") {
                    NotebookWorkspace(mistakeID: mistake.id.uuidString.lowercased())
                }
            }
            #if os(macOS)
            // 桌面独有交互（§4.4）：在独立窗口打开本题详情
            ToolbarItem(placement: .primaryAction) {
                Button {
                    openWindow(id: "mistake-detail", value: mistake.id)
                } label: {
                    Label("在独立窗口打开", systemImage: "macwindow.on.rectangle")
                }
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Button(role: .destructive) { showDeleteConfirmation = true } label: {
                    Label("删除", systemImage: "trash")
                }
                .disabled(vm == nil || isDeleting)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    vm?.showEditor = true
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
                .disabled(vm == nil || isDeleting)
            }
        }
        .sheet(isPresented: editorBinding) {
            if let vm {
                MistakeEditorView(mistake: vm.mistake, tags: vm.tags) { stem, answer, myAnswer, analysis, difficulty, tagIDs in
                    vm.save(stem: stem, answer: answer, myAnswer: myAnswer,
                            analysis: analysis, difficulty: difficulty, tagIDs: tagIDs)
                }
            }
        }
        .alert("删除这道错题？", isPresented: $showDeleteConfirmation) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                isDeleting = true
                Task {
                    do {
                        try await env.mistakes.delete(id: mistake.id)
                        dismiss()
                    } catch {
                        vm?.errorMessage = "删除失败：\(error.localizedDescription)"
                        isDeleting = false
                    }
                }
            }
        } message: {
            Text("删除会进入同步队列，此操作不可撤销。")
        }
        .onAppear {
            if vm == nil {
                let viewModel = MistakeDetailViewModel(
                    mistake: mistake, service: env.mistakes, tags: env.tags, knowledge: env.knowledge
                )
                vm = viewModel
                viewModel.load()
            }
        }
    }

    private var editorBinding: Binding<Bool> {
        Binding(
            get: { vm?.showEditor ?? false },
            set: { vm?.showEditor = $0 }
        )
    }
}

/// 错题详情独立窗口的内容包装（macOS WindowGroup(id: "mistake-detail", for: UUID.self) 承载）：
/// 窗口只拿到 mistake id，经 MistakeService.detail 从本地库（SSOT）取完整实体后复用详情视图。
struct MistakeDetailWindowView: View {
    @EnvironmentObject private var env: AppEnvironment
    let mistakeID: UUID
    @State private var mistake: Mistake?
    @State private var loadFailed = false

    var body: some View {
        Group {
            if let mistake {
                MistakeDetailView(mistake: mistake)
            } else if loadFailed {
                EmptyStateView(
                    title: "错题不存在",
                    systemImage: "questionmark.circle",
                    description: "该错题可能已被删除"
                )
            } else {
                ProgressView()
            }
        }
        .frame(minWidth: 420, minHeight: 320)
        .task {
            do {
                if let loaded = try await env.mistakes.detail(id: mistakeID) {
                    mistake = loaded
                } else {
                    loadFailed = true
                }
            } catch {
                loadFailed = true
            }
        }
    }
}

private struct MistakeDetailContent: View {
    @ObservedObject var vm: MistakeDetailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(vm.mistake.content.stemText ?? "（图片题干待识别）")
                .font(.body)

            if let latex = vm.mistake.content.stemLatex, !latex.isEmpty {
                MathFormulaView(latex: latex)
            }

            if let myAnswer = vm.mistake.content.myAnswer {
                Label("我的答案：\(myAnswer)", systemImage: "xmark.circle")
                    .foregroundStyle(.red)
            }
            if let answer = vm.mistake.content.answer {
                Label("正确答案：\(answer)", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            }
            if let analysis = vm.mistake.content.analysis {
                Text(analysis)
                    .foregroundStyle(.secondary)
            }
            if let provenance = vm.mistake.provenance, !provenance.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("题库出处").font(.caption.bold())
                    ForEach(provenance.keys.sorted(), id: \.self) { key in
                        Text("\(provenanceLabel(key))：\(provenance[key]?.displayText ?? "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if vm.mistake.ocrStatus == .recognizing {
                Label("OCR 识别中…", systemImage: "text.viewfinder")
                    .foregroundStyle(.secondary)
            }

            if let difficulty = vm.mistake.difficulty {
                Text("难度：" + String(repeating: "★", count: max(1, min(5, difficulty))))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            kpChips
            tagChips
            snapshotSection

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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    // MARK: - 知识点标签

    @ViewBuilder
    private var kpChips: some View {
        if let kpIDs = vm.mistake.kpIDs, !kpIDs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("知识点")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(kpIDs, id: \.self) { kpID in
                            Text(vm.kpNames[kpID] ?? "知识点 \(kpID)")
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.12))
                                .clipShape(Capsule())
                        }
                    }
                }
            }
        }
    }

    // MARK: - 自由标签（已打标签的展示；编辑在编辑弹层中勾选）

    @ViewBuilder
    private var tagChips: some View {
        let selected = vm.selectedTags
        if !selected.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("标签")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(selected) { tag in
                            Text(tag.name)
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.orange.opacity(0.15))
                                .clipShape(Capsule())
                        }
                    }
                }
            }
        }
    }

    // MARK: - 历史版本（local_snapshots 只读展示）

    @ViewBuilder
    private var snapshotSection: some View {
        if !vm.snapshots.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("历史版本（冲突时被覆盖的本地版本，保留 7 天）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(vm.snapshots) { snapshot in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(snapshot.createdAt, style: .date)
                            Text(snapshot.createdAt, style: .time)
                            Text("被服务端版本覆盖")
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        Text(snapshot.stemSummary ?? "（图片题干）")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}

/// 错题编辑弹层：题干/答案/我的答案/解析/难度/标签多选 → 本地库回写 + update 入队
/// （离线优先；tag_ids 全量随 update mutation 上行，§4.1）
private struct MistakeEditorView: View {
    let mistake: Mistake
    /// 全部可选标签（系统预置 + 自定义；多选勾选）
    let tags: [Tag]
    let onSave: (String, String?, String?, String?, Int?, [UUID]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var stem: String
    @State private var answer: String
    @State private var myAnswer: String
    @State private var analysis: String
    /// 难度 1-5（nil = 未设置）
    @State private var difficulty: Int?
    /// 已勾选标签（保存时按标签表顺序全量输出）
    @State private var selectedTagIDs: Set<UUID>

    init(mistake: Mistake, tags: [Tag], onSave: @escaping (String, String?, String?, String?, Int?, [UUID]) -> Void) {
        self.mistake = mistake
        self.tags = tags
        self.onSave = onSave
        _stem = State(initialValue: mistake.content.stemText ?? "")
        _answer = State(initialValue: mistake.content.answer ?? "")
        _myAnswer = State(initialValue: mistake.content.myAnswer ?? "")
        _analysis = State(initialValue: mistake.content.analysis ?? "")
        _difficulty = State(initialValue: mistake.difficulty)
        _selectedTagIDs = State(initialValue: Set(mistake.tagIDs ?? []))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("题干") {
                    TextEditor(text: $stem)
                        .frame(minHeight: 100)
                }
                Section("正确答案") {
                    TextField("正确答案", text: $answer)
                }
                Section("我的答案") {
                    TextField("我的答案", text: $myAnswer)
                }
                Section("解析") {
                    TextEditor(text: $analysis)
                        .frame(minHeight: 80)
                }
                Section("难度") {
                    Picker("难度", selection: $difficulty) {
                        Text("未设置").tag(Int?.none)
                        ForEach(1...5, id: \.self) { level in
                            Text(String(repeating: "★", count: level)).tag(Int?.some(level))
                        }
                    }
                }
                Section("标签") {
                    if tags.isEmpty {
                        Text("暂无标签，可在列表页右上角「标签」中新建")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(tags) { tag in
                        Button {
                            if selectedTagIDs.contains(tag.id) {
                                selectedTagIDs.remove(tag.id)
                            } else {
                                selectedTagIDs.insert(tag.id)
                            }
                        } label: {
                            HStack {
                                Text(tag.name)
                                    .foregroundStyle(.primary)
                                if tag.isSystem {
                                    Text("系统")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedTagIDs.contains(tag.id) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("编辑错题")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(stem,
                               answer.isEmpty ? nil : answer,
                               myAnswer.isEmpty ? nil : myAnswer,
                               analysis.isEmpty ? nil : analysis,
                               difficulty,
                               // tag_ids 全量输出（按标签表顺序，全量替换语义，§4.1）
                               tags.filter { selectedTagIDs.contains($0.id) }.map(\.id))
                        dismiss()
                    }
                }
            }
        }
    }
}

private func provenanceLabel(_ key: String) -> String {
    switch key {
    case "bank_content_id": return "题库内容 ID"
    case "bank_revision": return "题库修订"
    case "part_label": return "小问"
    case "contest_code": return "赛事代码"
    case "year": return "年份"
    case "round": return "轮次"
    case "problem_number": return "题号"
    case "source_title": return "来源"
    default: return key
    }
}

#Preview {
    MistakeListView().environmentObject(AppEnvironment.mock)
}
