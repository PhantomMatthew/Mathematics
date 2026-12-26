import ExercitareClientCore
import SwiftUI

struct KnowledgeDetailView: View {
    @EnvironmentObject private var env: AppEnvironment
    let pointID: Int64
    @State private var detail: KnowledgePointDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            if let detail {
                VStack(alignment: .leading, spacing: 16) {
                    Text(detail.kp.name).font(.title.bold())
                    KnowledgeInfoCard(title: "我的统计") {
                        Text("错题 \(detail.myStats.mistakeCount) · 未掌握 \(detail.myStats.unmasteredCount) · \(detail.myStats.status.rawValue)")
                    }
                    KnowledgeInfoCard(title: "摘要") {
                        Text(detail.summary.isEmpty ? "暂无摘要" : detail.summary)
                    }
                    KnowledgeInfoCard(title: "公式") {
                        if detail.formulas.isEmpty {
                            Text("暂无公式")
                        } else {
                            ForEach(detail.formulas, id: \.self) { MathFormulaView(latex: $0) }
                        }
                    }
                    KnowledgeInfoCard(title: "示例") {
                        if detail.examples.isEmpty {
                            Text("暂无示例")
                        } else {
                            ForEach(detail.examples, id: \.self) { Text($0) }
                        }
                    }
                    KnowledgePointLinks(title: "前置", points: detail.prereqs)
                    KnowledgePointLinks(title: "后继", points: detail.successors)
                    KnowledgeMappingsSection(pointID: pointID)
                    NavigationLink {
                        MnemonicView(pointID: pointID)
                    } label: {
                        Label("知识点助记", systemImage: "lightbulb")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    NavigationLink {
                        KnowledgeLineageView(pointID: pointID)
                    } label: {
                        Label("查看前后置脉络", systemImage: "point.3.connected.trianglepath.dotted")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    NavigationLink {
                        KnowledgeDiagnosisView(pointID: pointID)
                    } label: {
                        Label("查看薄弱诊断", systemImage: "stethoscope")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
                .frame(maxWidth: 840)
                .frame(maxWidth: .infinity)
            } else {
                KnowledgeLoadingOrError(isLoading: isLoading, errorMessage: errorMessage, retry: load)
            }
        }
        .navigationTitle("知识点详情")
        .task(id: pointID) { await load() }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            detail = try await env.knowledge.knowledgePoint(id: pointID)
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

/// 其他教材版本中的对应知识点（EQUIVALENT / PARTIAL）；无映射或失败时整段隐藏
private struct KnowledgeMappingsSection: View {
    @EnvironmentObject private var env: AppEnvironment
    let pointID: Int64
    @State private var mappings: [KnowledgePointMapping] = []

    var body: some View {
        Group {
            if !mappings.isEmpty {
                KnowledgeInfoCard(title: "其他教材版本对应") {
                    ForEach(mappings) { item in
                        NavigationLink {
                            KnowledgeDetailView(pointID: item.kp.id)
                        } label: {
                            HStack {
                                Text(item.kp.name)
                                Spacer()
                                Text(item.relation.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .task(id: pointID) {
            mappings = (try? await env.knowledge.mappings(id: pointID).mappings) ?? []
        }
    }
}

struct KnowledgeLineageView: View {
    @EnvironmentObject private var env: AppEnvironment
    let pointID: Int64
    @State private var lineage: KnowledgeLineage?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            if let lineage {
                VStack(alignment: .leading, spacing: 16) {
                    KnowledgeInfoCard(title: "根知识点 \(lineage.rootID)") {
                        Text("服务端权威脉络").foregroundStyle(.secondary)
                    }
                    KnowledgeLineageSection(title: "前置依赖（先修方向）", nodes: lineage.prereqChain)
                    KnowledgeLineageSection(title: "后继应用", nodes: lineage.successors)
                }
                .padding()
                .frame(maxWidth: 840)
                .frame(maxWidth: .infinity)
            } else {
                KnowledgeLoadingOrError(isLoading: isLoading, errorMessage: errorMessage, retry: load)
            }
        }
        .navigationTitle("前后置脉络")
        .task(id: pointID) { await load() }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            lineage = try await env.knowledge.knowledgeLineage(id: pointID)
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

struct KnowledgeDiagnosisView: View {
    @EnvironmentObject private var env: AppEnvironment
    let pointID: Int64
    @State private var diagnosis: KnowledgeDiagnosis?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            if let diagnosis {
                VStack(alignment: .leading, spacing: 16) {
                    KnowledgeInfoCard(title: "服务端诊断建议") {
                        Text(diagnosis.advice.isEmpty ? "暂无建议" : diagnosis.advice)
                    }
                    KnowledgeInfoCard(title: "薄弱前置") {
                        if diagnosis.weakPrereqs.isEmpty {
                            Text("没有识别到薄弱前置知识点")
                        } else {
                            ForEach(diagnosis.weakPrereqs) { weak in
                                NavigationLink {
                                    KnowledgeDetailView(pointID: weak.kp.id)
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text("层级 \(weak.depth) · \(weak.kp.name)")
                                        Text("未掌握 \(weak.unmasteredCount) · 遗忘 \(weak.totalLapses) 次")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding()
                .frame(maxWidth: 840)
                .frame(maxWidth: .infinity)
            } else {
                KnowledgeLoadingOrError(isLoading: isLoading, errorMessage: errorMessage, retry: load)
            }
        }
        .navigationTitle("薄弱诊断")
        .task(id: pointID) { await load() }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            diagnosis = try await env.knowledge.knowledgeDiagnosis(id: pointID)
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

private struct KnowledgeLoadingOrError: View {
    let isLoading: Bool
    let errorMessage: String?
    let retry: () async -> Void

    var body: some View {
        VStack(spacing: 12) {
            if isLoading {
                ProgressView()
            } else {
                Text(errorMessage ?? "知识点加载失败")
                Button("重试") { Task { await retry() } }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 320)
    }
}

private struct KnowledgeInfoCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct KnowledgePointLinks: View {
    let title: String
    let points: [KnowledgePoint]

    var body: some View {
        KnowledgeInfoCard(title: title) {
            if points.isEmpty {
                Text("暂无关联知识点")
            } else {
                ForEach(points) { point in
                    NavigationLink(point.name) {
                        KnowledgeDetailView(pointID: point.id)
                    }
                }
            }
        }
    }
}

private struct KnowledgeLineageSection: View {
    let title: String
    let nodes: [LineageNode]

    var body: some View {
        KnowledgeInfoCard(title: title) {
            if nodes.isEmpty {
                Text("暂无关联知识点")
            } else {
                ForEach(nodes) { node in
                    NavigationLink {
                        KnowledgeDetailView(pointID: node.kp.id)
                    } label: {
                        VStack(alignment: .leading) {
                            Text("层级 \(node.depth) · \(node.kp.name)")
                            Text("\(node.edgeType.isEmpty ? "关联" : node.edgeType) · \(node.myStatus?.rawValue ?? "UNTOUCHED")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

#Preview {
    NavigationStack {
        KnowledgeDetailView(pointID: 11)
    }
    .environmentObject(AppEnvironment.mock)
}
