import ExercitareClientCore
import SwiftUI

fileprivate struct StatsQuery: Hashable {
    var subjectID: Int?
    var range: StatsRange
}

@MainActor
final class StatsViewModel: ObservableObject {
    @Published var selectedSubjectID: Int?
    @Published var range: StatsRange = .week
    @Published private(set) var subjects: [Subject] = []
    @Published private(set) var snapshot: StatsSnapshot?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    fileprivate var query: StatsQuery { StatsQuery(subjectID: selectedSubjectID, range: range) }

    private let service: StatsService
    private let knowledge: KnowledgeService

    init(service: StatsService, knowledge: KnowledgeService) {
        self.service = service
        self.knowledge = knowledge
    }

    func loadSubjects() async {
        subjects = (try? await knowledge.forest().map(\.subject)) ?? []
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            snapshot = try await service.snapshot(subjectID: selectedSubjectID, range: range)
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct StatsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: StatsViewModel?

    var body: some View {
        NavigationStack {
            Group {
                if let vm {
                    StatsContent(vm: vm)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("统计")
        }
        .onAppear {
            guard vm == nil else { return }
            let viewModel = StatsViewModel(service: env.stats, knowledge: env.knowledge)
            vm = viewModel
            Task { await viewModel.loadSubjects() }
        }
    }
}

private struct StatsContent: View {
    @ObservedObject var vm: StatsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                filters
                if let snapshot = vm.snapshot {
                    overview(snapshot.overview)
                    weakness(snapshot.weakness)
                    trend(snapshot.trend)
                } else if vm.isLoading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    EmptyStateView(title: "暂无统计数据", systemImage: "chart.xyaxis.line",
                                   description: "下拉刷新或更改筛选条件后重试")
                }
                if let error = vm.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重试") { Task { await vm.refresh() } }
                }
            }
            .padding()
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .task(id: vm.query) { await vm.refresh() }
        .refreshable { await vm.refresh() }
        .overlay {
            if vm.isLoading, vm.snapshot != nil {
                ProgressView().padding().background(.regularMaterial, in: Capsule())
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("学科", selection: $vm.selectedSubjectID) {
                Text("全部学科").tag(nil as Int?)
                ForEach(vm.subjects) { Text($0.name).tag($0.id as Int?) }
            }
            .pickerStyle(.menu)
            Picker("趋势范围", selection: $vm.range) {
                Text("近 7 天").tag(StatsRange.week)
                Text("近 30 天").tag(StatsRange.month)
                Text("近 90 天").tag(StatsRange.quarter)
            }
            .pickerStyle(.segmented)
            Text("学科筛选仅影响薄弱知识点与趋势，总览为全部学科数据")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func overview(_ overview: StatsOverview) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 12) {
            StatsMetric(title: "总错题", value: "\(overview.totalMistakes)", unit: "题")
            StatsMetric(title: "已掌握", value: "\(overview.masteredCount)", unit: "题")
            StatsMetric(title: "掌握率", value: String(format: "%.1f", overview.masteryRate * 100), unit: "%")
            StatsMetric(title: "连续复习", value: "\(overview.streakDays)", unit: "天")
            StatsMetric(title: "本周新增", value: "\(overview.weekNewCount)", unit: "题")
            StatsMetric(title: "本周复习", value: "\(overview.weekReviewCount)", unit: "次")
        }
    }

    private func weakness(_ items: [WeaknessItem]) -> some View {
        StatsSection(title: "薄弱知识点") {
            if items.isEmpty {
                Text("当前筛选下暂无薄弱知识点").foregroundStyle(.secondary)
            } else {
                let maximum = max(items.map(\.weaknessScore).max() ?? 1, 0.001)
                ForEach(items) { item in
                    NavigationLink {
                        KnowledgeDetailView(pointID: item.kp.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(item.kp.name)
                                Spacer()
                                Text("\(item.mistakeCount) 题 · 未掌握 \(item.unmasteredCount)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.secondary.opacity(0.15))
                                    Capsule().fill(Color.orange)
                                        .frame(width: geometry.size.width * item.weaknessScore / maximum)
                                }
                            }
                            .frame(height: 7)
                            Text(String(format: "薄弱度 %.1f · 遗忘 %d 次", item.weaknessScore, item.totalLapses))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func trend(_ points: [TrendPoint]) -> some View {
        StatsSection(title: "学习趋势") {
            if points.isEmpty {
                Text("当前筛选下暂无趋势数据").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 16) {
                    Label("新增", systemImage: "circle.fill").foregroundStyle(.blue)
                    Label("复习", systemImage: "circle.fill").foregroundStyle(.green)
                    Label("掌握", systemImage: "circle.fill").foregroundStyle(.orange)
                }
                .font(.caption)
                TrendChart(points: points)
                    .frame(height: 240)
                    .accessibilityLabel("新增错题、复习次数与掌握数量的趋势折线图")
                HStack {
                    Text(shortDate(points.first?.date))
                    Spacer()
                    Text(shortDate(points.last?.date))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func shortDate(_ date: String?) -> String {
        guard let date else { return "" }
        let parts = date.split(separator: "-")
        guard parts.count == 3 else { return date }
        return "\(Int(parts[1]) ?? 0)/\(Int(parts[2]) ?? 0)"
    }
}

private struct StatsMetric: View {
    let title: String
    let value: String
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.title.bold()).minimumScaleFactor(0.7)
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct StatsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct TrendChart: View {
    let points: [TrendPoint]

    var body: some View {
        Canvas { context, size in
            let plot = CGRect(x: 8, y: 8, width: max(1, size.width - 16), height: max(1, size.height - 16))
            let maximum = max(1, points.flatMap { [$0.newMistakes, $0.reviewed, $0.mastered] }.max() ?? 1)
            for step in 0...4 {
                let y = plot.minY + plot.height * CGFloat(step) / 4
                var grid = Path()
                grid.move(to: CGPoint(x: plot.minX, y: y))
                grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                context.stroke(grid, with: .color(.secondary.opacity(0.15)), lineWidth: 0.5)
            }
            draw(values: points.map(\.newMistakes), color: .blue, maximum: maximum, plot: plot, context: &context)
            draw(values: points.map(\.reviewed), color: .green, maximum: maximum, plot: plot, context: &context)
            draw(values: points.map(\.mastered), color: .orange, maximum: maximum, plot: plot, context: &context)
        }
    }

    private func draw(values: [Int], color: Color, maximum: Int, plot: CGRect, context: inout GraphicsContext) {
        var path = Path()
        for (index, value) in values.enumerated() {
            let x = values.count == 1 ? plot.midX : plot.minX + plot.width * CGFloat(index) / CGFloat(values.count - 1)
            let y = plot.maxY - plot.height * CGFloat(value) / CGFloat(maximum)
            let point = CGPoint(x: x, y: y)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            context.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)), with: .color(color))
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }
}

#Preview {
    StatsView().environmentObject(AppEnvironment.mock)
}
