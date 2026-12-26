import SwiftUI
import ExercitareClientCore

// MARK: - 真实数据 → 界面模型

/// 把后端与模型常用的 `\(...\)`、`\[...\]`、`$$...$$` 统一成界面数学排版使用的 `$...$`。
enum ExercitareLatex {
    static func normalize(_ s: String?) -> String {
        guard var t = s, !t.isEmpty else { return "" }
        t = t.replacingOccurrences(of: "$$", with: "$")
        t = t.replacingOccurrences(of: "**", with: "")
        t = replace(#"\\\[([\s\S]+?)\\\]"#, in: t)
        t = replace(#"\\\(([\s\S]+?)\\\)"#, in: t)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizeTutor(_ s: String?) -> String {
        normalize(s).components(separatedBy: "$").enumerated().map { index, segment in
            index.isMultiple(of: 2) ? normalizePlainMath(segment) : segment
        }.joined(separator: "$")
    }

    private static func normalizePlainMath(_ text: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"[A-Za-z0-9{}()+\-−×÷*/=<>≤≥_^]+"#) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for match in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let candidate = ns.substring(with: match.range)
            guard isPlainMathCandidate(candidate) else { continue }
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += "$\(latexFromPlainMath(candidate))$"
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }

    private static func isPlainMathCandidate(_ s: String) -> Bool {
        if s.range(of: #"^[A-Za-z]$"#, options: .regularExpression) != nil { return true }
        if s.range(of: #"^[A-Za-z]\([^)]*\)$"#, options: .regularExpression) != nil { return true }
        if s.range(of: #"^\d{1,4}[-/]\d{1,2}[-/]\d{1,2}$"#, options: .regularExpression) != nil { return false }
        guard s.rangeOfCharacter(from: .decimalDigits) != nil,
              s.rangeOfCharacter(from: CharacterSet(charactersIn: "+-−×÷*/=<>≤≥_^")) != nil else { return false }
        return true
    }

    private static func latexFromPlainMath(_ s: String) -> String {
        var body = s.replacingOccurrences(of: "−", with: "-")
        if !body.contains("^"), !body.contains("_") {
            body = body.replacingOccurrences(of: "{", with: #"\{"#)
                .replacingOccurrences(of: "}", with: #"\}"#)
        }
        body = replaceFractions(in: body)
        body = body.replacingOccurrences(of: "×", with: #"\times"#)
            .replacingOccurrences(of: "÷", with: #"\div"#)
            .replacingOccurrences(of: "≤", with: #"\leq"#)
            .replacingOccurrences(of: "≥", with: #"\geq"#)
        return body
    }

    private static func replaceFractions(in text: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"[A-Za-z0-9]+(?:\([^)]+\))?/[A-Za-z0-9]+"#) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for match in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let fraction = ns.substring(with: match.range).split(separator: "/", maxSplits: 1)
            guard fraction.count == 2 else { continue }
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += #"\frac{"# + fraction[0] + "}{" + fraction[1] + "}"
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }

    private static func replace(_ pattern: String, in text: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let body = ns.substring(with: m.range(at: 1))
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            out += "$\(body)$"
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }
}

enum ExercitareMap {
    static let noKP = "kp0"

    static func kpID(_ id: Int64) -> String { "kp\(id)" }
    static func kpNumber(_ id: String) -> Int64? { id.hasPrefix("kp") ? Int64(id.dropFirst(2)) : nil }

    static func status(_ m: Mastery?) -> ExercitareStatus {
        switch m {
        case .mastered: .m
        case .reviewing: .r
        default: .u
        }
    }

    static func grade(_ g: ExercitareGrade) -> Grade {
        switch g {
        case .again: .forgot
        case .hard: .fuzzy
        case .good, .easy: .remembered
        }
    }

    static func mistake(_ m: Mistake, plan: ReviewPlan?, due: Bool) -> ExercitareMistake {
        let c = m.content
        let st = status(plan?.mastery ?? m.mastery)
        return ExercitareMistake(
            id: m.id.uuidString.lowercased(),
            kp: m.kpIDs?.first.map(kpID) ?? noKP,
            stem: ExercitareLatex.normalize(c.stemLatex ?? c.stemText),
            mine: ExercitareLatex.normalize(c.myAnswer),
            answer: ExercitareLatex.normalize(c.answer),
            solution: ExercitareLatex.normalize(c.analysis),
            hints: [],
            causes: [],
            tags: (m.tagIDs ?? []).map { $0.uuidString.lowercased() },
            difficulty: min(3, max(1, ((m.difficulty ?? 3) + 1) / 2)),
            source: m.source ?? "",
            createdAt: m.createdAt.map(ExercitareDate.md) ?? "",
            status: st,
            due: due,
            interval: Int((plan?.intervalDays ?? 0).rounded()),
            history: [],
            images: c.images ?? [],
            planID: plan.map { $0.id.uuidString.lowercased() }
        )
    }

    static func tag(_ t: Tag) -> ExercitareTag { ExercitareTag(id: t.id.uuidString.lowercased(), name: t.name) }

    static func masteryScore(_ ms: [ExercitareMistake]) -> Int {
        guard !ms.isEmpty else { return 0 }
        let sum = ms.reduce(0.0) { $0 + ($1.status == .m ? 100 : $1.status == .r ? 55 : 0) }
        return Int((sum / Double(ms.count)).rounded())
    }

    /// 把有错题的知识点和它们的上级放进 800×460 的画布：每一层一列，同层从上到下均匀排开
    static func graph(points: [Int64: KnowledgePoint], mistakes: [ExercitareMistake]) -> (kps: [ExercitareKP], edges: [(String, String)], size: CGSize) {
        let counts = Dictionary(grouping: mistakes, by: \.kp)
        var keep = Set<Int64>()
        for id in counts.keys.compactMap(kpNumber) {
            var cur: Int64? = id
            while let c = cur, !keep.contains(c) {
                keep.insert(c)
                cur = points[c]?.parentID.flatMap { points[$0] != nil ? $0 : nil }
            }
        }
        func depth(_ id: Int64) -> Int {
            var d = 0
            var cur = points[id]?.parentID
            while let c = cur, keep.contains(c) { d += 1; cur = points[c]?.parentID }
            return d
        }
        func subtree(_ id: Int64) -> [ExercitareMistake] {
            var out = counts[kpID(id)] ?? []
            for child in keep where points[child]?.parentID == id { out += subtree(child) }
            return out
        }
        let ordered = keep.sorted {
            let a = points[$0], b = points[$1]
            return (a?.level ?? 0, a?.sortOrder ?? 0, $0) < (b?.level ?? 0, b?.sortOrder ?? 0, $1)
        }
        let columns = Dictionary(grouping: ordered, by: depth)
        let colCount = max(1, (columns.keys.max() ?? 0) + 1)
        let rowGap: CGFloat = 86
        let rows = CGFloat(max(1, columns.values.map(\.count).max() ?? 1))
        let height = max(460, rows * rowGap + 40)
        var kps: [ExercitareKP] = []
        for (col, ids) in columns.sorted(by: { $0.key < $1.key }) {
            for (row, id) in ids.enumerated() {
                let x = colCount == 1 ? 400 : 90 + CGFloat(col) * (620 / CGFloat(colCount - 1))
                let y = height / 2 + (CGFloat(row) - CGFloat(ids.count - 1) / 2) * rowGap
                kps.append(ExercitareKP(id: kpID(id), name: points[id]?.name ?? "知识点 \(id)", mastery: masteryScore(subtree(id)), x: x, y: y))
            }
        }
        let edges = ordered.compactMap { id -> (String, String)? in
            guard let p = points[id]?.parentID, keep.contains(p) else { return nil }
            return (kpID(p), kpID(id))
        }
        if counts[noKP] != nil { kps.append(ExercitareKP(id: noKP, name: "未归类", mastery: masteryScore(counts[noKP] ?? []), x: 400, y: height - 20)) }
        return (kps, edges, CGSize(width: 800, height: height))
    }
}

// MARK: - 启动、登录与加载

extension ExercitareStore {
    var isLive: Bool { env != nil }

    /// 连后端后，这些页面还是演示数据，页头会标出来
    var pageIsDemo: Bool {
        guard isLive else { return false }
        switch page {
        case .practice, .library, .plan, .compete, .groups, .models: return true
        default: return false
        }
    }

    /// 连上真实后端时，先清掉演示里的错题与引用，避免残留指向不存在的错题
    func clearDemoLearningData() {
        loggedIn = false
        captureTask?.cancel()
        cap = ExercitareCapture()
        captureHistory = []
        mistakes = []
        kps = []
        edges = []
        tags = []
        books = []
        papers = []
        trash = []
        review = ExercitareReviewState(queue: [])
        selectedMistake = nil
        selectedKP = ""
        practice.kp = ""
        notes = notes.map { n in
            var n = n
            if n.link?.kind == .mistake { n.link = nil }
            return n
        }
        sessions = []
        assess = ExercitareAssessState()
        resetLiveLearningState()
        user = ExercitareUser(name: "", grade: "", track: "", phone: "", book: "", avatar: 0, image: nil)
    }

    /// App 启动：已有会话直接进首页，只有刷新令牌时先静默恢复
    func bootstrapLive() async {
        guard let env, !liveReady else { return }
        await env.restoreSession()
        if env.isLoggedIn { await enterLive() }
    }

    func liveSendCode(phone: String) async throws {
        guard let env else { return }
        try await env.auth.sendCode(phone: phone)
    }

    func liveLogin(phone: String, code: String) async throws {
        guard let env else { return }
        clearImportedLibrary()
        try await env.auth.login(phone: phone, code: code)
        env.didLogin()
        await enterLive()
    }

    func liveLogout() {
        clearImportedLibrary()
        env?.logout()
        liveReady = false
        loggedIn = false
        tutorPreferenceScope = nil
        lastTutorRouteID = ""
        clearDemoLearningData()
    }

    private func enterLive() async {
        guard let env else { return }
        liveBusy = true
        liveError = nil
        defer { liveBusy = false }
        // 启动时未登录的那一轮同步会 401；先登记补一轮，再等它跑完
        await env.syncScheduler?.triggerNow()
        await env.sync.syncNow()
        if let scope = await env.notebook?.notebookScope() { loadTutorModelPreference(for: scope) }
        await reloadLive()
        if let err = env.syncErrorMessage { liveError = "同步失败：\(err)" }
        liveReady = true
        loggedIn = true
        go(.home)
        toast("已连接后端 · \(mistakes.count) 道错题")
    }

    /// 从本地库（同步后）重新读出全部学习数据
    func reloadLive() async {
        guard let env else { return }
        do {
            let all = try await env.mistakes.list(tagID: nil)
            let due = try await env.review.todayQueue()
            let tagRows = try await env.tags.list()
            let plans = Dictionary(due.map { ($0.mistake.id, $0.plan) }, uniquingKeysWith: { a, _ in a })
            let mapped = all.filter { !$0.isArchived }.map { ExercitareMap.mistake($0, plan: plans[$0.id], due: plans[$0.id] != nil) }
            planIDs = Dictionary(due.map { ($0.mistake.id.uuidString.lowercased(), $0.plan.id) }, uniquingKeysWith: { a, _ in a })
            liveOriginals = Dictionary(all.map { ($0.id.uuidString.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            liveSnapshots = Dictionary(mapped.map { ($0.id, ExercitareStore.persistedKey($0)) }, uniquingKeysWith: { a, _ in a })
            tags = tagRows.map(ExercitareMap.tag)
            mistakes = mapped.sorted { ($0.status == .u ? 0 : 1, $0.createdAt) < ($1.status == .u ? 0 : 1, $1.createdAt) }
            review = ExercitareReviewState(queue: mapped.filter(\.due).map(\.id))
            if !mistakes.contains(where: { $0.id == selectedMistake }) { selectedMistake = mistakes.first?.id }
            await loadKnowledge(for: all)
            if let me = try? await env.profile.load() {
                user.name = me.nickname ?? "同学"
                user.phone = me.phone ?? ""
                if let g = me.grade { user.grade = Self.gradeName(g) }
            }
            syncAt = "今天 \(ExercitareDate.hm(Date()))"
        } catch {
            liveError = error.localizedDescription
            toast("加载失败：\(error.localizedDescription)")
        }
    }

    private func loadKnowledge(for all: [Mistake]) async {
        guard let env else { return }
        var points: [Int64: KnowledgePoint] = [:]
        func walk(_ nodes: [KnowledgeNode]) {
            for n in nodes { points[n.point.id] = n.point; walk(n.children) }
        }
        if let forest = try? await env.knowledge.forest() { for t in forest { walk(t.roots) } }
        // 当前教材版本之外的知识点（比如样例用的小学课程框架）：逐个读详情，沿 parent_id 补齐上级
        if let notebook = env.notebook {
            var queue = Array(Set(all.flatMap { $0.kpIDs ?? [] })).filter { points[$0] == nil }
            var tried = Set<Int64>()
            while let id = queue.popLast(), tried.insert(id).inserted, points[id] == nil {
                guard let json = try? await notebook.notebookRequest(path: "/knowledge/points/\(id)", method: "GET", body: nil),
                      let kp = json["kp"], let name = kp["name"]?.stringValue else { continue }
                let parent = kp["parent_id"]?.intValue
                points[id] = KnowledgePoint(id: id, code: kp["code"]?.stringValue, parentID: parent, name: name, level: kp["level"]?.intValue.map(Int.init))
                if let parent, points[parent] == nil { queue.append(parent) }
            }
        }
        let g = ExercitareMap.graph(points: points, mistakes: mistakes)
        kps = g.kps
        edges = g.edges
        graphCanvas = g.size
        if !kps.contains(where: { $0.id == selectedKP }) {
            let busiest = Dictionary(grouping: mistakes, by: \.kp).max { $0.value.count < $1.value.count }?.key
            selectedKP = busiest.flatMap { id in kps.first { $0.id == id }?.id } ?? kps.first?.id ?? ""
        }
        if !kps.contains(where: { $0.id == practice.kp }) { practice.kp = kps.first?.id ?? "" }
    }

    static func gradeName(_ g: Int) -> String {
        let names = ["", "一年级", "二年级", "三年级", "四年级", "五年级", "六年级", "初一", "初二", "初三", "高一", "高二", "高三"]
        return g >= 1 && g < names.count ? names[g] : "\(g) 年级"
    }

    static func persistedKey(_ m: ExercitareMistake) -> String {
        [m.stem, m.mine, m.answer, m.solution, m.kp, String(m.difficulty), m.source, m.tags.sorted().joined(separator: ",")].joined(separator: "\u{1}")
    }

    // MARK: 写回

    /// 编辑过的字段写回本地库并排队同步；没变的字段保持后端原文（避免把 `\( \)` 改写成 `$ $`）
    func livePush(_ id: String) {
        guard let env, let m = mistake(id), liveSnapshots[id] != Self.persistedKey(m),
              var base = liveOriginals[id] else { return }
        let oldContent = base.content
        func keep(_ original: String?, _ shown: String) -> String? {
            ExercitareLatex.normalize(original) == shown ? original : shown
        }
        if ExercitareLatex.normalize(oldContent.stemLatex ?? oldContent.stemText) != m.stem {
            base.content.stemText = m.stem
            base.content.stemLatex = m.stem
        }
        base.content.myAnswer = keep(oldContent.myAnswer, m.mine)
        base.content.answer = keep(oldContent.answer, m.answer)
        base.content.analysis = keep(oldContent.analysis, m.solution)
        if min(3, max(1, ((base.difficulty ?? 3) + 1) / 2)) != m.difficulty { base.difficulty = m.difficulty * 2 - 1 }
        base.source = m.source
        base.tagIDs = m.tags.compactMap { UUID(uuidString: $0) }
        if let kp = ExercitareMap.kpNumber(m.kp) { base.kpIDs = [kp] }
        liveSnapshots[id] = Self.persistedKey(m)
        Task {
            do {
                liveOriginals[id] = try await env.mistakes.update(base)
            } catch {
                liveSnapshots[id] = nil
                toast("保存失败：\(error.localizedDescription)")
            }
        }
    }

    func liveDelete(_ id: String) {
        guard let env, let uuid = UUID(uuidString: id) else { return }
        Task {
            do { try await env.mistakes.delete(id: uuid) } catch { toast("删除失败：\(error.localizedDescription)") }
        }
    }

    func liveSubmitReview(_ id: String, grade g: ExercitareGrade) {
        guard let env, !reviewSubmitted.contains(id), let uuid = UUID(uuidString: id),
              let plan = planIDs[id] else { return }
        reviewSubmitted.insert(id)
        Task {
            do {
                let state = try await env.review.submit(planID: plan, mistakeID: uuid, grade: ExercitareMap.grade(g))
                update(id, persist: false) { m in
                    m.status = ExercitareMap.status(state.mastery)
                    m.interval = Int(state.intervalDays.rounded())
                }
            } catch {
                reviewSubmitted.remove(id)
                toast("复习结果没有保存：\(error.localizedDescription)")
            }
        }
    }

    func liveSync() {
        guard let env else { return }
        syncing = true
        Task {
            await env.syncScheduler?.triggerNow()
            await env.sync.syncNow()
            await reloadLive()
            syncing = false
        }
    }

    func liveCreateTag(_ name: String) {
        guard let env else { return }
        Task {
            do {
                let t = try await env.tags.create(name: name)
                tags.append(ExercitareMap.tag(t))
            } catch { toast("标签没有创建：\(error.localizedDescription)") }
        }
    }

    func liveRenameTag(_ id: String, _ name: String) {
        guard let env, let uuid = UUID(uuidString: id) else { return }
        Task { do { try await env.tags.rename(id: uuid, name: name) } catch { toast("重命名失败：\(error.localizedDescription)") } }
    }

    func liveDeleteTag(_ id: String) {
        guard let env, let uuid = UUID(uuidString: id) else { return }
        Task { do { try await env.tags.delete(id: uuid) } catch { toast("删除标签失败：\(error.localizedDescription)") } }
    }

    // MARK: 原图

    /// 懒加载受保护的原图（带登录凭证读 /uploads），结果缓存在内存里
    func loadPhoto(_ key: String) {
        guard photos[key] == nil, photoTasks[key] == nil, let env, let notebook = env.notebook else { return }
        photoTasks[key] = Task {
            defer { photoTasks[key] = nil }
            guard let scope = await notebook.notebookScope(),
                  let data = try? await notebook.notebookImage(reference: key, scope: scope),
                  let img = ExercitareImage(data: data) else { return }
            photos[key] = img
        }
    }

    // MARK: 录入

    /// 知识点下拉：真实后端里只列最末级的知识点（年级、专题这些上级不适合直接挂错题）
    var captureKPs: [ExercitareKP] {
        guard isLive else { return kps }
        let parents = Set(edges.map(\.0))
        return kps.filter { !parents.contains($0.id) && $0.id != ExercitareMap.noKP }
    }

    func liveStartCapture(_ mode: ExercitareCapture.Mode) {
        var c = ExercitareCapture()
        c.mode = mode
        c.form.kp = captureKPs.first?.id ?? ExercitareMap.noKP
        c.form.source = mode == .photo ? "拍照录入" : "手动录入"
        if mode == .manual || mode == .folder {
            c.step = 2
            c.progress = 100
            cap = c
            return
        }
        #if os(macOS)
        guard let url = ExercitareFiles.pickFiles(multiple: false, types: [.image]).first, let data = try? Data(contentsOf: url) else { return }
        liveCapture(photo: data, name: url.deletingPathExtension().lastPathComponent)
        #else
        showCaptureSourcePicker = true
        #endif
    }

    /// 用一张照片开始录入（选择面板和测试都走这里）
    func liveCapture(photo data: Data, name: String) {
        guard let img = ExercitareImage(data: data) else { toast("这个文件不是可识别的图片"); return }
        markCaptureHistoryCancelled()
        var c = ExercitareCapture()
        c.mode = .photo
        c.step = 2
        c.image = img
        c.form.kp = captureKPs.first?.id ?? ExercitareMap.noKP
        c.form.source = "拍照录入 · \(name)"
        c.historyID = beginCaptureHistory(mode: .photo, title: name, total: 1)
        cap = c
        updateCaptureHistory(c.historyID) { $0.photoData = data }
        syncLiveCaptureHistory(.processing)
        captureTask?.cancel()
        captureTask = Task { await self.liveRecognize(data: Self.jpeg(img, maxEdge: 1800) ?? data) }
    }

    /// 上传 → 本地建错题并同步 → 发布识别状态 → 完成后更新表单和错题详情
    func liveRecognize(data: Data) async {
        guard let env else { return }
        do {
            cap.progress = 10
            let key = try await env.capture.uploadImage(data: data, fileExt: "jpg", contentType: "image/jpeg")
            cap.progress = 35
            let m = try await env.capture.createLocalMistake(subjectID: 1, difficulty: 3, objectKey: key)
            cap.remoteID = m.id.uuidString.lowercased()
            var latest = m
            let started = Date()
            let timeout: TimeInterval = 300
            while Date().timeIntervalSince(started) < timeout {
                if Task.isCancelled { return }
                await env.sync.syncNow()
                if let fresh = try await env.capture.mistake(id: m.id) {
                    latest = fresh
                    applyLiveRecognition(fresh)
                }
                let elapsed = Date().timeIntervalSince(started)
                cap.progress = min(95, 40 + elapsed / timeout * 55)
                if latest.ocrStatus == .done || latest.ocrStatus == .failed { break }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
            cap.progress = 100
            guard latest.ocrStatus == .done || latest.ocrStatus == .failed else {
                cap.failure = "识别尚未完成，可稍后同步或对照照片手动填写"
                syncLiveCaptureHistory(.failed, failure: cap.failure)
                toast(cap.failure!)
                return
            }
            await reloadLive()
            if latest.ocrStatus == .failed {
                let failure = "没有识别出文字，请对照照片手动填写或重新识别"
                syncLiveCaptureHistory(.failed, failure: failure)
                toast("没有识别出文字，请对照左边的照片手动填写")
            } else {
                syncLiveCaptureHistory(.awaitingImport)
                toast("识别完成，题干、答案和解析已更新，请校对")
            }
        } catch {
            cap.failure = error.localizedDescription
            syncLiveCaptureHistory(.failed, failure: cap.failure)
            toast("录入失败：\(error.localizedDescription)")
            cap.progress = 100
        }
    }

    /// 将每次 OCR 状态推进发布到错题列表、当前详情和录入表单。
    func applyLiveRecognition(_ latest: Mistake) {
        let id = latest.id.uuidString.lowercased()
        var mapped = ExercitareMap.mistake(latest, plan: nil, due: mistake(id)?.due ?? false)
        if let existing = mistake(id) {
            mapped.status = existing.status
            mapped.interval = existing.interval
            mapped.history = existing.history
        }
        if latest.ocrStatus != .done, mapped.stem.isEmpty {
            mapped.stem = "正在识别题干、答案和解析…"
        }
        if let index = mistakes.firstIndex(where: { $0.id == id }) {
            mistakes[index] = mapped
        } else {
            mistakes.insert(mapped, at: 0)
        }
        liveOriginals[id] = latest
        liveSnapshots[id] = Self.persistedKey(mapped)
        if selectedMistake == nil { selectedMistake = id }
        guard cap.remoteID == id else { return }
        let c = latest.content
        cap.form.stem = ExercitareLatex.normalize(c.stemLatex ?? c.stemText)
        cap.form.mine = ExercitareLatex.normalize(c.myAnswer)
        cap.form.answer = ExercitareLatex.normalize(c.answer)
        cap.form.solution = ExercitareLatex.normalize(c.analysis)
        if let kp = latest.kpIDs?.first, captureKPs.contains(where: { $0.id == ExercitareMap.kpID(kp) }) {
            cap.form.kp = ExercitareMap.kpID(kp)
        }
    }

    func liveSaveCapture() {
        guard let env else { return }
        let historyID = ensureSingleCaptureHistory()
        let f = cap.form
        let remote = cap.remoteID
        syncLiveCaptureHistory(.processing)
        Task {
            do {
                var content = MistakeContent(stemText: f.stem, answer: f.answer, myAnswer: f.mine.isEmpty ? nil : f.mine,
                                             analysis: f.solution.isEmpty ? nil : f.solution, answerType: "free")
                let kp = ExercitareMap.kpNumber(f.kp).map { [$0] } ?? []
                let id: String
                if let remote, let uuid = UUID(uuidString: remote) {
                    let existing = try await env.capture.mistake(id: uuid)
                    content.images = existing?.content.images
                    _ = try await env.capture.confirmOCR(id: uuid, content: content, kpIDs: kp, accepted: true)
                    id = remote
                } else {
                    let m = try await env.mistakes.create(subjectID: 1, content: content, difficulty: f.difficulty * 2 - 1, kpIDs: kp,
                                                          tagIDs: f.tags.compactMap { UUID(uuidString: $0) })
                    id = m.id.uuidString.lowercased()
                }
                updateCaptureHistory(historyID) { entry in
                    entry.status = .completed
                    entry.savedIDs = [id]
                    entry.remoteID = id
                    entry.failure = nil
                    entry.form = f
                }
                cap = ExercitareCapture(step: 3, saved: [id])
                await env.sync.syncNow()
                await reloadLive()
                toast("已保存，复习计划生成后会出现在今日复习")
            } catch {
                updateCaptureHistory(historyID) { entry in
                    entry.status = .failed
                    entry.failure = "保存失败：\(error.localizedDescription)"
                    entry.form = f
                    entry.remoteID = remote
                }
                toast("保存失败：\(error.localizedDescription)")
            }
        }
    }

    static func jpeg(_ image: ExercitareImage, maxEdge: CGFloat) -> Data? {
        #if os(macOS)
        guard let rep = image.representations.first else { return nil }
        let w = CGFloat(rep.pixelsWide), h = CGFloat(rep.pixelsHigh)
        let k = min(1, maxEdge / max(w, h, 1))
        let size = NSSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return out.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
        #else
        let w = image.size.width * image.scale, h = image.size.height * image.scale
        let k = min(1, maxEdge / max(w, h, 1))
        let size = CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.jpegData(withCompressionQuality: 0.82) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        #endif
    }

    // MARK: 开发验证码（仅 DEBUG）

    #if DEBUG && os(macOS)
    /// 读开发库里最新的短信验证码；先在登录页点过「获取验证码」才有
    nonisolated static func devSMSCode(phone: String) async -> String? {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        return await Task.detached { () -> String? in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [root.appendingPathComponent("scripts/dev-sms-code.sh").path, phone]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = Pipe()
            do { try p.run() } catch { return nil }
            p.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let code = out.trimmingCharacters(in: .whitespacesAndNewlines)
            return code.isEmpty ? nil : code
        }.value
    }
    #endif
}

// MARK: - 错题原图

struct ExercitareMistakePhotos: View {
    @EnvironmentObject private var s: ExercitareStore
    let keys: [String]
    var maxHeight: CGFloat = 360

    var body: some View {
        if s.isLive, !keys.isEmpty {
            VStack(spacing: 10) {
                ForEach(keys, id: \.self) { key in
                    Group {
                        if let img = s.photos[key] {
                            Image(exercitareImage: img).resizable().scaledToFit().frame(maxHeight: maxHeight)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .accessibilityLabel("题目原图")
                        } else {
                            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0xEEF0F4)).frame(height: 120)
                                .overlay(ProgressView().controlSize(.small))
                        }
                    }
                    .onAppear { s.loadPhoto(key) }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}
