import SwiftUI

// MARK: - 智能练习

extension ExercitareStore {
    var practiceKPs: [ExercitareKP] {
        if practice.fromMistakes {
            let ids = Set(mistakes.filter { $0.status != .m }.map(\.kp))
            return kps.filter { ids.contains($0.id) }
        }
        return weakKPs
    }

    func setPracticeSource(fromMistakes: Bool) {
        practice.fromMistakes = fromMistakes
        if !practiceKPs.contains(where: { $0.id == practice.kp }), let first = practiceKPs.first { practice.kp = first.id }
    }

    func startPractice(kp id: String) {
        practice = ExercitarePractice(kp: id)
        go(.practice)
    }

    func generatePractice() {
        guard useAI(.gen) else { return }
        let own = bank.filter { $0.kp == practice.kp }.shuffled().prefix(practice.count)
        let rest = bank.filter { $0.kp != practice.kp }.sorted { kp($0.kp).mastery < kp($1.kp).mastery }.prefix(max(0, practice.count - own.count))
        practice.items = (Array(own) + Array(rest)).map { ExercitarePracticeItem(question: $0, order: [0, 1, 2, 3].shuffled()) }
        practice.index = 0
        practice.mode = .loading
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if practice.mode == .loading { practice.mode = .running }
        }
    }

    func pickAnswer(_ option: Int) {
        guard practice.items.indices.contains(practice.index), !practice.items[practice.index].submitted else { return }
        practice.items[practice.index].pick = option
    }

    func submitPractice() {
        guard practice.items.indices.contains(practice.index), practice.items[practice.index].pick != nil else { return }
        practice.items[practice.index].submitted = true
    }

    func addPracticeMistake() {
        let i = practice.index
        guard practice.items.indices.contains(i), !practice.items[i].added, let pick = practice.items[i].pick else { return }
        let q = practice.items[i].question
        var f = ExercitareCaptureForm()
        f.kp = q.kp; f.stem = q.stem; f.mine = q.options[pick]; f.answer = q.options[0]; f.solution = q.explanation; f.source = "智能练习"
        addMistake(f)
        practice.items[i].added = true
        touch()
        toast("已加入错题本，并排入今日复习")
    }

    func nextPractice() {
        if practice.index + 1 < practice.items.count {
            practice.index += 1
            return
        }
        practiceHistory.append(ExercitarePracticeRecord(id: newID("p"), title: "\(kp(practice.kp).name)专项", kp: practice.kp, count: practice.items.count,
                                                correct: practice.items.filter { $0.pick == 0 }.count, date: "今天"))
        practice.mode = .done
        touch()
    }
}

// MARK: - 学习计划

extension ExercitareStore {
    func toggleEvent(_ id: String) {
        guard let i = events.firstIndex(where: { $0.id == id }) else { return }
        events[i].done.toggle()
        touch()
    }

    func deleteEvent(_ id: String) {
        events.removeAll { $0.id == id }
        touch()
    }

    /// 返回 nil 表示添加成功，否则是错误说明
    func addEvent(day: Int, start: String, end: String, title: String, type: ExercitareEventType) -> String? {
        let t = title.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return "请填写任务名称。" }
        if ExercitareDate.minutes(end) <= ExercitareDate.minutes(start) { return "结束时间需要晚于开始时间。" }
        events.append(ExercitareEvent(id: newID("e"), day: day, start: start, end: end, title: t, type: type, done: false))
        planDay = day
        touch()
        return nil
    }

    func planSuggestions() -> [ExercitareEvent] {
        let slots = [("19:00", "19:30"), ("19:40", "20:10"), ("20:20", "20:50")]
        return weakKPs.prefix(3).enumerated().map { i, k in
            ExercitareEvent(id: "sg\(i)", day: 4, start: slots[i].0, end: slots[i].1,
                    title: i == 2 ? "重做「\(k.name)」的错题" : "\(k.name)专项练习（掌握度 \(k.mastery)%）",
                    type: i == 2 ? .review : .practice, done: false)
        }
    }

    func acceptSuggestions(_ list: [ExercitareEvent]) {
        for var e in list { e = ExercitareEvent(id: newID("e"), day: e.day, start: e.start, end: e.end, title: e.title, type: e.type, done: false); events.append(e) }
        planDay = 4
        touch()
        toast("已加入 \(list.count) 项任务")
    }

    func openEvent(_ e: ExercitareEvent) {
        switch e.type {
        case .review: go(.review)
        case .practice: go(.practice)
        case .read: openSection(e.sectionID ?? libSection)
        case .class: groupsTab = .classes; go(.groups)
        case .compete: go(.compete)
        case .note: libTab = .note; go(.library)
        }
    }
}

// MARK: - 竞赛

extension ExercitareStore {
    func toggleCompDone(_ id: String) {
        guard let i = comps.firstIndex(where: { $0.id == id }) else { return }
        comps[i].done.toggle()
        touch()
    }
}

// MARK: - 班级与家庭

extension ExercitareStore {
    static let optionOrders = [[2, 0, 3, 1], [1, 3, 0, 2], [3, 1, 2, 0]]

    func joinClass(code: String) -> Bool {
        guard code.range(of: "^[A-Za-z0-9]{6}$", options: .regularExpression) != nil else { return false }
        classes.append(ExercitareClass(id: newID("cl"), name: "示例班级 \(code.uppercased())", teacher: "示例老师", count: 0))
        touch()
        return true
    }

    func leaveClass(_ id: String) {
        classes.removeAll { $0.id == id }
        assignments.removeAll { $0.classID == id }
        touch()
    }

    func submitAssignment(_ id: String) {
        guard let i = assignments.firstIndex(where: { $0.id == id }) else { return }
        let ok = assignments[i].questions.filter { assignPicks["\(id)|\($0)"] == 0 }.count
        assignments[i].state = .submitted
        assignments[i].score = "\(ok) / \(assignments[i].questions.count)"
        if let e = events.firstIndex(where: { $0.type == .class && !$0.done }) { events[e].done = true }
        touch()
        toast("作业已提交")
    }

    func generateInvite() { family.code = String(Int.random(in: 100_000...999_999)) }

    func unbind(_ id: String) {
        family.members.removeAll { $0.id == id }
        touch()
    }

    func toggleShare(_ key: String) {
        family.share[key] = !(family.share[key] ?? false)
        touch()
    }

    func acceptProposal(_ id: String, minutes: Int? = nil) {
        guard let i = family.proposals.firstIndex(where: { $0.id == id }) else { return }
        if let minutes { family.proposals[i].minutes = minutes }
        let p = family.proposals[i]
        family.proposals[i].state = .accepted
        let end = 20 * 60 + 30 + p.minutes
        events.append(ExercitareEvent(id: newID("e"), day: 1, start: "20:30", end: ExercitareDate.clock(end), title: "\(p.title)（家长提议）", type: .practice, done: false))
        touch()
        toast("已采纳，并加入明天的计划")
    }

    func declineProposal(_ id: String) {
        if let i = family.proposals.firstIndex(where: { $0.id == id }) { family.proposals[i].state = .declined }
        touch()
    }

    func generateRecoveryCodes() {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        func piece() -> String { String((0..<4).map { _ in chars.randomElement() ?? "A" }) }
        family.recoveryCodes = (0..<6).map { _ in "\(piece())-\(piece())" }
        codesShown = true
        touch()
    }

    // 教师端

    func teachGrade(assignment aid: String, student: Int, score: String, note: String) -> Bool {
        let s = score.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, let a = teaching.firstIndex(where: { $0.id == aid }), teaching[a].subs.indices.contains(student) else { return false }
        teaching[a].subs[student].state = .graded
        teaching[a].subs[student].score = s
        teaching[a].subs[student].note = note.trimmingCharacters(in: .whitespaces)
        touch()
        toast("已批改 \(teaching[a].subs[student].name) 的作业")
        return true
    }

    func teachRemind(_ aid: String) {
        guard let a = teaching.firstIndex(where: { $0.id == aid }) else { return }
        let n = teaching[a].subs.filter { $0.state == .todo }.count
        teaching[a].reminded = true
        toast("已提醒 \(n) 位同学")
    }

    func teachAssign(title: String, kp: String, due: Date) {
        let names = teaching.first?.subs.map(\.name) ?? []
        let a = ExercitareTeachAssignment(id: newID("ta"), title: title.trimmingCharacters(in: .whitespaces), due: ExercitareDate.md(due),
                                  questions: bank.filter { $0.kp == kp }.map(\.id), subs: names.map { ExercitareTeachSub(name: $0, state: .todo) })
        teaching.insert(a, at: 0)
        teachSelected = a.id
        teachStudent = nil
        touch()
        toast("作业已布置")
    }
}

// MARK: - 资料库

extension ExercitareStore {
    func toggleRead(_ id: String) {
        guard let i = sections.firstIndex(where: { $0.id == id }) else { return }
        sections[i].read.toggle()
        touch()
    }

    func toggleMark(_ id: String) {
        if marked.contains(id) { marked.remove(id); toast("已取消收藏") } else { marked.insert(id); toast("已收藏本节") }
    }

    func addNote(forSection sectionID: String) {
        let s = section(sectionID)
        let n = ExercitareNote(id: newID("n"), title: "\(s.no) \(s.title)", body: "", at: "刚刚", link: ExercitareLink(kind: .section, id: sectionID))
        notes.insert(n, at: 0)
        touch()
        openNote(n.id)
    }

    func newNote() {
        let n = ExercitareNote(id: newID("n"), title: "", body: "", at: "刚刚", link: nil)
        notes.insert(n, at: 0)
        libNote = n.id
        touch()
    }

    func updateNote(_ id: String, title: String? = nil, body: String? = nil) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        if let title { notes[i].title = title }
        if let body { notes[i].body = body }
        notes[i].at = "刚刚"
        touch()
    }

    func deleteNote(_ id: String) {
        guard let n = note(id) else { return }
        trash.insert(ExercitareTrashItem(note: n, at: "今天 \(ExercitareDate.hm(Date()))"), at: 0)
        notes.removeAll { $0.id == id }
        if libNote == id { libNote = notes.first?.id }
        touch()
        toast("已移到回收站")
    }

    /// 把教材里选中的文字摘到这一节关联的笔记里
    func excerpt(_ text: String, from sectionID: String) {
        var idx = notes.firstIndex { $0.link == ExercitareLink(kind: .section, id: sectionID) }
        if idx == nil {
            let s = section(sectionID)
            notes.insert(ExercitareNote(id: newID("n"), title: "\(s.no) \(s.title)", body: "", at: "刚刚", link: ExercitareLink(kind: .section, id: sectionID)), at: 0)
            idx = 0
        }
        guard let i = idx else { return }
        notes[i].body += (notes[i].body.isEmpty ? "" : "\n") + "「\(text)」"
        notes[i].at = "刚刚"
        touch()
        toast("已摘到笔记《\(notes[i].title.isEmpty ? "未命名" : notes[i].title)》")
    }

    func importFiles(_ urls: [URL], asTextbook: Bool = false) {
        let supported = urls.filter(ExercitareLibraryTextExtractor.supports)
        guard !supported.isEmpty else {
            if !urls.isEmpty { toast(ExercitareLibraryImportError.unsupported.localizedDescription) }
            return
        }
        for url in supported {
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            let size = bytes >= 1_048_576 ? String(format: "%.1f MB", Double(bytes) / 1_048_576) : "\(max(1, bytes / 1024)) KB"
            let isImage = ExercitareLibraryTextExtractor.isImage(url)
            let limit = isImage ? 25 : 200
            guard bytes <= limit * 1024 * 1024 else {
                toast(ExercitareLibraryImportError.oversized(limit).localizedDescription)
                continue
            }
            let file = ExercitareFile(id: "f-\(UUID().uuidString)", name: url.lastPathComponent, isImage: isImage, size: size, progress: 0, isTextbook: asTextbook)
            files.insert(file, at: 0)
            let scoped = url.startAccessingSecurityScopedResource()
            let task = Task { [weak self] in
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    if let self { libraryImportTasks.removeValue(forKey: file.id) }
                }
                do {
                    guard let self else { return }
                    let paragraphs: [String]
                    let imageData: Data?
                    if isImage {
                        let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
                        guard ExercitareImage(data: data) != nil else { throw ExercitareLibraryImportError.unreadable }
                        var recognized = ""
                        if let libraryTextRecognizer {
                            recognized = (try? await libraryTextRecognizer.recognizeText(in: data)) ?? ""
                        }
                        paragraphs = ExercitareLibraryTextExtractor.paragraphs(from: recognized)
                        imageData = data
                    } else {
                        paragraphs = try await Task.detached(priority: .userInitiated) {
                            try ExercitareLibraryTextExtractor.extract(from: url)
                        }.value
                        imageData = nil
                    }
                    try Task.checkCancellation()
                    guard let i = files.firstIndex(where: { $0.id == file.id }) else { return }
                    files[i].paragraphs = paragraphs
                    files[i].imageData = imageData
                    files[i].progress = 100
                    if asTextbook {
                        let section = ExercitareSection(
                            id: "textbook-\(file.id)", no: "导入", title: url.deletingPathExtension().lastPathComponent,
                            page: 1, read: false, lead: paragraphs.first ?? "", paras: Array(paragraphs.dropFirst()),
                            figure: false, asks: [], coach: "", fileID: file.id)
                        sections.append(section)
                        libSection = section.id
                        libTab = .book
                    }
                    try persistImportedLibrary()
                    touch()
                    toast(paragraphs.isEmpty ? "已导入图片《\(files[i].name)》" : "已导入《\(files[i].name)》 · \(paragraphs.count) 个段落可检索")
                } catch {
                    if error is CancellationError { return }
                    guard let self, let i = files.firstIndex(where: { $0.id == file.id }) else { return }
                    sections.removeAll { $0.fileID == file.id }
                    files[i].failure = error.localizedDescription
                    files[i].progress = 100
                    touch()
                    toast("《\(files[i].name)》导入失败：\(error.localizedDescription)")
                }
            }
            libraryImportTasks[file.id] = task
        }
        if supported.count < urls.count { toast("已跳过不支持的文件") }
        touch()
    }

    func removeFile(_ id: String) {
        let oldFiles = files
        let oldSections = sections
        let oldSection = libSection
        files.removeAll { $0.id == id }
        let imported = sections.filter { $0.fileID == id }.map(\.id)
        sections.removeAll { $0.fileID == id }
        if imported.contains(libSection) { libSection = sections.first?.id ?? "" }
        do {
            try persistImportedLibrary()
            touch()
        } catch {
            files = oldFiles
            sections = oldSections
            libSection = oldSection
            toast("删除失败：\(error.localizedDescription)")
        }
    }

    func loadImportedLibrary() {
        guard let libraryStorageURL else { return }
        do {
            guard let archive = try ExercitareLibraryPersistence.load(from: libraryStorageURL) else { return }
            let restoredFiles = archive.files.filter { ExercitareSeed.chunks[$0.id] == nil && $0.failure == nil }
            let restoredIDs = Set(restoredFiles.map(\.id))
            files = restoredFiles + files
            let existingSections = Set(sections.map(\.id))
            sections.append(contentsOf: archive.sections.filter {
                $0.fileID.map(restoredIDs.contains) == true && !existingSections.contains($0.id)
            })
        } catch {
            liveError = "教材库读取失败：\(error.localizedDescription)"
        }
    }

    func persistImportedLibrary() throws {
        guard let libraryStorageURL else { return }
        let importedFiles = files.filter { ExercitareSeed.chunks[$0.id] == nil && $0.failure == nil && $0.progress == 100 }
        let importedIDs = Set(importedFiles.map(\.id))
        let archive = ExercitareLibraryArchive(
            files: importedFiles,
            sections: sections.filter { $0.fileID.map(importedIDs.contains) == true })
        try ExercitareLibraryPersistence.save(archive, to: libraryStorageURL)
    }

    func cancelLibraryImports() {
        libraryImportTasks.values.forEach { $0.cancel() }
        libraryImportTasks.removeAll()
    }

    func clearImportedLibrary() {
        cancelLibraryImports()
        files.removeAll { ExercitareSeed.chunks[$0.id] == nil }
        sections.removeAll { $0.fileID != nil }
        libSection = sections.first?.id ?? ""
        guard let libraryStorageURL else { return }
        let manager = FileManager.default
        try? manager.removeItem(at: libraryStorageURL)
        let backup = libraryStorageURL.deletingPathExtension().appendingPathExtension("backup.json")
        try? manager.removeItem(at: backup)
    }

    // 朗读

    func toggleSpeaking(_ sectionID: String) {
        if speaking == sectionID { stopSpeaking(); return }
        stopSpeaking()
        let s = section(sectionID)
        let text = ExercitareText.plain(([s.title, s.lead] + s.paras).joined(separator: "。"))
        speaking = sectionID
        speaker.speak(text) { [weak self] in
            Task { @MainActor in if self?.speaking == sectionID { self?.speaking = nil } }
        }
    }

    func stopSpeaking() {
        speaker.stop()
        speaking = nil
    }
}

// MARK: - 专注计时

extension ExercitareStore {
    var focusText: String { String(format: "%02d:%02d", focus.left / 60, focus.left % 60) }

    func setFocusMinutes(_ m: Int) {
        guard !focus.on else { return }
        focus.total = m * 60
        focus.left = m * 60
    }

    func startFocus() {
        focus.on = true
        focus.paused = false
        focus.left = focus.total
        focus.start = Date()
        focusTask?.cancel()
        focusTask = Task {
            while !Task.isCancelled, focus.on {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, focus.on, !focus.paused else { continue }
                focus.left -= 1
                if focus.left <= 0 { finishFocus(completed: true) }
            }
        }
        toast("专注开始")
    }

    func togglePauseFocus() { if focus.on { focus.paused.toggle() } }

    func finishFocus(completed: Bool) {
        let seconds = focus.total - focus.left
        focusTask?.cancel()
        focus.on = false
        focus.paused = false
        focus.left = focus.total
        if seconds > 0 {
            focusLog.insert(ExercitareFocusRecord(seconds: seconds, at: "今天 \(ExercitareDate.hm(focus.start))"), at: 0)
            touch()
        }
        toast(completed ? "专注完成，休息一下吧" : "已结束，本次专注 \(seconds >= 60 ? "\(Int((Double(seconds) / 60).rounded())) 分钟" : "\(seconds) 秒")")
    }
}
