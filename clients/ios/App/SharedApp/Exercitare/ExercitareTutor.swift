import SwiftUI

// MARK: - AI 导师

struct ExercitareTutorPage: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact
    @State private var showSessions = false
    @State private var showSources = false

    var body: some View {
        ExercitareFit {
            VStack(alignment: .leading, spacing: 14) {
                let r = s.route(s.tutorMode == .assess ? .grade : .tutor)
                HStack(spacing: 10) {
                    ExercitareSegmented(items: [(ExercitareTutorMode.chat, "对话"), (.assess, "分步评估")], selection: $s.tutorMode)
                    Spacer()
                    if !compact { ExercitareChip(text: "今日 AI 调用 \(s.usedAI) / \(s.quota)") }
                    if s.isLive {
                        ExercitareChip(text: "服务端模型 · 逐次授权", symbol: "cloud")
                    } else {
                        Button { s.go(.models) } label: { ExercitareChip(text: r.label, symbol: r.cloud ? "cloud" : "cpu") }.buttonStyle(.plain).help("打开模型设置")
                    }
                }
                if s.tutorMode == .assess { ExercitareAssessView() } else { chat }
            }
        }
    }

    private var chat: some View {
        let ss = s.currentSession
        let r = s.route(.tutor)
        return Group {
            if compact {
                VStack(spacing: 10) {
                    HStack {
                        Button { showSessions = true } label: { Label("对话", systemImage: "list.bullet") }.buttonStyle(.exercitare(.normal, small: true))
                        Spacer()
                        Button { showSources = true } label: { Label("来源 \(ss.sources.count)", systemImage: "books.vertical") }.buttonStyle(.exercitare(.normal, small: true))
                    }
                    conversation(ss)
                }
                .sheet(isPresented: $showSessions) { ExercitareTutorSessionsView(current: ss, onSelect: { showSessions = false }).padding(12).presentationDetents([.medium, .large]) }
                .sheet(isPresented: $showSources) { sources(ss, r).padding(12).presentationDetents([.medium, .large]) }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    sessions(ss).frame(width: 210)
                    conversation(ss)
                    sources(ss, r).frame(width: 270)
                }
            }
        }
    }

    private func conversation(_ ss: ExercitareSession) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: ss.title).font(ExercitareTheme.font(15, .semibold)).lineLimit(1)
                Spacer()
                ExercitareChip(text: s.isLive ? "真实模型 · 请核对" : "演示 · 示例回答", tone: .yellow)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            .overlay(alignment: .bottom) { Rectangle().fill(ExercitareTheme.line).frame(height: 1) }
            ExercitareTutorConversation(sessionID: ss.id,
                                empty: ss.sources.isEmpty ? "先关联一道错题、一节教材或一条笔记。" : "从下面选一个问题开始，或直接输入你的疑问。")
        }
        .background(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous).fill(.white))
        .clipShape(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous))
        .frame(maxWidth: .infinity)
    }

    private func sessions(_ current: ExercitareSession) -> some View {
        ExercitareTutorSessionsView(current: current)
    }

    private func sources(_ ss: ExercitareSession, _ r: ExercitareResolvedRoute) -> some View {
        ExercitareTutorSourcesView(session: ss, route: r)
    }
}

struct ExercitareTutorModelPicker: View {
    @EnvironmentObject private var s: ExercitareStore
    let sessionID: String

    var body: some View {
        if let session = s.session(sessionID) {
            HStack(spacing: 8) {
                Image(systemName: s.isLive ? "cloud" : "cpu").foregroundStyle(ExercitareTheme.blueDark)
                Text(verbatim: "模型").font(ExercitareTheme.font(12.5, .medium))
                Spacer(minLength: 8)
                if s.isLive {
                    Picker(selection: Binding(get: { session.routeID }, set: { s.selectTutorModel($0, sessionID: session.id) })) {
                        if s.tutorModelOptions.isEmpty {
                            Text(verbatim: s.tutorModelLoadFailed ? "加载失败" : "正在加载…").tag(session.routeID)
                        } else if !s.tutorModelOptions.contains(where: { $0.id == session.routeID }) {
                            Text(verbatim: "所选模型已下线，请重新选择").tag(session.routeID)
                        }
                        ForEach(s.tutorModelOptions) { option in
                            Text(verbatim: option.label).tag(option.id)
                        }
                    } label: {
                        Text(verbatim: s.tutorModelLabel(for: session)).lineLimit(1)
                    }
                    .pickerStyle(.menu).labelsHidden()
                    .disabled(session.busy || s.tutorModelOptions.isEmpty)
                    .accessibilityLabel("导师模型")
                    .task { await s.liveLoadTutorModels() }
                    if s.tutorModelLoadFailed, s.tutorModelOptions.isEmpty {
                        Button { Task { await s.liveLoadTutorModels() } } label: { Text(verbatim: "重试") }
                            .buttonStyle(.plain).foregroundStyle(ExercitareTheme.blueDark)
                            .accessibilityLabel("重新加载导师模型")
                    }
                } else {
                    Button { s.go(.models) } label: {
                        Text(verbatim: s.route(.tutor).label).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("导师模型设置")
                }
            }
            .font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color(hex: 0xF5F6F9))
            .overlay(alignment: .bottom) { Rectangle().fill(ExercitareTheme.line).frame(height: 1) }
        }
    }
}

struct ExercitareTutorConversation: View {
    @EnvironmentObject private var s: ExercitareStore
    let sessionID: String
    var compact = false
    var empty = "从下面选一个问题开始，或直接输入你的疑问。"

    var body: some View {
        if let ss = s.session(sessionID) {
            VStack(spacing: 0) {
                ExercitareTutorModelPicker(sessionID: ss.id)
                ExercitareMessagesView(sessionID: ss.id, compact: compact, empty: empty)
                let suggestions = ss.busy ? [] : s.suggestions(for: ss)
                if !suggestions.isEmpty {
                    ExercitareFlow(spacing: 6, lineSpacing: 6) {
                        ForEach(Array(suggestions.enumerated()), id: \.offset) { _, question in
                            Button { s.sendTutor(question, to: ss.id) } label: {
                                Text(verbatim: question).font(ExercitareTheme.font(12.5, .medium)).foregroundStyle(ExercitareTheme.blueDark)
                                    .padding(.horizontal, 12).frame(height: 30).background(Capsule().fill(.white)).overlay(Capsule().stroke(Color(hex: 0xD3E4FD)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, compact ? 14 : 20).padding(.bottom, 10).frame(maxWidth: .infinity, alignment: .leading)
                }
                composer(ss)
            }
        } else {
            ExercitareEmpty(symbol: "bubble.left.and.bubble.right", text: "对话不存在，请重新选择。")
        }
    }

    private func composer(_ ss: ExercitareSession) -> some View {
        let draft = Binding(get: { s.tutorDraft(for: ss.id) }, set: { s.setTutorDraft($0, for: ss.id) })
        return VStack(spacing: 8) {
            TextField("输入问题，回车发送", text: draft, axis: .vertical)
                .textFieldStyle(.plain).font(ExercitareTheme.font(compact ? 13.5 : 14)).lineLimit(1...5)
                .onSubmit { s.sendTutor(draft.wrappedValue, to: ss.id) }
                .accessibilityLabel("向 AI 导师提问")
            HStack {
                Toggle("", isOn: Binding(get: { ss.reveal }, set: { _ in s.toggleReveal(ss.id) })).toggleStyle(ExercitareSwitchStyle()).labelsHidden().accessibilityLabel("允许给出答案")
                Text(verbatim: ss.reveal ? "允许答案" : "只给提示").font(ExercitareTheme.font(12.5))
                Spacer()
                Button { s.sendTutor(draft.wrappedValue, to: ss.id) } label: { Label("发送", systemImage: "arrow.up") }
                    .buttonStyle(.exercitare(.primary, small: compact))
                    .disabled(ss.busy || draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(compact ? 12 : 14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(hex: 0xF5F6F9)))
        .padding(compact ? 10 : 14)
    }
}

struct ExercitareTutorSessionsView: View {
    @EnvironmentObject private var s: ExercitareStore
    let current: ExercitareSession
    var onSelect: (() -> Void)?

    var body: some View {
        ExercitarePane(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(verbatim: "对话").font(ExercitareTheme.font(15.5, .semibold))
                    Spacer()
                    ExercitareIconButton(symbol: "plus", label: "新对话", size: 34, bordered: true) { s.newSession(sources: []) }
                }
                .padding(.horizontal, 6).padding(.bottom, 6)
                ForEach(s.sessions) { session in
                    HStack(spacing: 0) {
                        Button { s.tutorSession = session.id; onSelect?() } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: session.title).font(ExercitareTheme.font(13.5, .semibold)).lineLimit(1)
                                Text(verbatim: (session.context == nil ? "" : "关联学习 · ") + "\(session.messages.count) 条消息")
                                    .font(ExercitareTheme.font(11.5)).foregroundStyle(ExercitareTheme.sub)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button { s.deleteSession(session.id) } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(ExercitareTheme.faint).frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain).accessibilityLabel("删除对话「\(session.title)」")
                    }
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(session.id == current.id ? ExercitareTheme.blueSoft : .clear))
                }
            }
        }
    }
}

struct ExercitareTutorSourcesView: View {
    @EnvironmentObject private var s: ExercitareStore
    let session: ExercitareSession
    var route: ExercitareResolvedRoute?

    var body: some View {
        let resolvedRoute = route ?? s.route(.tutor)
        ExercitarePane {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(verbatim: "依据的来源").font(ExercitareTheme.font(15.5, .semibold))
                    Spacer()
                    Text(verbatim: "\(session.sources.filter { s.sourceInfo($0) != nil }.count) / 4").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                }
                if session.sources.filter({ s.sourceInfo($0) != nil }).isEmpty {
                    Text(verbatim: "还没有关联来源。导师不会凭空回答。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                }
                ForEach(Array(session.sources.enumerated()), id: \.offset) { index, link in
                    if let info = s.sourceInfo(link) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: info.symbol).font(.system(size: 13)).foregroundStyle(ExercitareTheme.blueDark)
                                .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ExercitareTheme.blueSoft))
                            VStack(alignment: .leading, spacing: 2) {
                                Button { s.open(link) } label: { Text(verbatim: info.name).font(ExercitareTheme.font(13.5, .semibold)).foregroundStyle(ExercitareTheme.blueDark).multilineTextAlignment(.leading) }.buttonStyle(.plain)
                                Text(verbatim: info.sub).font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                                ExercitareMathText(info.excerpt, size: 12.5, lineSpacing: 3).lineLimit(3)
                            }
                            Spacer(minLength: 0)
                            Button { s.removeSource(session: session.id, at: index) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(ExercitareTheme.faint) }
                                .buttonStyle(.plain).accessibilityLabel("移除来源")
                        }
                        .padding(12).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ExercitareTheme.field))
                    }
                }
                Button { s.tutorSession = session.id; s.modal = .sources } label: { Label("添加来源", systemImage: "plus").frame(maxWidth: .infinity) }
                    .buttonStyle(.exercitare(.normal, wide: true)).disabled(session.sources.count >= 4)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.shield").font(.system(size: 14)).foregroundStyle(ExercitareTheme.blue)
                    Text(verbatim: "只发送你关联的原文和问题，不包含图片。" + (s.isLive || resolvedRoute.cloud ? "当前使用云端模型，每次发送前都会预览。" : "当前使用本地模型，内容不离开这台设备。"))
                        .font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                }
                .padding(10).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0xF1F6FE)))
            }
        }
    }
}

// MARK: - 分步评估

struct ExercitareAssessView: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        if s.mistake(s.assess.mistakeID) == nil {
            ExercitareEmpty(symbol: "book.closed", text: "先选一道错题再评估。")
                .onAppear { if let m = s.mistakes.first { s.startAssess(m.id) } }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    stepper
                    ExercitareAdaptiveStack {
                        VStack(alignment: .leading, spacing: 12) { body(for: s.assess.step) }
                            .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
                        tips.frame(maxWidth: 300)
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }

    private var stepper: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(["解题过程", "评分量规", "AI 暂定评分", "我的复核"].enumerated()), id: \.offset) { i, t in
                    let n = i + 1, cur = s.assess.step
                    HStack(spacing: 8) {
                        ZStack {
                            Circle().fill(n == cur ? ExercitareTheme.blue : (n < cur ? ExercitareTheme.greenSoft : Color(hex: 0xEEF0F4)))
                            if n < cur { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ExercitareTheme.greenInk) }
                            else { Text(verbatim: "\(n)").font(ExercitareTheme.font(12)).foregroundStyle(n == cur ? .white : ExercitareTheme.sub) }
                        }
                        .frame(width: 26, height: 26)
                        Text(verbatim: t).font(ExercitareTheme.font(13, n == cur ? .semibold : .medium)).foregroundStyle(n == cur ? ExercitareTheme.blueDark : ExercitareTheme.sub)
                    }
                    .padding(.leading, 6).padding(.trailing, 16).padding(.vertical, 6).background(Capsule().fill(.white))
                }
            }
            .padding(.bottom, 2)
        }
    }

    @ViewBuilder
    private func body(for step: Int) -> some View {
        let m = s.mistake(s.assess.mistakeID)!
        switch step {
        case 1:
            ExercitareLabeled(title: "选择错题") {
                ExercitareSelect(options: s.mistakes.map { ($0.id, "\(s.kp($0.kp).name) · \(ExercitareText.plain($0.stem).prefix(26))") },
                         selection: Binding(get: { s.assess.mistakeID }, set: { s.startAssess($0) }))
            }
            ExercitareMathText(m.stem, size: 16, lineSpacing: 6)
            ExercitareLabeled(title: "确认你的解题过程（由手写转录而来，可以修改）") {
                TextEditor(text: Binding(get: { s.assess.text }, set: { s.assess.text = $0; s.resetAssessResult() })).exercitareEditor(minHeight: 90).frame(height: 104)
            }
            Text(verbatim: "只评估你确认过的文字，不读取图片，也不自动带上参考答案。" + (!s.isLive && ExercitareSeed.assessScripts[m.id] == nil ? "演示原型只为两道内置错题准备了评分脚本，其他题目会返回「证据不足」。" : ""))
                .font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            if s.isLive {
                Toggle("我已逐字核对原始证据和上面的文字", isOn: Binding(get: { s.assess.confirmed }, set: { s.assess.confirmed = $0 }))
                Button("下一步") { s.assessGo(2) }.buttonStyle(.exercitare(.primary)).disabled(s.assess.busy || !s.assess.confirmed)
            } else {
                HStack { Spacer(); Button("下一步") { s.assessGo(2) }.buttonStyle(.exercitare(.primary)) }
            }
        case 2:
            Text(verbatim: "量规由你来定：把解答拆成几步，每一步值多少分。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            ForEach(Array(s.assess.rubric.enumerated()), id: \.element.id) { i, r in
                HStack(spacing: 10) {
                    Text(verbatim: "\(i + 1)").font(ExercitareTheme.font(12, .semibold)).foregroundStyle(ExercitareTheme.blueDark).frame(width: 26, height: 26).background(Circle().fill(ExercitareTheme.blueSoft))
                    TextField("评分标准", text: Binding(get: { s.assess.rubric[i].criterion }, set: { s.assess.rubric[i].criterion = $0; s.resetAssessResult() })).exercitareField()
                    Stepper(value: Binding(get: { s.assess.rubric[i].max }, set: { s.assess.rubric[i].max = max(1, min(20, $0)); s.resetAssessResult() }), in: 1...20) {
                        Text(verbatim: "\(r.max) 分").font(ExercitareTheme.font(13)).frame(width: 40, alignment: .trailing)
                    }
                    .fixedSize()
                    Button { s.assess.rubric.remove(at: i); s.resetAssessResult() } label: { Image(systemName: "trash") }
                        .buttonStyle(ExercitareIconButtonStyle(size: 34, bordered: true)).disabled(s.assess.rubric.count <= 1).accessibilityLabel("删除第 \(i + 1) 步")
                }
            }
            HStack {
                Button { s.assess.rubric.append(ExercitareRubricItem(criterion: "", max: 2)); s.resetAssessResult() } label: { Label("添加一步", systemImage: "plus") }
                    .buttonStyle(.exercitare(.normal, small: true)).disabled(s.assess.rubric.count >= 8)
                Spacer()
                Text(verbatim: "满分 \(s.assessTotal) 分").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            }
            HStack { Spacer(); Button("上一步") { s.assessGo(1) }.buttonStyle(.exercitare); Button("下一步") { s.assessGo(3) }.buttonStyle(.exercitare(.primary)) }
        case 3:
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "将要发送的内容").font(ExercitareTheme.font(11.5, .semibold)).foregroundStyle(ExercitareTheme.sub)
                Text(verbatim: s.assess.text).font(ExercitareTheme.font(14))
                Text(verbatim: "评分量规").font(ExercitareTheme.font(11.5, .semibold)).foregroundStyle(ExercitareTheme.sub).padding(.top, 6)
                ForEach(Array(s.assess.rubric.enumerated()), id: \.element.id) { i, r in Text(verbatim: "\(i + 1). \(r.criterion)（\(r.max) 分）").font(ExercitareTheme.font(14)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ExercitareTheme.field))
            if let res = s.assess.result {
                let found = res.filter { $0.points != nil }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(found.reduce(0) { $0 + ($1.points ?? 0) })").font(.system(size: 34, weight: .semibold))
                    Text(verbatim: "/ \(s.assessTotal) 分 · 暂定").foregroundStyle(ExercitareTheme.sub)
                    Spacer()
                    ExercitareChip(text: "\(found.count) / \(res.count) 步找到了证据", tone: .yellow)
                }
                ForEach(Array(res.enumerated()), id: \.offset) { i, x in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(verbatim: "\(i + 1). \(s.assess.rubric[i].criterion)").font(ExercitareTheme.font(14, .semibold))
                            Spacer()
                            if let p = x.points { ExercitareChip(text: "\(p) / \(s.assess.rubric[i].max)", tone: .green) } else { ExercitareChip(text: "证据不足，未评分", tone: .pink) }
                        }
                        if !x.evidence.isEmpty { Text(verbatim: "「\(x.evidence)」").font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub) }
                        ExercitareMathText(x.feedback, size: 14)
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ExercitareTheme.field))
                }
                Text(verbatim: s.isLive ? "这是模型暂定评分。每一步都必须引用你写下的原文作为证据，找不到就不评分；请继续人工复核。" : "这是示例评分。每一步都必须引用你写下的原文作为证据，找不到就不评分；总分由应用相加，不采用模型给出的总分。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                HStack { Spacer(); Button("上一步") { s.assessGo(2) }.buttonStyle(.exercitare); Button("下一步：我来复核") { s.assessGo(4) }.buttonStyle(.exercitare(.primary)) }
            } else {
                HStack {
                    Spacer()
                    Button("上一步") { s.assessGo(2) }.buttonStyle(.exercitare)
                    Button { s.assessRun() } label: { Label(s.assess.busy ? "正在评分…" : (s.isLive ? "预览并评分" : "开始评分（示例）"), systemImage: "sparkles") }.buttonStyle(.exercitare(.primary)).disabled(s.assess.busy)
                }
            }
        default:
            if s.assess.saved, let res = s.assess.result {
                let ai = res.reduce(0) { $0 + ($1.points ?? 0) }, mine = s.assess.review.reduce(0, +)
                ExercitareNoticeBox(title: "已保存", tone: .green) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: "我的复核 \(mine) / \(s.assessTotal) 分").font(ExercitareTheme.font(16, .bold))
                        Text(verbatim: "AI 暂定 \(ai) 分。复核结果已写进这道错题的记录，不改变掌握度。").font(ExercitareTheme.font(14))
                    }
                }
                HStack { Spacer(); Button("回到这道错题") { s.openMistake(m.id) }.buttonStyle(.exercitare); Button("再评估一道") { s.startAssess(m.id) }.buttonStyle(.exercitare(.primary)) }
            } else if let res = s.assess.result {
                Text(verbatim: "AI 的分数只是参考，以你的判断为准。两个分数分开保存。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                if s.isLive {
                    Picker("本人复核决定", selection: $s.assess.decision) {
                        Text("接受暂定结果").tag("accepted")
                        Text("修改后保存").tag("revised")
                        Text("拒绝暂定结果").tag("rejected")
                    }
                }
                ForEach(Array(s.assess.rubric.enumerated()), id: \.element.id) { i, r in
                    HStack(spacing: 10) {
                        Text(verbatim: "\(i + 1)").font(ExercitareTheme.font(12, .semibold)).foregroundStyle(ExercitareTheme.blueDark).frame(width: 26, height: 26).background(Circle().fill(ExercitareTheme.blueSoft))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: r.criterion).font(ExercitareTheme.font(14))
                            Text(verbatim: "AI：" + (res[i].points.map { "\($0) 分" } ?? "未评分")).font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                        }
                        Spacer()
                        Stepper(value: Binding(get: { s.assess.review.indices.contains(i) ? s.assess.review[i] : 0 }, set: { if s.assess.review.indices.contains(i) { s.assess.review[i] = $0 } }), in: 0...r.max) {
                            Text(verbatim: "\(s.assess.review.indices.contains(i) ? s.assess.review[i] : 0) / \(r.max)").font(ExercitareTheme.font(13).monospacedDigit()).frame(width: 52, alignment: .trailing)
                        }
                        .fixedSize()
                    }
                    if s.isLive, res.indices.contains(i) {
                        TextField("此步骤原始证据或不支持说明（必填）", text: Binding(
                            get: { res[i].evidence },
                            set: { s.assess.result?[i].evidence = $0 }
                        )).exercitareField()
                    }
                }
                ExercitareLabeled(title: "复核备注（可选）") { TextField("例如：下次先判断对称轴的位置", text: $s.assess.note).exercitareField() }
                HStack {
                    Text(verbatim: "AI 暂定 \(res.reduce(0) { $0 + ($1.points ?? 0) }) 分 · 我的复核 \(s.assess.review.reduce(0, +)) / \(s.assessTotal) 分").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                    Spacer()
                    Button("上一步") { s.assessGo(3) }.buttonStyle(.exercitare)
                    Button("保存复核") { s.assessSave() }.buttonStyle(.exercitare(.primary))
                }
            }
        }
    }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "分步评估怎么用").font(ExercitareTheme.font(15.5, .semibold))
            ForEach(["评分依据是你自己定的量规，不是统一标准。", "AI 只看你确认过的文字；每一步要引用原文作证据，找不到就不评分。", "结果是暂定的，最后以你的复核为准，也不会改变掌握度。"], id: \.self) { t in
                HStack(alignment: .top, spacing: 8) {
                    Circle().fill(ExercitareTheme.blue).frame(width: 6, height: 6).padding(.top, 7)
                    Text(verbatim: t).font(ExercitareTheme.font(13.5)).foregroundStyle(Color(hex: 0x4A4E59))
                }
            }
            if let m = s.mistake(s.assess.mistakeID) {
                Text(verbatim: "这道题").font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.sub).padding(.top, 10)
                ExercitareMathText(m.stem, size: 14)
                Text(verbatim: "\(s.kp(m.kp).name) · \(m.source)").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
    }
}
