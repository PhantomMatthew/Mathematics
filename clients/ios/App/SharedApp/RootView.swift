import SwiftUI

/// 根视图：未登录 → 登录页；已登录 → 主 Tab。
/// 功能模块对应 ARCHITECTURE.md §4.2：Review / Mistake / Capture / Practice / Knowledge / Stats / Export。
struct RootView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        Group {
            if env.isRestoringSession {
                ProgressView("正在恢复会话…")
            } else if env.isLoggedIn {
                mainTabs
            } else {
                LoginView()
            }
        }
        .task { await env.restoreSession() }
        .task(id: env.isLoggedIn) {
            if env.isLoggedIn { await env.restoreFocus() }
        }
    }

    private var mainTabs: some View {
        VStack(spacing: 0) {
            FocusHost()
            if let message = env.syncErrorMessage {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("同步失败")
                            .font(.callout.bold())
                        Text("\(message)。本地修改已保留，可稍后重试。")
                            .font(.caption)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button("重试") { env.retrySync() }
                        .buttonStyle(.bordered)
                }
                .padding()
                .background(Color.orange.opacity(0.12))
            }
            // selection 绑定 env.selectedTab：macOS 菜单/快捷键（Cmd+1…7）经此切换
            TabView(selection: $env.selectedTab) {
                TodayReviewView()
                    .tabItem { Label("今日复习", systemImage: "checkmark.circle") }
                    .tag(MainTab.review)
                MistakeListView()
                    .tabItem { Label("错题", systemImage: "book.closed") }
                    .tag(MainTab.mistakes)
                CaptureView()
                    .tabItem { Label("录入", systemImage: "camera") }
                    .tag(MainTab.capture)
                PracticeView()
                    .tabItem { Label("练习", systemImage: "pencil.and.list.clipboard") }
                    .tag(MainTab.practice)
                CompetitionWorkspace()
                    .tabItem { Label("竞赛", systemImage: "trophy") }
                    .tag(MainTab.competition)
                KnowledgeGraphView()
                    .tabItem { Label("知识", systemImage: "point.3.connected.trianglepath.dotted") }
                    .tag(MainTab.knowledge)
                StatsView()
                    .tabItem { Label("统计", systemImage: "chart.xyaxis.line") }
                    .tag(MainTab.stats)
                ExportView()
                    .tabItem { Label("导出", systemImage: "square.and.arrow.up") }
                    .tag(MainTab.export)
            }
        }
    }
}

#Preview("未登录") {
    RootView().environmentObject(AppEnvironment.mock)
}

#Preview("已登录") {
    RootView().environmentObject({
        let env = AppEnvironment.mock
        Task { @MainActor in env.didLogin() }
        return env
    }())
}
