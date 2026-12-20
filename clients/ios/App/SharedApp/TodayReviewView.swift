import SwiftUI
import ExercitareClientCore

/// 今日复习页：到期队列 + 遮挡答案自评（ARCHITECTURE.md §4.2 Review 模块）。
///
/// 数据流（离线优先）：
/// - 队列由本地库生成（算法与服务端一致；在线时也可参考 GET /review/today 的服务端视图）
/// - 自评后先本地运行 ReviewEngine 即时更新，ReviewLog 落 PENDING 队列，
///   经 sync 上行（review_logs append-only，SYNC_PROTOCOL.md §7）；服务端权威结果随后下行。
@MainActor
final class TodayReviewViewModel: ObservableObject {
    @Published private(set) var queue: [TodayReviewItem] = []
    @Published var currentIndex = 0
    @Published var isAnswerRevealed = false
    @Published var isLoading = false
    /// 评分提交在途（防抖：期间评分按钮禁用）
    @Published private(set) var isSubmitting = false
    @Published var errorMessage: String?

    private let review: ReviewService
    private let sync: SyncTriggerService

    init(review: ReviewService, sync: SyncTriggerService) {
        self.review = review
        self.sync = sync
    }

    var current: TodayReviewItem? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    var progressText: String {
        queue.isEmpty ? "0 / 0" : "\(min(currentIndex + 1, queue.count)) / \(queue.count)"
    }

    var isFinished: Bool { !queue.isEmpty && currentIndex >= queue.count }

    func load() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                queue = try await review.todayQueue()
                currentIndex = 0
                isAnswerRevealed = false
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 自评提交：三档（FORGOT / FUZZY / REMEMBERED，spec v1.0）。
    /// 提交在途时忽略后续点击（双击防抖）：一次评分会推进队列，
    /// 双击同一按钮会对下一条目误评分。
    func submit(_ grade: Grade) {
        guard let item = current, !isSubmitting else { return }
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                // 本地即时反馈（UI 无等待）；服务端权威 plan 之后 sync 下行
                _ = try await review.submit(planID: item.plan.id, mistakeID: item.mistake.id, grade: grade)
                isAnswerRevealed = false
                currentIndex += 1
                if isFinished {
                    // 复习完成后触发一次同步（数据变更防抖由生产实现负责，§9.1）
                    await sync.syncNow()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct TodayReviewView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: TodayReviewViewModel?

    var body: some View {
        NavigationStack {
            Group {
                if let vm {
                    TodayReviewContent(vm: vm)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("今日复习")
        }
        .onAppear {
            if vm == nil {
                let viewModel = TodayReviewViewModel(review: env.review, sync: env.sync)
                vm = viewModel
                viewModel.load()
            }
        }
    }
}

private struct TodayReviewContent: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject var vm: TodayReviewViewModel
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 16) {
            if vm.isFinished {
                finishedView
            } else if let item = vm.current {
                cardView(item)
                Spacer()
                gradingBar
            } else if vm.isLoading {
                ProgressView("加载复习队列…")
            } else {
                emptyView
            }
        }
        .padding()
        // 宽屏（iPad 横屏/macOS）限宽居中，避免全宽拉伸
        .wideContentMaxWidth(720)
        .toolbar {
            // 设置入口（账号操作：退出登录走统一清理路径）
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showSettings = true
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Text(vm.progressText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        // 推送深链进入班级/教师作业页：打开设置 sheet，由 SettingsView 消费路由
        .onAppear { if env.pendingClassRoute != nil { showSettings = true } }
        .onChange(of: env.pendingClassRoute) { route in
            if route != nil { showSettings = true }
        }
    }

    // MARK: 子视图

    private func cardView(_ item: TodayReviewItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    if let source = item.mistake.source {
                        Label(source, systemImage: "tag")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    masteryBadge(item.plan.mastery ?? .unmastered)
                }

                Text(item.mistake.content.stemText ?? "（图片题干待识别）")
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let latex = item.mistake.content.stemLatex, !latex.isEmpty {
                    MathFormulaView(latex: latex)
                }

                if let myAnswer = item.mistake.content.myAnswer {
                    Label("我的答案：\(myAnswer)", systemImage: "xmark.circle")
                        .font(.callout)
                        .foregroundStyle(.red)
                }

                if vm.isAnswerRevealed {
                    Divider()
                    if let answer = item.mistake.content.answer {
                        Label("正确答案：\(answer)", systemImage: "checkmark.circle")
                            .font(.callout.bold())
                            .foregroundStyle(.green)
                    }
                    if let analysis = item.mistake.content.analysis {
                        Text(analysis)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    // 遮挡答案自评模式（§4.2 Review）
                    Button("显示答案") { vm.isAnswerRevealed = true }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 8)
                }
            }
            .padding()
        }
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 2)
    }

    /// 评分按钮：遗忘 / 模糊 / 记住（三档自评，spec v1.0）；提交在途时禁用防双击
    private var gradingBar: some View {
        HStack(spacing: 12) {
            gradeButton("遗忘", .forgot, .red)
            gradeButton("模糊", .fuzzy, .orange)
            gradeButton("记住", .remembered, .green)
        }
        .disabled(!vm.isAnswerRevealed || vm.isSubmitting)
        .opacity(vm.isAnswerRevealed && !vm.isSubmitting ? 1 : 0.4)
    }

    private func gradeButton(_ title: String, _ grade: Grade, _ color: Color) -> some View {
        Button(title) { vm.submit(grade) }
            .buttonStyle(.borderedProminent)
            .tint(color)
            .frame(maxWidth: .infinity)
    }

    private var emptyView: some View {
        EmptyStateView(
            title: "今日没有待复习的错题",
            systemImage: "checkmark.seal",
            description: "去「录入」拍一道新错题吧"
        )
    }

    private var finishedView: some View {
        EmptyStateView(
            title: "今日复习完成",
            systemImage: "party.popper",
            description: "明天再来巩固"
        )
    }

    private func masteryBadge(_ mastery: Mastery) -> some View {
        let (text, color): (String, Color) = {
            switch mastery {
            case .unmastered: return ("未掌握", .red)
            case .reviewing: return ("复习中", .orange)
            case .mastered: return ("已掌握", .green)
            }
        }()
        return Text(text)
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

#Preview {
    TodayReviewView().environmentObject(AppEnvironment.mock)
}
