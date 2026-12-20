import ExercitareClientCore
import SwiftUI

/// 设置页（今日复习页工具栏进入）：账号操作。
/// 「退出登录」走 SignOutCoordinator 统一清理路径（C7）：/auth/logout 吊销 refresh_token
/// → 清 Keychain → resetAll 清本地库 + 游标归零 → isLoggedIn=false 回登录页；
/// 与 AuthSession 会话失效触发的自动登出是同一条路径。
private struct CloseSettingsKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    /// 关闭设置 sheet（嵌套页面跳转到练习等主 Tab 前调用）
    var closeSettings: @MainActor @Sendable () -> Void {
        get { self[CloseSettingsKey.self] }
        set { self[CloseSettingsKey.self] = newValue }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var showLogoutConfirm = false
    @State private var isLoggingOut = false
    @State private var showDeleteConfirm = false
    @State private var deletionError: String?
    @State private var openClasses = false
    @State private var classesRoute: PushRoute?

    var body: some View {
        NavigationStack {
            Form {
                Section("学习") {
                    NavigationLink("家庭与家长") { FamilyWorkspace() }
                    NavigationLink("笔记与学习工作区") { NotebookWorkspace() }
                    NavigationLink("教材版本") { CurriculumSettingsView() }
                    NavigationLink("班级") { ClassesView() }
                }
                Section("通知") {
                    NavigationLink("通知与免打扰") { NotificationSettingsView() }
                }
                Section("账号") {
                    NavigationLink("个人资料") { ProfileView() }
                    Button(role: .destructive) {
                        showLogoutConfirm = true
                    } label: {
                        HStack {
                            Text("退出登录")
                            if isLoggingOut {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isLoggingOut)
                    Button("注销账号", role: .destructive) {
                        showDeleteConfirm = true
                    }
                    .disabled(isLoggingOut)
                    if let deletionError {
                        Text(deletionError).foregroundStyle(.red)
                    }
                }
            }
            .environment(\.closeSettings) { dismiss() }
            .navigationDestination(isPresented: $openClasses) {
                ClassesView(route: classesRoute)
            }
            .onAppear(perform: consumeClassRoute)
            .onChange(of: env.pendingClassRoute) { _ in consumeClassRoute() }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .confirmationDialog(
                "确定退出登录？",
                isPresented: $showLogoutConfirm,
                titleVisibility: .visible
            ) {
                Button("退出登录", role: .destructive) {
                    isLoggingOut = true
                    // 清理完成后 isLoggedIn 翻转，RootView 切回登录页，本 sheet 随之销毁
                    env.logout()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将吊销登录态并清空本机错题与同步缓存，重新登录后从服务端全量拉回。")
            }
            .confirmationDialog(
                "确定注销账号？",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("确认注销", role: .destructive) {
                    isLoggingOut = true
                    deletionError = nil
                    Task {
                        defer { isLoggingOut = false }
                        do {
                            try await env.deleteAccount()
                        } catch {
                            deletionError = "注销失败，请重试：\(error.localizedDescription)"
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("账号将停用，成功后清空本机登录凭据、错题和同步缓存。恢复账号须遵循服务端冷静期规则。")
            }
        }
        .safeAreaInset(edge: .top) { FocusBanner() }
    }

    private func consumeClassRoute() {
        guard let route = env.pendingClassRoute else { return }
        env.pendingClassRoute = nil
        classesRoute = route
        openClasses = true
    }
}

#Preview {
    SettingsView().environmentObject(AppEnvironment.mock)
}
