import SwiftUI
import ExercitareClientCore

/// 知识点网络图：level-3 知识点为节点，PREREQUISITE/RELATED/EXTENDS 为边。
/// 布局在 Swift 包内后台线程计算（KnowledgeGraphLayout）；节点数超过上限时要求选章节或聚焦。
@MainActor
final class KnowledgeNetworkViewModel: ObservableObject {
    @Published private(set) var graph = KnowledgeGraph(nodes: [], links: [])
    @Published private(set) var visible = KnowledgeGraph(nodes: [], links: [])
    @Published private(set) var positions: [Int64: CGPoint] = [:]
    @Published private(set) var worldSize: CGSize = .zero
    @Published private(set) var overlay: [Int64: KnowledgeOverlayStat] = [:]
    @Published private(set) var curriculumNames: [Int: String] = [:]
    @Published private(set) var requiresScopeCount: Int?
    @Published private(set) var focusMissing = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLayingOut = false
    @Published private(set) var layoutVersion = 0
    @Published var errorMessage: String?
    @Published var query = KnowledgeGraphQuery() {
        didSet { if query != oldValue { relayout() } }
    }

    private let service: KnowledgeService
    private var layoutTask: Task<Void, Never>?

    init(service: KnowledgeService) {
        self.service = service
    }

    var chapters: [(id: Int64, name: String)] {
        graph.chapters(subjectID: query.subjectID, curriculumID: query.curriculumID)
    }

    var curriculumIDs: [Int] {
        Array(Set(graph.nodes.compactMap(\.curriculumID))).sorted()
    }

    var subjects: [Int] {
        Array(Set(graph.nodes.compactMap(\.subjectID))).sorted()
    }

    func load() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                async let forest = service.forest()
                async let edges = service.knowledgeEdges()
                async let stats = service.overlayStats()
                let built = KnowledgeGraph.build(forest: try await forest, edges: try await edges)
                graph = built
                overlay = try await stats
                errorMessage = nil
                if let overview = try? await service.curricula() {
                    curriculumNames = Dictionary(overview.curricula.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                }
                relayout()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func focus(on id: Int64, direction: KnowledgeFocusDirection) {
        var next = query
        next.focusID = id
        next.direction = direction
        query = next
    }

    func clearFocus() {
        var next = query
        next.focusID = nil
        query = next
    }

    func move(_ id: Int64, to point: CGPoint) {
        guard positions[id] != nil else { return }
        positions[id] = point
    }

    private func relayout() {
        layoutTask?.cancel()
        requiresScopeCount = nil
        focusMissing = false
        switch graph.resolve(query) {
        case .requiresScope(let total):
            requiresScopeCount = total
            visible = KnowledgeGraph(nodes: [], links: [])
            positions = [:]
        case .focusNotFound:
            focusMissing = true
            visible = KnowledgeGraph(nodes: [], links: [])
            positions = [:]
        case .ready(let subgraph):
            visible = subgraph
            isLayingOut = true
            layoutTask = Task { [weak self] in
                let layout = await KnowledgeGraphLayout.computeAsync(graph: subgraph)
                guard !Task.isCancelled, let self else { return }
                self.positions = layout.positions
                self.worldSize = layout.size
                self.isLayingOut = false
                self.layoutVersion += 1
            }
        }
    }

    func status(of id: Int64) -> KnowledgeOverlayStatus? { overlay[id]?.status }

    func accessibilityLabel(for node: KnowledgeGraphNode) -> String {
        var text = node.name
        if let stat = overlay[node.id], stat.mistakeCount > 0 {
            text += "，\(stat.mistakeCount) 道错题，未掌握 \(stat.unmasteredCount)"
        }
        text += "，" + Self.statusText(status(of: node.id))
        return text
    }

    static func statusText(_ status: KnowledgeOverlayStatus?) -> String {
        switch status {
        case .mastered: return "已掌握"
        case .hasMistakes: return "有错题"
        case .weak: return "薄弱"
        case .untouched, nil: return "未练习"
        }
    }

    static func color(_ status: KnowledgeOverlayStatus?) -> Color {
        switch status {
        case .mastered: return .green
        case .hasMistakes: return .orange
        case .weak: return .red
        case .untouched, nil: return .gray
        }
    }
}

struct KnowledgeNetworkView: View {
    @EnvironmentObject private var env: AppEnvironment
    @StateObject private var vm: KnowledgeNetworkViewModel
    @State private var detailID: Int64?
    @State private var offset: CGSize = .zero
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var dragStartOffset: CGSize?
    @State private var draggingNode: Int64?
    @State private var viewport: CGSize = .zero

    init(service: KnowledgeService) {
        _vm = StateObject(wrappedValue: KnowledgeNetworkViewModel(service: service))
    }

    private var effectiveScale: CGFloat { min(max(scale * pinch, 0.15), 4) }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            ZStack {
                if let total = vm.requiresScopeCount {
                    EmptyStateView(
                        title: "节点过多（\(total)）",
                        systemImage: "scope",
                        description: "请选择章节，或在知识点详情中选择「聚焦」后查看关系图"
                    )
                } else if vm.focusMissing {
                    EmptyStateView(title: "聚焦的知识点不在当前筛选范围", systemImage: "questionmark.circle",
                                   description: "请清除聚焦或调整教材/章节")
                } else if vm.visible.nodes.isEmpty && !vm.isLoading && !vm.isLayingOut {
                    EmptyStateView(title: "暂无知识点关系", systemImage: "point.3.connected.trianglepath.dotted",
                                   description: "知识体系尚未同步，或当前筛选下没有知识点")
                } else {
                    canvas
                }
                if vm.isLoading || vm.isLayingOut { ProgressView() }
            }
            if let error = vm.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).padding(4)
            }
            legend
        }
        .onAppear { if vm.visible.nodes.isEmpty && !vm.isLoading { vm.load() } }
        .onChange(of: vm.layoutVersion) { _ in fit() }
        .sheet(item: Binding(get: { detailID.map(NodeSelection.init) }, set: { detailID = $0?.id })) { selection in
            NavigationStack {
                KnowledgeDetailView(pointID: selection.id)
                    .toolbar {
                        ToolbarItem(placement: .automatic) {
                            Menu {
                                Button("聚焦前置") { vm.focus(on: selection.id, direction: .prerequisites); detailID = nil }
                                Button("聚焦后继") { vm.focus(on: selection.id, direction: .dependents); detailID = nil }
                                Button("聚焦前后置") { vm.focus(on: selection.id, direction: .both); detailID = nil }
                            } label: {
                                Label("聚焦", systemImage: "scope")
                            }
                        }
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { detailID = nil }
                        }
                    }
            }
            .environmentObject(env)
        }
    }

    private struct NodeSelection: Identifiable { let id: Int64 }

    // MARK: - 筛选栏

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if vm.curriculumIDs.count > 1 {
                    Menu {
                        Button("全部教材") { vm.query.curriculumID = nil; vm.query.chapterID = nil }
                        ForEach(vm.curriculumIDs, id: \.self) { id in
                            Button(vm.curriculumNames[id] ?? "教材 \(id)") {
                                vm.query.curriculumID = id; vm.query.chapterID = nil
                            }
                        }
                    } label: {
                        chip(vm.query.curriculumID.flatMap { vm.curriculumNames[$0] } ?? "教材：全部", "books.vertical")
                    }
                }
                Menu {
                    Button("全部章节") { vm.query.chapterID = nil }
                    ForEach(vm.chapters, id: \.id) { chapter in
                        Button(chapter.name) { vm.query.chapterID = chapter.id }
                    }
                } label: {
                    chip(vm.chapters.first { $0.id == vm.query.chapterID }?.name ?? "章节：全部", "list.bullet")
                }
                if let focusID = vm.query.focusID {
                    Menu {
                        Picker("方向", selection: Binding(get: { vm.query.direction }, set: { vm.query.direction = $0 })) {
                            Text("前置").tag(KnowledgeFocusDirection.prerequisites)
                            Text("后继").tag(KnowledgeFocusDirection.dependents)
                            Text("前后置").tag(KnowledgeFocusDirection.both)
                        }
                        Stepper("跳数 \(vm.query.hops)", value: Binding(get: { vm.query.hops }, set: { vm.query.hops = $0 }), in: 1...5)
                        Button("退出聚焦", role: .destructive) { vm.clearFocus() }
                    } label: {
                        chip("聚焦：\(vm.graph.node(focusID)?.name ?? "\(focusID)") · \(vm.query.hops) 跳", "scope")
                    }
                }
                Button { zoom(by: 1.25) } label: { chip("", "plus.magnifyingglass") }
                    .buttonStyle(.plain).accessibilityLabel("放大")
                Button { zoom(by: 0.8) } label: { chip("", "minus.magnifyingglass") }
                    .buttonStyle(.plain).accessibilityLabel("缩小")
                Button { fit() } label: { chip("适应", "arrow.up.left.and.down.right.magnifyingglass") }
                    .buttonStyle(.plain)
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }

    private func chip(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            if !title.isEmpty { Text(title).lineLimit(1) }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.15))
        .clipShape(Capsule())
    }

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach([KnowledgeOverlayStatus.weak, .hasMistakes, .mastered, .untouched], id: \.self) { status in
                HStack(spacing: 4) {
                    Circle().fill(KnowledgeNetworkViewModel.color(status)).frame(width: 8, height: 8)
                    Text(KnowledgeNetworkViewModel.statusText(status)).font(.caption2)
                }
            }
            Text("实线=前置 虚线=相关 点线=延伸").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Canvas

    private func toScreen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * effectiveScale + offset.width, y: p.y * effectiveScale + offset.height)
    }

    private func toWorld(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - offset.width) / effectiveScale, y: (p.y - offset.height) / effectiveScale)
    }

    private var nodeRadius: CGFloat { 12 * min(max(effectiveScale, 0.7), 1.6) }

    private func hitNode(at point: CGPoint) -> Int64? {
        var best: (Int64, CGFloat)?
        for (id, world) in vm.positions {
            let s = toScreen(world)
            let d = hypot(s.x - point.x, s.y - point.y)
            if d <= max(nodeRadius + 6, 22), d < (best?.1 ?? .infinity) { best = (id, d) }
        }
        return best?.0
    }

    private var canvas: some View {
        GeometryReader { proxy in
            Canvas { context, _ in
                let radius = nodeRadius
                for link in vm.visible.links {
                    guard let a = vm.positions[link.from], let b = vm.positions[link.to] else { continue }
                    drawLink(&context, from: toScreen(a), to: toScreen(b), kind: link.kind, radius: radius)
                }
                for node in vm.visible.nodes {
                    guard let world = vm.positions[node.id] else { continue }
                    let p = toScreen(world)
                    let rect = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
                    let color = KnowledgeNetworkViewModel.color(vm.status(of: node.id))
                    context.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.85)))
                    let isFocus = node.id == vm.query.focusID
                    context.stroke(Path(ellipseIn: rect), with: .color(isFocus ? .accentColor : .primary.opacity(0.4)),
                                   lineWidth: isFocus ? 3 : 1)
                    if effectiveScale >= 0.6 || vm.visible.nodes.count <= 40 {
                        context.draw(Text(node.name).font(.system(size: 11)),
                                     at: CGPoint(x: p.x, y: p.y + radius + 8), anchor: .center)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .simultaneousGesture(
                MagnificationGesture()
                    .updating($pinch) { value, state, _ in state = value }
                    .onEnded { value in scale = min(max(scale * value, 0.15), 4) }
            )
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    if let id = hitNode(at: value.location) { detailID = id }
                }
            )
            .accessibilityRepresentation {
                List(vm.visible.nodes) { node in
                    Button(vm.accessibilityLabel(for: node)) { detailID = node.id }
                }
            }
            .onAppear { viewport = proxy.size }
            .onChange(of: proxy.size) { viewport = $0 }
        }
        .clipped()
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if dragStartOffset == nil && draggingNode == nil {
                    if let id = hitNode(at: value.startLocation) {
                        draggingNode = id
                    } else {
                        dragStartOffset = offset
                    }
                }
                if let id = draggingNode {
                    vm.move(id, to: toWorld(value.location))
                } else if let start = dragStartOffset {
                    offset = CGSize(width: start.width + value.translation.width,
                                    height: start.height + value.translation.height)
                }
            }
            .onEnded { _ in
                draggingNode = nil
                dragStartOffset = nil
            }
    }

    private func drawLink(_ context: inout GraphicsContext, from: CGPoint, to: CGPoint, kind: KnowledgeEdgeKind, radius: CGFloat) {
        let dx = to.x - from.x, dy = to.y - from.y
        let len = max(hypot(dx, dy), 0.001)
        let ux = dx / len, uy = dy / len
        let start = CGPoint(x: from.x + ux * radius, y: from.y + uy * radius)
        let end = CGPoint(x: to.x - ux * radius, y: to.y - uy * radius)
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        let style: StrokeStyle
        switch kind {
        case .prerequisite: style = StrokeStyle(lineWidth: 1.5)
        case .related: style = StrokeStyle(lineWidth: 1, dash: [6, 4])
        case .extends: style = StrokeStyle(lineWidth: 1.5, dash: [1.5, 4])
        }
        context.stroke(path, with: .color(.secondary), style: style)
        if kind == .prerequisite {
            let head: CGFloat = 8
            var arrow = Path()
            arrow.move(to: end)
            arrow.addLine(to: CGPoint(x: end.x - ux * head - uy * head * 0.5, y: end.y - uy * head + ux * head * 0.5))
            arrow.addLine(to: CGPoint(x: end.x - ux * head + uy * head * 0.5, y: end.y - uy * head - ux * head * 0.5))
            arrow.closeSubpath()
            context.fill(arrow, with: .color(.secondary))
        }
    }

    private func zoom(by factor: CGFloat) {
        let center = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let world = toWorld(center)
        scale = min(max(scale * factor, 0.15), 4)
        offset = CGSize(width: center.x - world.x * scale, height: center.y - world.y * scale)
    }

    /// 适应视口：缩放到包住全部节点并居中
    private func fit() {
        guard viewport.width > 0, !vm.positions.isEmpty else { return }
        let xs = vm.positions.values.map(\.x), ys = vm.positions.values.map(\.y)
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let w = max(maxX - minX, 1), h = max(maxY - minY, 1)
        let s = min(max(min((viewport.width - 60) / w, (viewport.height - 60) / h), 0.15), 1.5)
        scale = s
        offset = CGSize(width: viewport.width / 2 - (minX + maxX) / 2 * s,
                        height: viewport.height / 2 - (minY + maxY) / 2 * s)
    }
}
