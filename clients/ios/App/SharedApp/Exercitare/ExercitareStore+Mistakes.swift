import SwiftUI

// MARK: - 今日复习

extension ExercitareStore {
    var currentReview: ExercitareMistake? {
        review.index < review.queue.count ? mistake(review.queue[review.index]) : nil
    }

    func showAnswer() {
        if currentReview != nil, !review.shown { review.shown = true }
    }

    func grade(_ g: ExercitareGrade) {
        guard review.shown, review.index < review.queue.count,
              let i = mistakes.firstIndex(where: { $0.id == review.queue[review.index] }) else { return }
        let id = mistakes[i].id
        let iv = mistakes[i].interval
        review.log.append((id, g))
        switch g {
        case .again:
            mistakes[i].status = .u
            mistakes[i].interval = 0
            review.queue.append(id)
        case .hard:
            mistakes[i].due = false
            mistakes[i].interval = max(1, iv)
            mistakes[i].status = .r
        case .good:
            mistakes[i].due = false
            mistakes[i].interval = iv * 2 + 2
            mistakes[i].status = .r
        case .easy:
            mistakes[i].due = false
            mistakes[i].interval = iv * 3 + 5
            mistakes[i].status = mistakes[i].interval >= 7 ? .m : .r
        }
        mistakes[i].history.insert(ExercitareHistory(date: "今天", type: "复习", result: g.label), at: 0)
        review.index += 1
        review.shown = false
        touch()
        liveSubmitReview(id, grade: g)
    }

    /// 评分后下次复习的提示文字
    func nextInterval(_ g: ExercitareGrade, for m: ExercitareMistake) -> String {
        let iv = m.interval
        switch g {
        case .again: return "今天再练"
        case .hard: return "\(max(1, iv)) 天后"
        case .good: return "\(iv * 2 + 2) 天后"
        case .easy: return "\(iv * 3 + 5) 天后"
        }
    }
}

// MARK: - 错题本

extension ExercitareStore {
    var filteredMistakes: [ExercitareMistake] {
        let q = filter.query.trimmingCharacters(in: .whitespaces).lowercased()
        let book = books.first { $0.id == filter.book }
        return mistakes.filter { m in
            (filter.status == nil || m.status == filter.status)
                && (filter.tag == nil || m.tags.contains(filter.tag ?? ""))
                && (book == nil || inBook(m, book!))
                && (q.isEmpty || (ExercitareText.plain(m.stem) + kp(m.kp).name + m.source).lowercased().contains(q))
        }
    }

    /// 选中项不在列表里时，改选第一项
    func ensureMistakeSelection() {
        let list = filteredMistakes
        if !list.contains(where: { $0.id == selectedMistake }) { selectedMistake = list.first?.id }
    }

    func update(_ id: String, persist: Bool = true, _ change: (inout ExercitareMistake) -> Void) {
        guard let i = mistakes.firstIndex(where: { $0.id == id }) else { return }
        change(&mistakes[i])
        touch()
        if persist { livePush(id) }
    }

    func toggleCause(_ id: String, _ cause: String) {
        update(id) { m in
            if let k = m.causes.firstIndex(of: cause) { m.causes.remove(at: k) } else { m.causes.append(cause) }
        }
    }

    func toggleTag(_ id: String, _ tag: String) {
        update(id) { m in
            if let k = m.tags.firstIndex(of: tag) { m.tags.remove(at: k) } else { m.tags.append(tag) }
        }
    }

    func toggleBook(_ id: String, _ book: String) {
        guard let b = books.firstIndex(where: { $0.id == book }) else { return }
        if let k = books[b].ids.firstIndex(of: id) { books[b].ids.remove(at: k) } else { books[b].ids.append(id) }
        touch()
    }

    func makeDue(_ id: String) {
        guard let m = mistake(id), !m.due else { return }
        if isLive { toast("复习时间由算法排定，到期后会自动出现在今日复习"); return }
        update(id) { $0.due = true }
        review.queue.append(id)
        toast("已加入今日复习")
    }

    func toggleAnswer(_ id: String) {
        if shownAnswers.contains(id) { shownAnswers.remove(id) } else { shownAnswers.insert(id) }
    }

    func nextHint(_ id: String) { hintCounts[id, default: 0] += 1 }

    func toggleDiagnosis(_ id: String) {
        if diagShown.contains(id) { diagShown.remove(id); return }
        guard useAI(.diag) else { return }
        diagShown.insert(id)
    }

    func adoptDiagnosis(_ id: String) {
        guard let d = ExercitareSeed.diagnoses[id] else { return }
        update(id) { m in if !m.causes.contains(d.cause) { m.causes.append(d.cause) } }
        toast("已标记为「\(d.cause)」")
    }

    func saveEdit(_ id: String, stem: String, mine: String, answer: String, solution: String, kp: String, difficulty: Int) {
        update(id) { m in
            m.stem = stem; m.mine = mine; m.answer = answer; m.solution = solution; m.kp = kp; m.difficulty = difficulty
        }
        toast("已保存修改")
    }

    func recordRedo(_ id: String, correct: Bool, fix: String) {
        update(id) { m in
            m.history.insert(ExercitareHistory(date: "今天", type: "重做", result: (correct ? "做对了" : "仍然做错") + (fix.isEmpty ? "" : " · 订正：\(fix)")), at: 0)
            if correct, m.status == .u { m.status = .r }
            if !correct { m.status = .u }
        }
        toast(correct ? "已记录：这次做对了" : "已记录。可以加入今日复习再练一次")
    }

    func deleteMistake(_ id: String) {
        guard let m = mistake(id) else { return }
        if review.index < review.queue.count, review.queue[review.index] == id { review.shown = false }
        review.queue = review.queue.enumerated().filter { $0.offset < review.index || $0.element != id }.map(\.element)
        trash.insert(ExercitareTrashItem(mistake: m, at: "今天 \(ExercitareDate.hm(Date()))"), at: 0)
        mistakes.removeAll { $0.id == id }
        ensureMistakeSelection()
        liveDelete(id)
        touch()
        toast("已移到回收站")
    }

    func addNote(forMistake mistakeID: String) {
        guard let m = mistake(mistakeID) else { return }
        let n = ExercitareNote(id: newID("n"), title: "\(kp(m.kp).name) · 错题笔记", body: "", at: "刚刚", link: ExercitareLink(kind: .mistake, id: mistakeID))
        notes.insert(n, at: 0)
        touch()
        openNote(n.id)
    }

    // 标签与笔记本

    func addTag(_ name: String) {
        let t = name.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        if isLive { liveCreateTag(t); return }
        tags.append(ExercitareTag(id: newID("tg"), name: t))
        touch()
    }
    func renameTag(_ id: String, _ name: String) {
        let t = name.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let i = tags.firstIndex(where: { $0.id == id }) else { return }
        tags[i].name = t
        liveRenameTag(id, t)
        touch()
    }
    func deleteTag(_ id: String) {
        tags.removeAll { $0.id == id }
        liveDeleteTag(id)
        for i in mistakes.indices { mistakes[i].tags.removeAll { $0 == id } }
        if filter.tag == id { filter.tag = nil }
        touch()
    }
    func addBook(name: String, smart: Bool, status: ExercitareStatus?, kp: String?) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { toast("请填写笔记本名称"); return }
        books.append(ExercitareBook(id: newID("b"), name: n, smart: smart, ruleStatus: smart ? status : nil, ruleKP: smart ? kp : nil))
        touch()
    }
    func deleteBook(_ id: String) {
        books.removeAll { $0.id == id }
        if filter.book == id { filter.book = nil }
        touch()
    }

    // 整卷

    func setMark(paper: String, index: Int, _ mark: ExercitarePaperMark) {
        guard let p = papers.firstIndex(where: { $0.id == paper }) else { return }
        papers[p].items[index].mark = mark
        touch()
    }
    func addPaperMistake(paper: String, index: Int) {
        guard let p = papers.firstIndex(where: { $0.id == paper }) else { return }
        let q = question(papers[p].items[index].q)
        var f = ExercitareCaptureForm()
        f.kp = q.kp; f.stem = q.stem; f.answer = q.options[0]; f.solution = q.explanation; f.source = papers[p].name
        papers[p].items[index].mistakeID = addMistake(f)
        touch()
        toast("已收进错题本，并排入今日复习")
    }
    func newPaper(name: String, kind: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        let p = ExercitarePaper(id: newID("pp"), name: n, kind: kind, at: ExercitareDate.md(0),
                        items: bank.shuffled().prefix(5).map { ExercitarePaperItem(q: $0.id, mark: .pending) })
        papers.insert(p, at: 0)
        selectedPaper = p.id
        touch()
    }
}

// MARK: - 录入

extension ExercitareStore {
    @discardableResult
    func addMistake(_ f: ExercitareCaptureForm) -> String {
        let id = newID("m")
        mistakes.insert(ExercitareMistake(id: id, kp: f.kp, stem: f.stem, mine: f.mine, answer: f.answer, solution: f.solution, hints: f.hints,
                                  causes: f.causes, tags: f.tags, difficulty: f.difficulty, source: f.source, createdAt: ExercitareDate.md(0),
                                  status: .u, due: true, interval: 0, history: [ExercitareHistory(date: "今天", type: "录入", result: "已排入今日复习")]), at: 0)
        review.queue.append(id)
        return id
    }

    func startCapture(_ mode: ExercitareCapture.Mode) {
        markCaptureHistoryCancelled()
        captureTask?.cancel()
        if isLive {
            if mode == .page { toast("整页试卷导入还没有接入真实后端，请先用拍照或手动录入"); return }
            liveStartCapture(mode)
            return
        }
        var c = ExercitareCapture()
        c.step = 2
        c.mode = mode
        switch mode {
        case .manual: c.progress = 100
        case .photo:
            let s = ExercitareSeed.photoSample
            c.form = ExercitareCaptureForm(stem: s.stem, mine: s.mine, answer: s.answer, solution: s.solution, kp: s.kp, hints: s.hints, source: "拍照录入")
        case .page, .folder: break
        }
        cap = c
        guard mode != .manual else { return }
        captureTask = Task {
            while !Task.isCancelled, cap.progress < 100 {
                try? await Task.sleep(nanoseconds: 120_000_000)
                cap.progress = min(100, cap.progress + 9)
            }
        }
    }

    func resetCapture() {
        let abandoned = batchRemoteIDsForCleanup()
        markCaptureHistoryCancelled()
        captureTask?.cancel()
        cap = ExercitareCapture()
        cleanupBatchRemoteIDs(abandoned)
    }

    @discardableResult
    func saveCapture() -> Bool {
        let f = cap.form
        guard !f.stem.trimmingCharacters(in: .whitespaces).isEmpty, !f.answer.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        if isLive { liveSaveCapture(); return true }
        let id = addMistake(f)
        cap = ExercitareCapture(step: 3, saved: [id])
        touch()
        return true
    }

    func importCaptureRegions() {
        var ids: [String] = []
        for (i, s) in ExercitareSeed.pageSample.enumerated() where cap.regions[i] {
            var f = ExercitareCaptureForm()
            f.stem = s.stem; f.mine = s.mine; f.answer = s.answer; f.solution = s.solution; f.kp = s.kp; f.hints = s.hints
            f.source = "整页试卷导入"
            ids.append(addMistake(f))
        }
        cap = ExercitareCapture(step: 3, saved: ids.reversed())
        touch()
    }
}

// MARK: - 备份与恢复

extension ExercitareStore {
    func makeBackup() -> ExercitareBackup {
        ExercitareBackup(mistakes: mistakes, notes: notes, tags: tags, books: books, papers: papers, events: events)
    }

    /// 返回 nil 表示可以恢复；否则是给用户看的原因
    func validate(_ b: ExercitareBackup) -> String? {
        guard b.app == "exercitare-prototype", b.version == 1 else { return "这不是 Exercitare 的备份文件，或者版本不对。" }
        if b.mistakes.contains(where: { m in !kps.contains { $0.id == m.kp } || m.id.isEmpty }) { return "备份里有错题记录不完整，没有恢复。" }
        if b.notes.contains(where: { $0.id.isEmpty }) { return "备份里有笔记记录不完整，没有恢复。" }
        return nil
    }

    func decodeBackup(_ data: Data) -> (ExercitareBackup?, String?) {
        guard let b = try? JSONDecoder().decode(ExercitareBackup.self, from: data) else {
            return (nil, "读不出这个文件，请选择 Exercitare 导出的 JSON 备份")
        }
        if let err = validate(b) { return (nil, err) }
        return (b, nil)
    }

    func apply(_ b: ExercitareBackup) {
        mistakes = b.mistakes
        notes = b.notes
        tags = b.tags
        books = b.books ?? []
        papers = b.papers ?? []
        events = b.events ?? []
        trash = []
        review = ExercitareReviewState(queue: mistakes.filter(\.due).map(\.id))
        filter = ExercitareMistakeFilter()
        shownAnswers = []
        hintCounts = [:]
        diagShown = []
        selectedMistake = mistakes.first?.id
        libNote = notes.first?.id
        selectedPaper = papers.first?.id ?? ""
        touch()
    }

    func restoreFromTrash(_ item: ExercitareTrashItem) {
        guard let i = trash.firstIndex(where: { $0.id == item.id }) else { return }
        trash.remove(at: i)
        if let m = item.mistake {
            mistakes.insert(m, at: 0)
            if m.due { review.queue.append(m.id) }
        }
        if let n = item.note { notes.insert(n, at: 0) }
        touch()
        toast("已恢复")
    }
}

// MARK: - 导出

extension ExercitareStore {
    var exportMistakes: [ExercitareMistake] {
        mistakes.filter { m in
            switch exportScope {
            case .all: true
            case .unmastered: m.status == .u
            case .due: m.due
            case .kp: m.kp == exportKP
            }
        }
    }
}
