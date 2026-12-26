import SwiftUI

struct ExercitareResolvedRoute {
    let provider: ExercitareProvider
    let model: String
    var cloud: Bool { !provider.local }
    var label: String { "\(provider.short) · \(model)" }
}

struct ExercitareSourceInfo {
    let symbol: String
    let name: String
    let sub: String
    let excerpt: String
}

// MARK: - 模型路由与用量

extension ExercitareStore {
    func provider(_ id: String) -> ExercitareProvider { providers.first { $0.id == id } ?? providers[0] }

    func route(_ t: ExercitareTask) -> ExercitareResolvedRoute {
        let r = routes[t] ?? ExercitareRoute("ollama", "qwen2.5:14b")
        return ExercitareResolvedRoute(provider: provider(r.provider), model: r.model)
    }

    /// 已启用并配置好的服务商提供的全部模型
    var availableModels: [(tag: String, label: String)] {
        providers.filter(\.ready).flatMap { p in p.models.map { (tag: "\(p.id)|\($0)", label: "\(p.short) · \($0)") } }
    }

    func needsPreview(_ t: ExercitareTask) -> Bool { route(t).cloud || alwaysPreview }

    @discardableResult
    func useAI(_ k: ExercitareUsage) -> Bool {
        if usedAI >= quota {
            toast("今天的 \(quota) 次 AI 调用已经用完，明天恢复")
            return false
        }
        usage[k, default: 0] += 1
        return true
    }

    /// 服务商变化后，把不可用的路由改回第一个可用模型
    func fixRoutes() {
        guard let first = availableModels.first.flatMap({ ExercitareRoute(tag: $0.tag) }) else { return }
        let ok: (ExercitareRoute) -> Bool = { r in self.availableModels.contains { $0.tag == r.tag } }
        for t in ExercitareTask.allCases where !(routes[t].map(ok) ?? false) { routes[t] = first }
        if !ok(fallback) { fallback = first }
        if embed.model == "qwen", !provider("qwen").ready { embed.model = "lm"; embed.stale = true }
    }

    var crossVerifyDisabled: Bool {
        routes[.gen]?.provider == routes[.verify]?.provider
    }

    func toggleProvider(_ id: String) {
        guard let i = providers.firstIndex(where: { $0.id == id }) else { return }
        if providers[i].ready, providers.filter(\.ready).count == 1 { toast("至少保留一个可用的服务商"); return }
        providers[i].on.toggle()
        providers[i].test = nil
        fixRoutes()
    }

    func setProvider(_ id: String, url: String? = nil, key: String? = nil) {
        guard let i = providers.firstIndex(where: { $0.id == id }) else { return }
        let old = providers[i]
        if let url { providers[i].url = url.trimmingCharacters(in: .whitespaces) }
        if let key { providers[i].key = key.trimmingCharacters(in: .whitespaces) }
        if providers.filter(\.ready).isEmpty {
            providers[i] = old
            toast("至少保留一个可用的服务商")
            return
        }
        providers[i].test = nil
        providers[i].installed = nil
        fixRoutes()
    }

    func testProvider(_ id: String) {
        guard let i = providers.firstIndex(where: { $0.id == id }) else { return }
        providers[i].test = ExercitareTestResult(state: .busy, message: "正在连接…")
        let p = providers[i]
        Task {
            var result: ExercitareTestResult
            var installed: [String]?
            if !p.local {
                try? await Task.sleep(nanoseconds: 500_000_000)
                result = ExercitareTestResult(state: .skip, message: p.key.isEmpty ? "还没有填写 API 密钥。" : "演示原型不会把密钥发到外部，这里没有真正连接。")
            } else {
                do {
                    guard let url = URL(string: p.url.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/models") else { throw URLError(.badURL) }
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 3
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    guard (resp as? HTTPURLResponse)?.statusCode == 200,
                          let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let items = json["data"] as? [[String: Any]] else { throw URLError(.badServerResponse) }
                    let ids = items.compactMap { $0["id"] as? String }
                    installed = ids
                    let missing = p.models.filter { !ids.contains($0) }
                    result = ExercitareTestResult(state: missing.isEmpty ? .ok : .warn,
                                          message: "已连接，本机装有 \(ids.count) 个模型。" + (missing.isEmpty ? "" : "还缺 \(missing.joined(separator: "、"))，可在终端运行 ollama pull \(missing[0])"))
                } catch {
                    result = ExercitareTestResult(state: .bad, message: "连接不上。请确认 Ollama 已经启动（终端运行 ollama serve），并检查服务地址。")
                }
            }
            if let k = providers.firstIndex(where: { $0.id == id }) {
                providers[k].test = result
                providers[k].installed = installed
            }
        }
    }

    // 知识库索引

    func reindex() {
        embedTask?.cancel()
        embed.progress = 4
        embedTask = Task {
            while !Task.isCancelled, embed.progress < 100 {
                try? await Task.sleep(nanoseconds: 120_000_000)
                embed.progress = min(100, embed.progress + 8)
            }
            guard !Task.isCancelled else { return }
            embed.progress = 0
            embed.stale = false
            embed.updatedAt = "今天 \(ExercitareDate.hm(Date()))"
            toast("索引已更新")
        }
    }
}

// MARK: - AI 导师

extension ExercitareStore {
    func loadTutorModelPreference(for scope: String) {
        tutorPreferenceScope = scope
        let key = "tutorRoute." + Data(scope.utf8).base64EncodedString()
        lastTutorRouteID = tutorModelDefaults.string(forKey: key) ?? ""
    }

    func persistTutorModelPreference() {
        guard let tutorPreferenceScope else { return }
        let key = "tutorRoute." + Data(tutorPreferenceScope.utf8).base64EncodedString()
        tutorModelDefaults.set(lastTutorRouteID, forKey: key)
    }

    func session(_ id: String) -> ExercitareSession? { sessions.first { $0.id == id } }
    var currentSession: ExercitareSession { session(tutorSession) ?? sessions.first ?? ExercitareSession(id: "tmp", title: "新对话", sources: []) }

    func sourceInfo(_ l: ExercitareLink) -> ExercitareSourceInfo? {
        switch l.kind {
        case .section:
            guard let s = sections.first(where: { $0.id == l.id }) else { return nil }
            return ExercitareSourceInfo(symbol: "books.vertical", name: "讲义 \(s.no) · \(s.title)", sub: "第 \(s.page) 页", excerpt: s.keySentence)
        case .mistake:
            guard let m = mistake(l.id) else { return nil }
            return ExercitareSourceInfo(symbol: "book.closed", name: "错题 · \(kp(m.kp).name)", sub: m.source, excerpt: m.stem)
        case .note:
            guard let n = note(l.id) else { return nil }
            return ExercitareSourceInfo(symbol: "doc.text", name: "笔记 · \(n.title.isEmpty ? "未命名" : n.title)", sub: n.at,
                                excerpt: n.body.components(separatedBy: "\n").first.flatMap { $0.isEmpty ? nil : $0 } ?? "（空白笔记）")
        case .file:
            guard let f = files.first(where: { $0.id == l.id }) else { return nil }
            return ExercitareSourceInfo(symbol: "doc", name: "资料 · \(f.name)", sub: f.size, excerpt: ExercitareSeed.chunks[f.id]?.first ?? "")
        }
    }

    @discardableResult
    func newSession(sources: [ExercitareLink], title: String = "新对话", context: String? = nil, select: Bool = true) -> String {
        let s = ExercitareSession(id: isLive ? UUID().uuidString.lowercased() : newID("t"), title: title, sources: sources, routeID: lastTutorRouteID, context: context)
        sessions.insert(s, at: 0)
        if select { tutorSession = s.id }
        return s.id
    }

    func tutorDraft(for sid: String) -> String { tutorDrafts[sid] ?? "" }

    func setTutorDraft(_ draft: String, for sid: String) {
        if draft.isEmpty { tutorDrafts.removeValue(forKey: sid) } else { tutorDrafts[sid] = draft }
    }

    func clearTutorDraft(for sid: String) { tutorDrafts.removeValue(forKey: sid) }

    func tutorModelLabel(for session: ExercitareSession) -> String {
        if session.routeID.isEmpty { return "跟随系统设置" }
        return tutorModelOptions.first { $0.id == session.routeID }?.label ?? "当前模型不可用"
    }

    func selectTutorModel(_ routeID: String, sessionID sid: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sid }), !sessions[index].busy else { return }
        let previous = sessions[index].routeID
        let previousLast = lastTutorRouteID
        lastTutorRouteID = routeID
        persistTutorModelPreference()
        guard previous != routeID else { return }
        sessions[index].routeID = routeID
        if tutorPreviewSessionID == sid {
            clearTutorPreview()
        }
        if isLive, liveSessionIDs.contains(sid) {
            sessions[index].busy = true
            liveSelectTutorModel(routeID, sessionID: sid, previous: previous, previousLast: previousLast)
        }
    }

    func openTutorSession(_ sid: String) {
        guard session(sid) != nil else { return }
        tutorSession = sid
        tutorMode = .chat
        aiPanelPresented = false
        go(.tutor)
    }

    /// 错题或教材旁边面板用的对话：没有就建一个，但不切走导师页当前对话
    func contextSession(_ l: ExercitareLink) -> String {
        let key = "\(l.kind.rawValue):\(l.id)"
        if let s = sessions.first(where: { $0.context == key }) { return s.id }
        return newSession(sources: [l], title: sourceInfo(l)?.name ?? "新对话", context: key, select: false)
    }

    func suggestions(for s: ExercitareSession) -> [String] {
        guard let f = s.sources.first(where: { sourceInfo($0) != nil }) else { return [] }
        switch f.kind {
        case .section: return section(f.id).asks
        case .mistake: return ["给我一个提示", "下一步该怎么想？"]
        case .note: return ["这条笔记怎么用在题目里？"]
        case .file: return ["这份资料讲了什么？"]
        }
    }

    func sendTutor(_ q: String, to sid: String, confirmed: Bool = false) {
        let text = q.trimmingCharacters(in: .whitespacesAndNewlines)
        if isLive {
            liveSendTutor(text, to: sid, confirmed: confirmed)
            return
        }
        guard !text.isEmpty, let i = sessions.firstIndex(where: { $0.id == sid }), !sessions[i].busy else { return }
        if needsPreview(.tutor), !confirmed { modal = .preview(question: text, session: sid); return }
        guard useAI(.tutor) else { return }
        clearTutorDraft(for: sid)
        sessions[i].messages.append(ExercitareMessage(role: .user, text: text))
        if sessions[i].title == "新对话" { sessions[i].title = String(text.prefix(14)) }
        sessions[i].busy = true
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let k = sessions.firstIndex(where: { $0.id == sid }) else { return }
            let (reply, cites) = tutorReply(&sessions[k], question: text)
            sessions[k].messages.append(ExercitareMessage(role: .assistant, text: reply, cites: cites))
            sessions[k].busy = false
            touch()
        }
    }

    private func tutorReply(_ s: inout ExercitareSession, question q: String) -> (String, [ExercitareLink]) {
        let sources = s.sources.filter { sourceInfo($0) != nil }
        guard let first = sources.first else {
            return ("我只依据你的资料来回答。请先在右侧关联一道错题、一节教材或一条笔记，再把问题发给我。", [])
        }
        var text: String
        switch first.kind {
        case .mistake:
            let m = mistake(first.id)!
            if s.reveal {
                text = "完整思路：\(m.solution.isEmpty ? "这道题还没有填写解析。" : m.solution)\n所以答案是 \(m.answer)。建议合上答案，再独立做一遍。"
            } else if m.hints.isEmpty {
                text = "这道题考查的是「\(kp(m.kp).name)」。先说说你的思路：你打算从哪一步入手？\n如果需要完整解析，可以打开「允许给出答案」。"
            } else {
                let n = s.stage
                text = n < m.hints.count
                    ? (n == 0 ? "先不看答案，我们一步一步来。\n" : "") + m.hints[n]
                    : "你已经走到最后一步了。把前面两步连起来写一遍；如果还是卡住，打开「允许给出答案」，我会给出完整解析。"
                s.stage += 1
            }
        case .section:
            let o = section(first.id)
            let quote = q.range(of: "「(.+?)」", options: .regularExpression).map { String(q[$0]).dropFirst().dropLast() }.map(String.init)
            let scripted = first.id == "s32" ? Self.scriptedAnswers.first { q.range(of: $0.pattern, options: .regularExpression) != nil }?.text : nil
            let norm: (String) -> String = { ExercitareText.plain($0).replacingOccurrences(of: "[\\s−-]", with: "", options: .regularExpression) }
            let key = o.keySentence
            let isKey = quote.map { norm(key).contains(norm($0)) || norm($0).contains(norm(key)) } ?? false
            text = (quote.map { "你划出的是「\($0)」。\n" } ?? "")
                + (scripted ?? (isKey ? "这正是本节最关键的一句。\n\(o.coach)" : "讲义 \(o.no) 里最关键的一句是：「\(key)」\n\(o.coach)"))
        case .note:
            let n = note(first.id)!
            text = "你的笔记《\(n.title.isEmpty ? "未命名" : n.title)》里记着：「\(n.body.components(separatedBy: "\n").first ?? "（空白）")」\n试着用这条方法回答刚才的问题，把第一步写给我看。"
        case .file:
            text = "这份资料里提到：「\(ExercitareSeed.chunks[first.id]?.first ?? "")」\n你想从哪一部分开始？"
        }
        return (text, sources)
    }

    static let scriptedAnswers: [(pattern: String, text: String)] = [
        ("对称", #"把图上横坐标为 1 和 3 的两个点放在一起看，它们到 2 的距离都是 1。"# + "\n" + #"代入后平方项分别是 $(-1)^2$ 和 $1^2$，都等于 1；再减去同一个 1，高度相同。这样的点总是成对出现，正中间就是对称轴 $x=2$。"#),
        (#"加\s*2|\+\s*2"#, "还是用同一个办法：找出让平方项为零的位置。\n" + #"$x+2=0$，所以 $x=-2$。平方项的最小值仍然是 0，外面的 $-1$ 没变，所以新顶点是 $(-2,-1)$，在原来顶点的左边 4 个单位。"#),
        ("右|顶点|减\\s*2", "先别急着记「左加右减」。试着找一个数，让括号里的 $x-2$ 恰好为零。\n" + #"$x-2=0$，所以 $x=2$。这时平方项最小，函数值也最小：顶点在原点右侧 2 个单位、下方 1 个单位。"#)
    ]

    func removeSource(session sid: String, at index: Int) {
        guard let i = sessions.firstIndex(where: { $0.id == sid }), sessions[i].sources.indices.contains(index) else { return }
        sessions[i].sources.remove(at: index)
    }

    func addSource(session sid: String, _ link: ExercitareLink) {
        guard let i = sessions.firstIndex(where: { $0.id == sid }) else { return }
        if sessions[i].sources.count >= 4 { toast("最多关联 4 个来源"); return }
        sessions[i].sources.append(link)
    }

    func toggleReveal(_ sid: String) {
        if let i = sessions.firstIndex(where: { $0.id == sid }) { sessions[i].reveal.toggle() }
    }

    func deleteSession(_ id: String) {
        clearTutorDraft(for: id)
        if isLive {
            liveDeleteTutorSession(id)
            return
        }
        sessions.removeAll { $0.id == id }
        if sessions.isEmpty { newSession(sources: []) }
        if !sessions.contains(where: { $0.id == tutorSession }) { tutorSession = sessions[0].id }
        touch()
    }

    func saveReplyAsNote(session sid: String, message mid: UUID) {
        guard let i = sessions.firstIndex(where: { $0.id == sid }),
              let k = sessions[i].messages.firstIndex(where: { $0.id == mid }) else { return }
        let q = k > 0 ? sessions[i].messages[k - 1].text : "导师摘录"
        let n = ExercitareNote(id: newID("n"), title: String(ExercitareText.plain(q).prefix(18)), body: sessions[i].messages[k].text + "\n（摘自 AI 导师的示例回答）",
                       at: "刚刚", link: sessions[i].sources.first { sourceInfo($0) != nil })
        notes.insert(n, at: 0)
        sessions[i].messages[k].savedNote = n.id
        touch()
        toast("已存入笔记")
    }

    /// 从首页向导师提问：关联当前教材，进入导师页
    func askFromHome(_ question: String) {
        let s = section(libSection)
        tutorMode = .chat
        let sid = newSession(sources: [ExercitareLink(kind: .section, id: s.id)], title: "\(s.no) \(s.title)")
        go(.tutor)
        if !question.trimmingCharacters(in: .whitespaces).isEmpty { sendTutor(question, to: sid) }
    }

    func askAbout(_ l: ExercitareLink) {
        switch l.kind {
        case .mistake: aiPanelMistake = true; openMistake(l.id)
        case .section: aiPanelReader = true; openSection(l.id)
        default:
            tutorMode = .chat
            newSession(sources: [l], title: sourceInfo(l)?.name ?? "新对话")
            go(.tutor)
        }
    }
}

// MARK: - 分步评估

extension ExercitareStore {
    func startAssess(_ mid: String) {
        if isLive {
            liveStartAssessment(mid)
            return
        }
        let script = ExercitareSeed.assessScripts[mid]
        assess = ExercitareAssessState(
            step: 1, mistakeID: mid, text: script?.text ?? "",
            rubric: script?.rubric.map { ExercitareRubricItem(criterion: $0.criterion, max: $0.max) }
                ?? [ExercitareRubricItem(criterion: "写出关键式子或思路", max: 4), ExercitareRubricItem(criterion: "计算过程", max: 4), ExercitareRubricItem(criterion: "结论", max: 2)])
    }

    var assessTotal: Int { assess.rubric.reduce(0) { $0 + $1.max } }

    func assessGo(_ n: Int) {
        if isLive {
            liveAssessGo(n)
            return
        }
        if n >= 2, assess.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { toast("先写下或确认你的解题过程"); return }
        if n >= 3, assess.rubric.contains(where: { $0.criterion.trimmingCharacters(in: .whitespaces).isEmpty || $0.max < 1 }) {
            toast("每一步都需要评分标准和不小于 1 的分值")
            return
        }
        if n >= 4, assess.result == nil { return }
        assess.step = n
    }

    func resetAssessResult() {
        assess.result = nil
        assessmentPreview = nil
    }

    func assessRun() {
        if isLive {
            liveAssessRun()
            return
        }
        guard !assess.busy, useAI(.grade) else { return }
        assess.busy = true
        Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            let script = ExercitareSeed.assessScripts[assess.mistakeID]
            let result: [ExercitareAssessStep] = assess.rubric.map { r in
                guard let s = script?.rubric.first(where: { $0.criterion == r.criterion.trimmingCharacters(in: .whitespaces) }) else {
                    return ExercitareAssessStep(points: nil, evidence: "", feedback: script != nil ? "示例评分脚本没有覆盖这条标准。" : "演示原型没有这道题的评分脚本。")
                }
                if s.evidence.isEmpty { return ExercitareAssessStep(points: nil, evidence: "", feedback: s.feedback) }
                if !assess.text.contains(s.evidence) { return ExercitareAssessStep(points: nil, evidence: "", feedback: "在你确认的文字里找不到对应的原文，无法评分。") }
                return ExercitareAssessStep(points: min(s.points, r.max), evidence: s.evidence, feedback: s.feedback)
            }
            assess.result = result
            assess.review = result.map { $0.points ?? 0 }
            assess.busy = false
            touch()
        }
    }

    func assessSave() {
        if isLive {
            liveAssessSave()
            return
        }
        guard let result = assess.result else { return }
        let ai = result.reduce(0) { $0 + ($1.points ?? 0) }
        let mine = assess.review.reduce(0, +)
        let note = assess.note.trimmingCharacters(in: .whitespaces)
        update(assess.mistakeID) { m in
            m.history.insert(ExercitareHistory(date: "今天", type: "分步评估", result: "AI 暂定 \(ai) 分 · 我的复核 \(mine) / \(assessTotal) 分" + (note.isEmpty ? "" : " · \(note)")), at: 0)
        }
        assess.saved = true
        toast("复核已保存")
    }
}

// MARK: - 知识库检索（演示：关键词匹配）

extension ExercitareStore {
    func kbChunks() -> [ExercitareChunk] {
        var out: [ExercitareChunk] = []
        for s in sections {
            let name = "讲义 \(s.no) · \(s.title)"
            out.append(ExercitareChunk(kind: .section, refID: s.id, paragraph: -1, symbol: "books.vertical", name: name, text: ExercitareText.plain(s.lead)))
            for (i, p) in s.paras.enumerated() {
                out.append(ExercitareChunk(kind: .section, refID: s.id, paragraph: i, symbol: "books.vertical", name: name, text: ExercitareText.plain(p)))
            }
        }
        for n in notes {
            for line in n.body.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(ExercitareChunk(kind: .note, refID: n.id, paragraph: nil, symbol: "doc.text", name: "笔记 · \(n.title.isEmpty ? "未命名" : n.title)", text: ExercitareText.plain(line)))
            }
        }
        for m in mistakes {
            out.append(ExercitareChunk(kind: .mistake, refID: m.id, paragraph: nil, symbol: "book.closed", name: "错题 · \(kp(m.kp).name)", text: ExercitareText.plain(m.stem + " " + m.solution)))
        }
        for f in files where !f.isTextbook {
            let paragraphs = f.paragraphs.isEmpty ? ExercitareSeed.chunks[f.id] ?? [] : f.paragraphs
            for t in paragraphs {
                out.append(ExercitareChunk(kind: .file, refID: f.id, paragraph: nil, symbol: "doc", name: "资料 · \(f.name)", text: t))
            }
        }
        return out
    }

    func kbTerms(_ q: String) -> [String] {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return [] }
        var terms = Set(t.split(separator: " ").map(String.init))
        terms.insert(t)
        if t.range(of: "[\\u4e00-\\u9fff]", options: .regularExpression) != nil {
            let chars = Array(t)
            for i in 0..<max(0, chars.count - 1) {
                let b = String(chars[i...i + 1])
                if !b.contains(" ") { terms.insert(b) }
            }
        }
        return terms.sorted { $0.count > $1.count }
    }

    func kbSearch(_ q: String) -> [ExercitareChunk] {
        let terms = kbTerms(q)
        guard !terms.isEmpty else { return [] }
        let whole = q.trimmingCharacters(in: .whitespaces)
        let scored: [(ExercitareChunk, Int)] = kbChunks().map { c in
            let low = c.text.lowercased()
            var score = 0
            for t in terms {
                score += (low.components(separatedBy: t.lowercased()).count - 1) * (t == whole ? 4 : t.count)
            }
            return (c, score)
        }
        return scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(8).map(\.0)
    }
}
