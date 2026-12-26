import SwiftUI
#if os(macOS)
import AppKit
#endif

private struct ExercitareWideKey: EnvironmentKey { static let defaultValue = true }
private struct ExercitareContentWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 1100 }
extension EnvironmentValues {
    /// 窗口足够宽时首页右侧显示个人栏；窄时个人栏并入首页底部
    var exercitareWide: Bool {
        get { self[ExercitareWideKey.self] }
        set { self[ExercitareWideKey.self] = newValue }
    }
    /// 主内容区的可用宽度（扣掉侧栏和页边距）
    var exercitareContentWidth: CGFloat {
        get { self[ExercitareContentWidthKey.self] }
        set { self[ExercitareContentWidthKey.self] = newValue }
    }
}

extension ExercitareStore {
    var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        return h < 6 ? "夜深了" : h < 12 ? "早上好" : h < 18 ? "下午好" : "晚上好"
    }

    var subtitle: String? {
        switch page {
        case .home: nil
        case .review:
            review.index < review.queue.count ? "第 \(review.index + 1) / \(review.queue.count) 题 · 先回忆，再看答案" : "回忆得越费力，记得越牢"
        case .mistakes:
            mistakesTab == .papers ? "\(papers.count) 份整卷与作业 · 逐题记录对错，再决定哪些收进错题本"
                : "共 \(mistakes.count) 道 · \(count(.u)) 道未掌握 · \(dueCount) 道今日待复习"
        case .capture: "拍照、导入整页试卷或手动输入，保存后自动排入复习计划"
        case .tutor: tutorMode == .assess ? "按你自己定的量规，逐步检查解题过程；AI 的评分只是暂定" : "只依据你关联的教材、笔记和错题来回答，先引导，再讲解"
        case .practice:
            practice.mode == .running ? "\(kp(practice.kp).name) · 第 \(practice.index + 1) / \(practice.items.count) 题" : "针对薄弱知识点和错题生成练习，做错的题可以直接收进错题本"
        case .graph:
            "\(kps.count) 个知识点 · 已掌握 \(kps.filter { $0.status == .m }.count) · 复习中 \(kps.filter { $0.status == .r }.count) · 未掌握 \(kps.filter { $0.status == .u }.count)"
        case .library: "教材、笔记和导入的资料，都是 AI 导师回答的依据"
        case .plan:
            "这 7 天共 \(events.filter { (-2...4).contains($0.day) }.count) 项任务 · 已完成 \(events.filter { (-2...4).contains($0.day) && $0.done }.count) 项"
        case .stats: "数据来自你的错题、练习和专注记录"
        case .compete: "已解决 \(comps.filter(\.done).count) / \(comps.count) 题 · 先独立思考，再逐级看提示"
        case .groups:
            switch groupsTab {
            case .classes: "加入班级、完成老师布置的作业"
            case .family: "决定家人可以看到哪些学习数据，以及是否采纳他们的提议"
            case .teach: "给自己任课的班级布置作业、查看提交并批改"
            }
        case .settings: "账号、教材、AI 模型、通知与数据"
        case .models: "决定每一项 AI 功能用哪个模型，以及内容会不会离开这台 Mac"
        }
    }
}

// MARK: - 根视图

#if os(macOS)
struct ExercitareRootView: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        ZStack(alignment: .bottom) {
            ExercitareTheme.frame.ignoresSafeArea()
            VStack(spacing: 0) {
                Group {
                    if s.loggedIn { ExercitareShell() } else { ExercitareLoginView() }
                }
                .background(ExercitareTheme.window)
                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
            ExercitareToast()
        }
        .background(ExercitareWindowConfigurator())
        .frame(minWidth: 980, minHeight: 660)
        .preferredColorScheme(.light)
        .sheet(item: $s.modal) { modal in
            ExercitareModalHost(modal: modal)
        }
    }
}
#endif

struct ExercitareToast: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        if let text = s.toastText {
            Text(verbatim: text)
                .font(ExercitareTheme.font(13))
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Capsule().fill(ExercitareTheme.navy))
                .padding(.bottom, 34)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

// MARK: - 外壳

struct ExercitareShell: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        GeometryReader { geo in
            let mini = s.sidebarMini ?? (geo.size.width < 1150)
            let wide = geo.size.width >= 1260
            let side: CGFloat = mini ? 74 + 28 : 244 + 28
            let rail: CGFloat = (s.page == .home && wide) ? 306 : 0
            HStack(spacing: 0) {
                ExercitareSidebar(mini: mini).zIndex(1)
                VStack(spacing: 0) {
                    ExercitareHeader()
                    ExercitarePageBody()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if s.page == .home && wide {
                    ExercitareRail()
                        .frame(width: 306)
                }
            }
            .environment(\.exercitareWide, wide)
            .environment(\.exercitareContentWidth, geo.size.width - side - rail - 66)
            .animation(.easeOut(duration: 0.18), value: mini)
        }
    }
}

struct ExercitareSidebar: View {
    @EnvironmentObject private var s: ExercitareStore
    let mini: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                ExercitareLogo(size: 36)
                if !mini {
                    Text(verbatim: "Exercitare").font(ExercitareTheme.font(23, .medium)).foregroundStyle(ExercitareTheme.blue).tracking(1.4)
                }
            }
            .padding(.leading, 6)
            .padding(.bottom, 12)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(ExercitarePage.navigation) { p in
                        ExercitareNavRow(page: p, mini: mini)
                    }
                }
            }
            .scrollIndicators(.hidden)

            Rectangle().fill(ExercitareTheme.line).frame(height: 1).padding(.horizontal, 6).padding(.vertical, 8)
            ExercitareNavRow(page: .settings, mini: mini)
            ExercitareActionRow(symbol: "rectangle.portrait.and.arrow.right", title: "退出登录", mini: mini) { s.logout() }
            ExercitareFocusCard(mini: mini).padding(.top, 8)
        }
        .padding(.horizontal, 14)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .frame(width: mini ? 74 : 244)
        .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(.white))
        .overlay(alignment: .topTrailing) {
            Button {
                s.sidebarMini = !mini
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .bold))
                    .rotationEffect(.degrees(mini ? 180 : 0))
                    .foregroundStyle(ExercitareTheme.blueDark)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color(hex: 0xDBE7FC)))
                    .overlay(Circle().stroke(ExercitareTheme.window, lineWidth: 3))
            }
            .buttonStyle(.plain)
            .offset(x: 17, y: 28)
            .accessibilityLabel(mini ? "展开侧栏" : "收起侧栏")
        }
        .padding(.leading, 14)
        .padding(.vertical, 14)
    }
}

struct ExercitareNavRow: View {
    @EnvironmentObject private var s: ExercitareStore
    let page: ExercitarePage
    let mini: Bool

    var body: some View {
        let selected = s.page == page
        ExercitareActionRow(symbol: page.symbol, title: page.title, mini: mini, selected: selected, badge: badge) { s.go(page) }
    }

    private var badge: (String, Bool)? {
        switch page {
        case .review: s.dueCount > 0 ? ("\(s.dueCount)", false) : nil
        case .tutor: ("AI", true)
        default: nil
        }
    }
}

struct ExercitareActionRow: View {
    let symbol: String
    let title: String
    let mini: Bool
    var selected = false
    var badge: (String, Bool)?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 15, weight: .regular)).frame(width: 20)
                if !mini {
                    Text(verbatim: title).font(ExercitareTheme.font(14.5, selected ? .semibold : .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let badge {
                        Text(verbatim: badge.0)
                            .font(ExercitareTheme.font(11, .semibold))
                            .foregroundStyle(badge.1 ? .white : ExercitareTheme.blueDark)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(badge.1 ? ExercitareTheme.blue : Color(hex: 0xD3E4FD)))
                    }
                }
            }
            .padding(.horizontal, 13)
            .frame(height: 37)
            .frame(maxWidth: .infinity, alignment: mini ? .center : .leading)
            .foregroundStyle(selected ? ExercitareTheme.blueDark : Color(hex: 0x747885))
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(selected ? ExercitareTheme.blueSoft : (hover ? Color(hex: 0xF3F5F9) : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ExercitareFocusCard: View {
    @EnvironmentObject private var s: ExercitareStore
    let mini: Bool

    var body: some View {
        if mini {
            Button {
                s.sidebarMini = false
            } label: {
                Image(systemName: "scope").font(.system(size: 17)).foregroundStyle(.white)
                    .frame(width: 46, height: 46).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ExercitareTheme.navy))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .help("专注模式")
        } else if s.focus.on {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: s.focus.paused ? "已暂停" : "专注中").font(ExercitareTheme.font(11.5)).opacity(0.75).tracking(1)
                Text(verbatim: s.focusText).font(.system(size: 34, weight: .semibold).monospacedDigit())
                HStack(spacing: 8) {
                    Button { s.togglePauseFocus() } label: { focusButton(s.focus.paused ? "play.fill" : "pause.fill", s.focus.paused ? "继续" : "暂停") }
                    Button { s.finishFocus(completed: false) } label: { focusButton("stop.fill", "结束") }
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(focusBackground)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(verbatim: "专注模式").font(ExercitareTheme.font(15.5, .bold))
                    Spacer()
                    Image(systemName: "sparkles").foregroundStyle(Color(hex: 0x6FA2FF))
                }
                Text(verbatim: "放下干扰，专心学一会儿").font(ExercitareTheme.font(12)).opacity(0.75)
                HStack(spacing: 8) {
                    ForEach([25, 45], id: \.self) { m in
                        Button { s.setFocusMinutes(m) } label: {
                            Text(verbatim: "\(m) 分钟").font(ExercitareTheme.font(12, s.focus.total == m * 60 ? .semibold : .regular))
                                .foregroundStyle(s.focus.total == m * 60 ? ExercitareTheme.navy : .white)
                                .padding(.horizontal, 11).frame(height: 28)
                                .background(Capsule().fill(s.focus.total == m * 60 ? .white : Color.white.opacity(0.11)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button { s.startFocus() } label: {
                    HStack {
                        Text(verbatim: "开始专注").font(ExercitareTheme.font(13.5, .semibold))
                        Spacer()
                        Image(systemName: "arrow.right")
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
            .foregroundStyle(.white)
            .padding(16)
            .background(focusBackground)
        }
    }

    private var focusBackground: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(RadialGradient(colors: [Color(hex: 0x24357C), ExercitareTheme.navy], center: UnitPoint(x: 0.2, y: 0), startRadius: 0, endRadius: 220))
    }

    private func focusButton(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10))
            Text(verbatim: text).font(ExercitareTheme.font(12.5, .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).frame(height: 30)
        .background(Capsule().fill(Color.white.opacity(0.11)))
    }
}

// MARK: - 顶栏

struct ExercitareHeader: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                if s.page == .home {
                    Text(verbatim: "\(s.greeting)，\(s.user.name)\n" + (s.dueCount > 0 ? "今天有 \(s.dueCount) 道错题待复习 ✍️" : "今日复习已完成 🎉"))
                        .font(.system(size: compact ? 30 : 38, weight: .semibold))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(verbatim: s.page.title).font(.system(size: compact ? 26 : 30, weight: .semibold))
                }
                if let sub = s.subtitle {
                    Text(verbatim: sub).font(ExercitareTheme.font(13.5)).foregroundStyle(ExercitareTheme.sub)
                }
            }
            .foregroundStyle(ExercitareTheme.ink)
            Spacer(minLength: 12)
            HStack(spacing: 10) {
                if s.focus.on {
                    Button { s.togglePauseFocus() } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "scope")
                            Text(verbatim: s.focusText).font(.system(size: 13, weight: .medium).monospacedDigit())
                        }
                        .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 36)
                        .background(Capsule().fill(ExercitareTheme.navy)).opacity(s.focus.paused ? 0.6 : 1)
                    }
                    .buttonStyle(.plain)
                    .help(s.focus.paused ? "继续专注" : "暂停专注")
                }
                if s.pageIsDemo { ExercitareChip(text: "演示数据", tone: .yellow) }
                ExercitareSyncChip()
                ExercitareIconButton(symbol: "magnifyingglass", label: "搜索（⌘K）") { s.modal = .palette }
                ExercitareIconButton(symbol: "bell", label: s.unreadCount > 0 ? "通知，有未读" : "通知", dot: s.unreadCount > 0) { s.showNotices.toggle() }
                    .popover(isPresented: $s.showNotices, arrowEdge: .bottom) { ExercitareNoticesView() }
            }
        }
        .padding(.leading, compact ? 16 : 38)
        .padding(.trailing, compact ? 16 : 28)
        .padding(.top, compact ? 16 : 26)
        .padding(.bottom, 6)
    }
}

struct ExercitareSyncChip: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: s.syncing ? "arrow.triangle.2.circlepath" : "checkmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(s.syncing ? ExercitareTheme.blue : ExercitareTheme.green)
            Text(verbatim: s.syncing ? "同步中…" : "已同步").font(ExercitareTheme.font(12))
        }
        .foregroundStyle(ExercitareTheme.sub)
        .padding(.horizontal, 12).frame(height: 32)
        .background(Capsule().fill(Color.white.opacity(0.7)))
        .accessibilityLabel(s.syncing ? "同步中" : "已同步")
    }
}

struct ExercitareNoticesView: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: "通知").font(ExercitareTheme.font(15.5, .semibold))
                Spacer()
                Button("全部已读") { s.markAllNoticesRead() }.buttonStyle(.plain).font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.blueDark)
            }
            .padding(.bottom, 4)
            ForEach(s.notices) { n in
                Button { s.openNotice(n) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: n.symbol).frame(width: 36, height: 36)
                            .foregroundStyle(n.unread ? ExercitareTheme.blueDark : ExercitareTheme.sub)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(n.unread ? ExercitareTheme.blueSoft : Color(hex: 0xEEF0F4)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: n.title).font(ExercitareTheme.font(13.5, .semibold))
                            Text(verbatim: n.body).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub).multilineTextAlignment(.leading)
                            Text(verbatim: n.time).font(ExercitareTheme.font(11.5)).foregroundStyle(ExercitareTheme.faint)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(Color.white)
    }
}

// MARK: - 页面分发

struct ExercitarePageBody: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        switch s.page {
        case .home: ExercitareHomePage()
        case .review: ExercitareReviewPage()
        case .mistakes: ExercitareMistakesPage()
        case .capture: ExercitareCapturePage()
        case .tutor: ExercitareTutorPage()
        case .practice: ExercitarePracticePage()
        case .graph: ExercitareGraphPage()
        case .library: ExercitareLibraryPage()
        case .plan: ExercitarePlanPage()
        case .stats: ExercitareStatsPage()
        case .compete: ExercitareCompetePage()
        case .groups: ExercitareGroupsPage()
        case .settings: ExercitareSettingsPage()
        case .models: ExercitareModelsPage()
        }
    }
}

struct ExercitareAdaptiveStack<Content: View>: View {
    @Environment(\.exercitareCompact) private var compact
    var spacing: CGFloat = 16
    @ViewBuilder var content: () -> Content

    var body: some View {
        if compact {
            VStack(alignment: .leading, spacing: spacing) { content() }
        } else {
            HStack(alignment: .top, spacing: spacing) { content() }
        }
    }
}

/// 一般页面：留边距、可滚动
struct ExercitareScroll<Content: View>: View {
    @Environment(\.exercitareCompact) private var compact
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            content()
                .padding(.leading, compact ? 16 : 38)
                .padding(.trailing, compact ? 16 : 28)
                .padding(.top, 14)
                .padding(.bottom, compact ? 88 : 28)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

/// 固定高度页面：内部分栏各自滚动
struct ExercitareFit<Content: View>: View {
    @Environment(\.exercitareCompact) private var compact
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(.leading, compact ? 16 : 38)
            .padding(.trailing, compact ? 16 : 28)
            .padding(.top, 14)
            .padding(.bottom, compact ? 82 : 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// 可滚动的白色面板
struct ExercitarePane<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            content()
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous).fill(.white))
        .clipShape(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous))
    }
}
