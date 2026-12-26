import SwiftUI

// MARK: - 错题本

struct ExercitareMistakesPage: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareContentWidth) private var width
    @Environment(\.exercitareCompact) private var compact
    /// 三栏（列表 + 详情 + AI 面板）至少需要这么宽；不够时 AI 面板改为覆盖在详情上方
    private let threePane: CGFloat = 1020

    var body: some View {
        ExercitareFit {
            VStack(alignment: .leading, spacing: 12) {
                if compact { compactToolbar } else { toolbar }
                if s.mistakesTab == .papers {
                    ExercitarePapersView()
                } else if compact {
                    compactMistakes
                } else {
                    let showAI = s.aiPanelMistake && s.selectedMistake.flatMap { s.mistake($0) } != nil
                    let inline = width >= threePane
                    HStack(alignment: .top, spacing: 16) {
                        ExercitareMistakeList().frame(width: showAI && inline ? 270 : (width < 760 ? 250 : 330))
                        ExercitarePane { ExercitareMistakeDetail() }.frame(maxWidth: .infinity)
                            .overlay(alignment: .trailing) {
                                if showAI, !inline, let id = s.selectedMistake {
                                    ExercitareAIPanel(link: ExercitareLink(kind: .mistake, id: id)).frame(width: 330)
                                        .shadow(color: Color(hex: 0x1B2A5A, opacity: 0.18), radius: 22, x: -8)
                                        .transition(.move(edge: .trailing))
                                }
                            }
                        if showAI, inline, let id = s.selectedMistake {
                            ExercitareAIPanel(link: ExercitareLink(kind: .mistake, id: id)).frame(width: 320)
                        }
                    }
                }
            }
        }
        .onAppear { s.ensureMistakeSelection() }
        .sheet(isPresented: $s.aiPanelPresented) {
            if let id = s.selectedMistake {
                ExercitareAIPanel(link: ExercitareLink(kind: .mistake, id: id))
                    .padding(12)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private var compactMistakes: some View {
        Group {
            if s.mistakeDetailPresented {
                VStack(spacing: 10) {
                    HStack {
                        Button { s.mistakeDetailPresented = false } label: {
                            Label("返回错题列表", systemImage: "chevron.left")
                        }
                        .buttonStyle(.exercitare(.normal, small: true))
                        Spacer()
                        ExercitareIconButton(symbol: "sparkles", label: "问 AI 导师", size: 34, bordered: true) {
                            s.aiPanelPresented = true
                        }
                    }
                    ExercitarePane { ExercitareMistakeDetail() }
                }
            } else {
                ExercitareMistakeList()
            }
        }
    }

    private var compactToolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ExercitareSegmented(items: [(ExercitareMistakesTab.list, "错题"), (ExercitareMistakesTab.papers, "整卷")], selection: $s.mistakesTab)
                Spacer()
                if s.mistakesTab == .papers {
                    Button { s.modal = .retestPaper } label: { Label("错题组卷", systemImage: "doc") }.buttonStyle(.exercitare(.normal, small: true))
                    Button { s.modal = .newPaper } label: { Label("新建", systemImage: "plus") }.buttonStyle(.exercitare(.primary, small: true))
                } else {
                    Menu {
                        Button("错题组卷") { s.modal = .retestPaper }
                        Button("笔记本") { s.modal = .books }
                        Button("标签") { s.modal = .tags }
                        Button("导出") { s.modal = .export }
                    } label: { Image(systemName: "ellipsis") }
                    .buttonStyle(.exercitare(.normal, small: true))
                    Button { s.go(.capture) } label: { Label("录入", systemImage: "plus") }.buttonStyle(.exercitare(.primary, small: true))
                }
            }
            if s.mistakesTab == .list {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    TextField("搜索题干、知识点、来源", text: $s.filter.query)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("搜索错题")
                        .onChange(of: s.filter.query) { _ in s.ensureMistakeSelection() }
                }
                .font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub)
                .padding(.horizontal, 14).frame(height: 38).frame(maxWidth: .infinity)
                .background(Capsule().fill(.white))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip(nil, "全部", s.mistakes.count)
                        chip(.u, "未掌握", s.count(.u))
                        chip(.r, "复习中", s.count(.r))
                        chip(.m, "已掌握", s.count(.m))
                        scopeMenu
                    }
                }
            }
        }
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ExercitareSegmented(items: [(ExercitareMistakesTab.list, "错题"), (ExercitareMistakesTab.papers, "整卷")], selection: $s.mistakesTab)
                if s.mistakesTab == .list {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                        TextField("搜索题干、知识点、来源", text: $s.filter.query)
                            .textFieldStyle(.plain)
                            .accessibilityLabel("搜索错题")
                            .onChange(of: s.filter.query) { _ in s.ensureMistakeSelection() }
                    }
                    .font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub)
                    .padding(.horizontal, 14).frame(width: width < 900 ? 180 : 240, height: 36)
                    .background(Capsule().fill(.white))
                }
                Spacer(minLength: 0)
                if s.mistakesTab == .papers {
                    Button { s.modal = .retestPaper } label: { Label("错题组卷", systemImage: "doc") }.buttonStyle(.exercitare(.normal, small: true))
                    Button { s.modal = .newPaper } label: { Label("新建整卷", systemImage: "plus") }.buttonStyle(.exercitare(.primary, small: true))
                } else if width < 900 {
                    Menu {
                        Button("错题组卷") { s.modal = .retestPaper }
                        Button("笔记本") { s.modal = .books }
                        Button("标签") { s.modal = .tags }
                        Button("导出") { s.modal = .export }
                    } label: { Image(systemName: "ellipsis").frame(width: 34, height: 34).background(Circle().fill(.white)).overlay(Circle().stroke(ExercitareTheme.line)) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().help("更多")
                    Button { s.go(.capture) } label: { Label("录入", systemImage: "plus") }.buttonStyle(.exercitare(.primary, small: true))
                    ExercitareIconButton(symbol: "sparkles", label: "AI 导师面板", size: 34, active: s.aiPanelMistake, bordered: true) { s.aiPanelMistake.toggle() }
                } else {
                    Button { s.modal = .books } label: { Label("笔记本", systemImage: "book") }.buttonStyle(.exercitare(.normal, small: true))
                    Button { s.modal = .tags } label: { Label("标签", systemImage: "tag") }.buttonStyle(.exercitare(.normal, small: true))
                    Button { s.modal = .retestPaper } label: { Label("组卷", systemImage: "doc") }.buttonStyle(.exercitare(.normal, small: true))
                    Button { s.modal = .export } label: { Label("导出", systemImage: "printer") }.buttonStyle(.exercitare(.normal, small: true))
                    Button { s.go(.capture) } label: { Label("录入", systemImage: "plus") }.buttonStyle(.exercitare(.primary, small: true))
                    ExercitareIconButton(symbol: "sparkles", label: "AI 导师面板", size: 34, active: s.aiPanelMistake, bordered: true) { s.aiPanelMistake.toggle() }
                }
            }
            if s.mistakesTab == .list {
                HStack(spacing: 8) {
                    chip(nil, "全部", s.mistakes.count)
                    chip(.u, "未掌握", s.count(.u))
                    chip(.r, "复习中", s.count(.r))
                    chip(.m, "已掌握", s.count(.m))
                    scopeMenu
                }
            }
        }
    }

    private func chip(_ st: ExercitareStatus?, _ title: String, _ n: Int) -> some View {
        ExercitareChipButton(text: "\(title) \(n)", isOn: s.filter.status == st) {
            s.filter.status = st
            s.ensureMistakeSelection()
        }
    }

    private var scopeMenu: some View {
        Menu {
            Button("全部笔记本与标签") { s.filter.book = nil; s.filter.tag = nil; s.ensureMistakeSelection() }
            Section("笔记本") {
                ForEach(s.books) { b in
                    Button("\(b.name)（\(s.mistakes.filter { s.inBook($0, b) }.count)）") { s.filter.book = b.id; s.filter.tag = nil; s.ensureMistakeSelection() }
                }
            }
            Section("标签") {
                ForEach(s.tags) { t in Button(t.name) { s.filter.tag = t.id; s.filter.book = nil; s.ensureMistakeSelection() } }
            }
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: scopeTitle).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.ink)
            .padding(.horizontal, 12).frame(height: 32)
            .background(Capsule().fill(.white))
            .overlay(Capsule().stroke(ExercitareTheme.line))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("按笔记本或标签筛选")
    }

    private var scopeTitle: String {
        if let b = s.books.first(where: { $0.id == s.filter.book }) { return b.name }
        if let t = s.tags.first(where: { $0.id == s.filter.tag }) { return t.name }
        return "全部笔记本与标签"
    }
}

struct ExercitareMistakeList: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        let list = s.filteredMistakes
        ScrollView {
            LazyVStack(spacing: 4) {
                if list.isEmpty {
                    VStack(spacing: 8) {
                        Text(verbatim: "没有符合条件的错题。").font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub)
                        Button("清除筛选") { s.filter = ExercitareMistakeFilter(); s.ensureMistakeSelection() }.buttonStyle(.exercitare(.soft, small: true))
                    }
                    .padding(20)
                }
                ForEach(list) { m in
                    Button { s.selectedMistake = m.id; s.mistakeDetailPresented = true } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(verbatim: s.kp(m.kp).name).font(ExercitareTheme.font(11.5, .semibold)).foregroundStyle(ExercitareTheme.sub)
                                Spacer()
                                if m.due { Text(verbatim: "今日复习").font(ExercitareTheme.font(10.5)).foregroundStyle(ExercitareTheme.yellowInk).padding(.horizontal, 8).background(Capsule().fill(ExercitareTheme.yellowSoft)) }
                                Circle().fill(m.status.tone.solid).frame(width: 9, height: 9).accessibilityLabel(m.status.label)
                            }
                            ExercitareMathText(m.stem, size: 13, lineSpacing: 3).lineLimit(2)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(m.id == s.selectedMistake ? ExercitareTheme.blueSoft : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
        }
        .background(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous).fill(.white))
        .clipShape(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous))
    }
}

struct ExercitareMistakeDetail: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact

    var body: some View {
        if let id = s.selectedMistake, let m = s.mistake(id) {
            content(m)
        } else {
            ExercitareEmpty(symbol: "book.closed", text: "选择一道错题查看详情").frame(minHeight: 300)
        }
    }

    private func content(_ m: ExercitareMistake) -> some View {
        let hints = s.hintCounts[m.id] ?? 0
        let diag = ExercitareSeed.diagnoses[m.id]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ExercitareChipButton(text: s.kp(m.kp).name, symbol: "point.3.connected.trianglepath.dotted", showsToggle: false) { s.openKP(m.kp) }
                ExercitareChip(text: m.status.label, tone: m.status.tone)
                ExercitareChip(text: String(repeating: "★", count: m.difficulty) + String(repeating: "☆", count: 3 - m.difficulty))
                Spacer()
                ExercitareIconButton(symbol: "pencil", label: "编辑", size: 34, bordered: true) { s.modal = .editMistake(m.id) }
                #if os(macOS)
                ExercitareIconButton(symbol: "macwindow", label: "在独立窗口打开", size: 34, bordered: true) { OpenDetailWindow.open(m.id) }
                #endif
                ExercitareIconButton(symbol: "trash", label: "移到回收站", size: 34, bordered: true) {
                    s.confirm("删除这道错题？", "它会移到回收站，并从复习队列中移除。之后可以在「设置 → 数据与同步」里恢复。", label: "移到回收站") { s.deleteMistake(m.id) }
                }
            }
            Text(verbatim: "\(m.source) · 录入于 \(m.createdAt)").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            ExercitareMathText(m.stem, size: 17, lineSpacing: 7).padding(.vertical, 6)
            ExercitareMistakePhotos(keys: m.images)
            ExercitareNoticeBox(title: "我的答案", tone: .pink) { ExercitareMathText(m.mine.isEmpty ? "未填写" : m.mine) }
            ForEach(0..<min(hints, m.hints.count), id: \.self) { i in
                ExercitareNoticeBox(title: "提示 \(i + 1)", tone: .yellow) { ExercitareMathText(m.hints[i]) }
            }
            if s.shownAnswers.contains(m.id) {
                ExercitareNoticeBox(title: "正确答案", tone: .green) {
                    VStack(alignment: .leading, spacing: 4) {
                        ExercitareMathText(m.answer, size: 16, weight: .bold)
                        if !m.solution.isEmpty { ExercitareMathText(m.solution, color: Color(hex: 0x3C4A41)) }
                    }
                }
            }
            if s.diagShown.contains(m.id) {
                ExercitareNoticeBox(title: "错因分析 · 示例", tone: .blue) {
                    if let diag {
                        VStack(alignment: .leading, spacing: 8) {
                            ExercitareMathText(diag.text)
                            HStack(spacing: 8) {
                                Text(verbatim: "建议标记为").font(ExercitareTheme.font(12.5))
                                ExercitareChip(text: diag.cause, tone: .pink)
                                if m.causes.contains(diag.cause) { Text(verbatim: "已标记").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub) }
                                else { Button("采纳") { s.adoptDiagnosis(m.id) }.buttonStyle(.exercitare(.normal, small: true)) }
                            }
                        }
                    } else {
                        Text(verbatim: "演示原型只为内置的错题准备了示例分析。")
                    }
                }
            }
            ExercitareFlow(spacing: 8, lineSpacing: 8) {
                if hints < m.hints.count {
                    Button { s.nextHint(m.id) } label: { Label(hints > 0 ? "再看一条提示" : "看一条提示", systemImage: "lightbulb") }.buttonStyle(.exercitare)
                }
                Button { s.toggleAnswer(m.id) } label: { Label(s.shownAnswers.contains(m.id) ? "收起答案" : "查看答案与解析", systemImage: "eye") }.buttonStyle(.exercitare)
                Button { s.modal = .redo(m.id) } label: { Label("重做一遍", systemImage: "arrow.counterclockwise") }.buttonStyle(.exercitare(.primary))
                if !s.aiPanelMistake || compact {
                    Button { if compact { s.aiPanelPresented = true } else { s.aiPanelMistake = true } } label: { Label("问 AI 导师", systemImage: "sparkles") }.buttonStyle(.exercitare(.soft))
                }
                Button { s.toggleDiagnosis(m.id) } label: { Label(s.diagShown.contains(m.id) ? "收起错因分析" : "分析错因", systemImage: "magnifyingglass") }.buttonStyle(.exercitare)
                Button { s.startAssess(m.id); s.tutorMode = .assess; s.go(.tutor) } label: { Label("分步评估", systemImage: "checkmark") }.buttonStyle(.exercitare)
                Button { s.startPractice(kp: m.kp) } label: { Label("练同类题", systemImage: "pencil") }.buttonStyle(.exercitare)
                Button { s.makeDue(m.id) } label: { Label(m.due ? "已在今日复习" : "加入今日复习", systemImage: "checkmark.circle") }.buttonStyle(.exercitare).disabled(m.due)
                Button { s.addNote(forMistake: m.id) } label: { Label("记笔记", systemImage: "doc.text") }.buttonStyle(.exercitare)
            }
            .padding(.top, 6)

            section("错因") {
                ExercitareFlow { ForEach(s.causes, id: \.self) { c in ExercitareChipButton(text: c, isOn: m.causes.contains(c)) { s.toggleCause(m.id, c) } } }
            }
            section("标签") {
                if s.tags.isEmpty { Text(verbatim: "还没有标签").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub) }
                ExercitareFlow { ForEach(s.tags) { t in ExercitareChipButton(text: t.name, isOn: m.tags.contains(t.id)) { s.toggleTag(m.id, t.id) } } }
            }
            section("所在笔记本") {
                if s.books.isEmpty { Text(verbatim: "还没有笔记本").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub) }
                ExercitareFlow {
                    ForEach(s.books) { b in
                        if b.smart {
                            if s.inBook(m, b) { ExercitareChip(text: "\(b.name) · 自动收录", tone: .yellow) }
                        } else {
                            ExercitareChipButton(text: b.name, isOn: b.ids.contains(m.id)) { s.toggleBook(m.id, b.id) }
                        }
                    }
                }
            }
            section("记录") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(m.history) { h in
                        HStack(spacing: 10) {
                            Circle().fill(Color(hex: 0xC9CDD8)).frame(width: 7, height: 7)
                            Text(verbatim: h.type).font(ExercitareTheme.font(13, .semibold))
                            Text(verbatim: h.result).font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub).lineLimit(2)
                            Spacer()
                            Text(verbatim: h.date).font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.faint)
                        }
                    }
                }
            }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.sub).padding(.top, 14)
            content()
        }
    }
}

/// 在独立窗口里打开一道错题（macOS 多窗口）
@MainActor
enum OpenDetailWindow {
    static var handler: ((String) -> Void)?
    static func open(_ id: String) { handler?(id) }
}

#if os(macOS)
struct ExercitareMistakeWindow: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.openWindow) private var openWindow
    let mistakeID: String

    var body: some View {
        ZStack {
            ExercitareTheme.frame.ignoresSafeArea()
            VStack(spacing: 0) {
                Color.clear.frame(height: 26)
                ScrollView {
                    VStack(alignment: .leading) {
                        if s.mistake(mistakeID) != nil {
                            ExercitareMistakeDetailFor(id: mistakeID)
                        } else {
                            ExercitareEmpty(symbol: "book.closed", text: "这道错题已不存在").frame(minHeight: 300)
                        }
                    }
                    .padding(22)
                }
                .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.white))
                .padding(.horizontal, 10).padding(.bottom, 10)
            }
        }
        .background(ExercitareWindowConfigurator(minSize: NSSize(width: 560, height: 480)))
        .frame(minWidth: 560, minHeight: 480)
        .preferredColorScheme(.light)
        .onAppear { OpenDetailWindow.handler = { id in openWindow(id: "mistake-detail", value: id) } }
    }
}

#endif

struct ExercitareMistakeDetailFor: View {
    @EnvironmentObject private var s: ExercitareStore
    let id: String

    var body: some View {
        ExercitareMistakeDetail().onAppear { s.selectedMistake = id }
    }
}

// MARK: - 整卷

struct ExercitarePapersView: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact

    var body: some View {
        let p = s.papers.first { $0.id == s.selectedPaper } ?? s.papers.first
        if compact {
            VStack(spacing: 10) {
                if let p {
                    Menu {
                        ForEach(s.papers) { x in Button(x.name) { s.selectedPaper = x.id } }
                    } label: {
                        HStack {
                            Text(p.name).font(ExercitareTheme.font(14, .semibold)).lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.down")
                        }
                        .padding(.horizontal, 14).frame(height: 42)
                        .background(RoundedRectangle(cornerRadius: 14).fill(.white))
                    }
                }
                paperDetail(p)
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                paperList(current: p).frame(width: 330)
                paperDetail(p)
            }
        }
    }

    private func paperList(current p: ExercitarePaper?) -> some View {
        ScrollView {
            VStack(spacing: 4) {
                if s.papers.isEmpty { Text(verbatim: "还没有整卷。").font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub).padding(20) }
                ForEach(s.papers) { x in
                    Button { s.selectedPaper = x.id } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text(verbatim: x.kind).font(ExercitareTheme.font(11.5, .semibold)).foregroundStyle(ExercitareTheme.sub); Spacer(); Text(verbatim: x.at).font(ExercitareTheme.font(11.5)).foregroundStyle(ExercitareTheme.sub) }
                            Text(verbatim: x.name).font(ExercitareTheme.font(14, .semibold))
                            Text(verbatim: "\(x.items.count) 题 · 做错 \(x.items.filter { $0.mark == .no }.count) · 漏答 \(x.items.filter { $0.mark == .skip }.count)").font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(x.id == p?.id ? ExercitareTheme.blueSoft : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
        }
        .background(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous).fill(.white))
        .clipShape(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous))
    }

    private func paperDetail(_ p: ExercitarePaper?) -> some View {
        ExercitarePane {
            if let p {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(verbatim: p.name).font(ExercitareTheme.font(20, .semibold))
                        Spacer()
                        ExercitareChip(text: "做对 \(p.items.filter { $0.mark == .ok }.count)", tone: .green)
                        ExercitareChip(text: "做错 \(p.items.filter { $0.mark == .no }.count)", tone: .pink)
                        ExercitareChip(text: "漏答 \(p.items.filter { $0.mark == .skip }.count)", tone: .yellow)
                    }
                    Text(verbatim: "整卷里的题不会自动变成错题。做对和漏答的题都保留在这里，由你决定哪些收进错题本。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                    ForEach(Array(p.items.enumerated()), id: \.offset) { i, it in
                        let q = s.question(it.q)
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: 4) {
                                Text(verbatim: "\(i + 1).").font(ExercitareTheme.font(15, .bold))
                                ExercitareMathText(q.stem, size: 15)
                            }
                            HStack(spacing: 8) {
                                ExercitareSegmented(items: [(ExercitarePaperMark.ok, "做对"), (.no, "做错"), (.skip, "漏答")], selection: Binding(
                                    get: { it.mark }, set: { s.setMark(paper: p.id, index: i, $0) }), small: true)
                                Spacer()
                                if it.mark == .no || it.mark == .skip {
                                    if let mid = it.mistakeID, s.mistake(mid) != nil {
                                        Button("已在错题本，查看") { s.openMistake(mid) }.buttonStyle(.plain).font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.blueDark)
                                    } else {
                                        Button { s.addPaperMistake(paper: p.id, index: i) } label: { Label("收进错题本", systemImage: "book.closed") }.buttonStyle(.exercitare(.normal, small: true))
                                    }
                                } else if it.mark == .pending {
                                    Text(verbatim: "还没有标记").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                                }
                            }
                        }
                        .padding(.top, 12)
                        .overlay(alignment: .top) { Rectangle().fill(ExercitareTheme.line).frame(height: 1) }
                    }
                }
            } else {
                ExercitareEmpty(symbol: "doc", text: "新建一份整卷，逐题记录对错").frame(minHeight: 300)
            }
        }
    }
}

// MARK: - 错题/教材旁的 AI 面板

struct ExercitareAIPanel: View {
    @EnvironmentObject private var s: ExercitareStore
    let link: ExercitareLink
    @State private var showSources = false

    private var session: ExercitareSession? {
        let key = "\(link.kind.rawValue):\(link.id)"
        return s.sessions.first { $0.context == key }
    }

    var body: some View {
        let info = s.sourceInfo(link)
        let ss = session
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").font(.system(size: 13)).foregroundStyle(.white)
                    .frame(width: 28, height: 28).background(Circle().fill(LinearGradient(colors: [ExercitareTheme.cyan, ExercitareTheme.blue], startPoint: .topLeading, endPoint: .bottomTrailing)))
                Text(verbatim: "AI 导师").font(ExercitareTheme.font(15, .semibold))
                Spacer()
                ExercitareChip(text: s.isLive ? "真实模型" : "演示", tone: .yellow)
                    .help(s.isLive ? "真实模型回答，请核对" : "演示数据，示例回答")
                if let ss {
                    ExercitareIconButton(symbol: "arrow.up.left.and.arrow.down.right", label: "在 AI 导师中展开", size: 28) {
                        s.openTutorSession(ss.id)
                    }
                }
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(ExercitareTheme.faint).frame(width: 24, height: 24)
                }
                .buttonStyle(.plain).accessibilityLabel("收起 AI 导师面板")
            }
            .padding(.leading, 16).padding(.trailing, 14).padding(.vertical, 14)
            if let info {
                Button { showSources = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: info.symbol).font(.system(size: 12))
                        Text(verbatim: "依据：\(info.name)").lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    }
                    .font(ExercitareTheme.font(12, .semibold)).foregroundStyle(ExercitareTheme.blueDark)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: 0xF1F6FE)))
                }
                .buttonStyle(.plain).accessibilityLabel("查看和管理对话来源").padding(.horizontal, 14)
            }
            if let ss {
                ExercitareTutorConversation(sessionID: ss.id, compact: true,
                                    empty: link.kind == .section ? "读到不懂的地方，选中文字就能提问。" : "卡住了？先要一条提示，不急着看答案。")
            } else {
                ExercitareEmpty(symbol: "sparkles", text: "正在准备这道题的对话…").frame(minHeight: 180)
            }
        }
        .background(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous).fill(.white))
        .clipShape(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous))
        .onAppear { _ = s.contextSession(link) }
        .sheet(isPresented: $showSources) {
            if let ss {
                ExercitareTutorSourcesView(session: ss)
                    .padding(12).presentationDetents([.medium, .large])
            }
        }
    }

    private func close() {
        s.aiPanelPresented = false
        if link.kind == .mistake { s.aiPanelMistake = false } else { s.aiPanelReader = false }
    }
}

/// 对话消息列表（导师页与侧边面板共用）
struct ExercitareMessagesView: View {
    @EnvironmentObject private var s: ExercitareStore
    let sessionID: String?
    var compact = false
    var empty = "从下面选一个问题开始，或直接输入你的疑问。"

    var body: some View {
        let ss = sessionID.flatMap { s.session($0) }
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 14 : 18) {
                    if let ss, !ss.messages.isEmpty || ss.busy {
                        ForEach(ss.messages) { m in message(m, in: ss).id(m.id) }
                        if ss.busy {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(verbatim: "正在思考…").font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub)
                            }
                            .id("busy")
                        }
                    } else {
                        ExercitareEmpty(symbol: "sparkles", text: empty).frame(minHeight: 140)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(compact ? 16 : 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: ss?.messages.count) { _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: ss?.busy) { _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    @ViewBuilder
    private func message(_ m: ExercitareMessage, in ss: ExercitareSession) -> some View {
        if m.role == .user {
            HStack {
                Spacer(minLength: 30)
                ExercitareMathText(m.text, size: compact ? 13.5 : 15, weight: .medium)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous).fill(ExercitareTheme.blueSoft))
            }
        } else {
            HStack(alignment: .top, spacing: 12) {
                if !compact {
                    Image(systemName: "sparkles").font(.system(size: 14)).foregroundStyle(.white)
                        .frame(width: 32, height: 32).background(Circle().fill(LinearGradient(colors: [ExercitareTheme.cyan, ExercitareTheme.blue], startPoint: .topLeading, endPoint: .bottomTrailing)))
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(ExercitareLatex.normalizeTutor(m.text).components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        ExercitareMathText(line, size: compact ? 14 : 15, lineSpacing: 6)
                    }
                    if let provider = m.provider, let model = m.model {
                        Text(verbatim: "\(provider) · \(model)").font(ExercitareTheme.font(11)).foregroundStyle(ExercitareTheme.sub)
                    }
                    if let uncertainty = m.uncertainty, !uncertainty.isEmpty {
                        Text(verbatim: "不确定性：\(uncertainty)").font(ExercitareTheme.font(11.5)).foregroundStyle(ExercitareTheme.sub)
                    }
                    HStack(alignment: .center, spacing: 8) {
                        ExercitareFlow(spacing: 6, lineSpacing: 6) {
                            ForEach(Array(m.cites.enumerated()), id: \.offset) { _, c in
                                if let info = s.sourceInfo(c) {
                                    Button { s.open(c) } label: {
                                        Label(info.name, systemImage: info.symbol).font(ExercitareTheme.font(12, .semibold)).lineLimit(1).foregroundStyle(ExercitareTheme.blueDark)
                                            .padding(.horizontal, 11).frame(height: 26)
                                            .background(Capsule().fill(Color(hex: 0xF1F6FE))).overlay(Capsule().stroke(Color(hex: 0xD3E4FD)))
                                    }
                                    .buttonStyle(.plain).help("打开原文")
                                }
                            }
                        }
                        Spacer(minLength: 0)
                        if let nid = m.savedNote, s.note(nid) != nil {
                            Button("查看笔记") { s.openNote(nid) }.buttonStyle(.plain).font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.blueDark)
                        } else {
                            Button { s.saveReplyAsNote(session: ss.id, message: m.id) } label: { Label("存为笔记", systemImage: "doc.text") }
                                .buttonStyle(.plain).font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.blueDark)
                        }
                    }
                }
            }
        }
    }
}
