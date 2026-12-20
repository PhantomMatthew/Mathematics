import SwiftUI
import ExercitareClientCore

/// 知识图谱页（ARCHITECTURE.md §4.2 Knowledge 模块）。
///
/// 数据流：知识体系为 catalog 域（仅下行，§7），sync 下行落本地库后本页直读渲染
/// 学科 → 知识点树（断网可用，§9.3）。染色为本地降级版（mistakes 的 kp_ids + mastery
/// 统计）；服务端 GetTree 的染色是权威（WEAK 由 weakness_score 判定）。
@MainActor
final class KnowledgeGraphViewModel: ObservableObject {
    @Published private(set) var forest: [SubjectTree] = []
    @Published private(set) var overlay: [Int64: KnowledgeOverlayStat] = [:]
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let service: KnowledgeService

    init(service: KnowledgeService) {
        self.service = service
    }

    func load() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                forest = try await service.forest()
                overlay = try await service.overlayStats()
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct KnowledgeGraphView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: KnowledgeGraphViewModel?
    @State private var showsNetwork = false

    var body: some View {
        NavigationStack {
            Group {
                if showsNetwork {
                    KnowledgeNetworkView(service: env.knowledge)
                } else if let vm {
                    KnowledgeGraphContent(vm: vm)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("知识")
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Picker("视图", selection: $showsNetwork) {
                        Label("列表", systemImage: "list.bullet").tag(false)
                        Label("网络图", systemImage: "point.3.connected.trianglepath.dotted").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        .onAppear {
            if vm == nil {
                let viewModel = KnowledgeGraphViewModel(service: env.knowledge)
                vm = viewModel
                viewModel.load()
            }
        }
    }
}

private struct KnowledgeGraphContent: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject var vm: KnowledgeGraphViewModel

    var body: some View {
        List {
            ForEach(vm.forest) { tree in
                Section(tree.subject.name) {
                    OutlineGroup(tree.roots, children: \.outlineChildren) { node in
                        KnowledgeNodeRow(node: node, stat: vm.overlay[node.id])
                    }
                }
            }
        }
        .overlay {
            if vm.forest.isEmpty && !vm.isLoading {
                EmptyStateView(
                    title: "知识体系未同步",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    description: "下拉刷新触发 catalog 域同步（§8.1 首次同步 catalog 先行）"
                )
            }
        }
        .refreshable {
            // 下拉：先触发一轮 sync（catalog 下行），再重读本地库
            await env.sync.syncNow()
            vm.load()
        }
        // 宽屏限宽居中
        .wideContentMaxWidth()
    }
}

/// 知识点行：名称 + 染色点 + 错题/未掌握统计（染色语义见 KnowledgeOverlayStat 注释）
private struct KnowledgeNodeRow: View {
    let node: KnowledgeNode
    let stat: KnowledgeOverlayStat?

    var body: some View {
        NavigationLink {
            KnowledgeDetailView(pointID: node.point.id)
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(node.point.name)
                    .font(node.point.level == 1 ? .headline : .body)
                Spacer()
                if let stat, stat.mistakeCount > 0 {
                    Text("\(stat.mistakeCount) 错题")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if stat.unmasteredCount > 0 {
                        Text("未掌握 \(stat.unmasteredCount)")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var statusColor: Color {
        switch stat?.status {
        case .mastered: return .green
        case .hasMistakes: return .orange
        case .weak: return .red
        case .untouched, nil: return .secondary
        }
    }
}

/// OutlineGroup 的 children 键路径要求 Optional：叶子节点返回 nil
private extension KnowledgeNode {
    var outlineChildren: [KnowledgeNode]? { children.isEmpty ? nil : children }
}

#Preview {
    KnowledgeGraphView().environmentObject(AppEnvironment.mock)
}
