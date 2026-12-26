import ExercitareClientCore
import XCTest
@testable import ExercitareMac

/// 逻辑测试：不渲染界面，直接驱动 ExercitareStore 验证各功能的状态变化。
@MainActor
final class ExercitareStoreTests: XCTestCase {
    func testReviewFlow() {
        let s = ExercitareStore()
        XCTAssertEqual(s.dueCount, 5)
        s.showAnswer(); s.grade(.good)
        XCTAssertEqual(s.dueCount, 4)
        s.showAnswer(); s.grade(.again)
        XCTAssertEqual(s.review.queue.count, 6, "忘记的题应排到队尾")
        // 队列共 6 项：已评 2 项，剩 3 项原有题目 + 队尾重排的那一题；每次评 .easy 清掉 1 项
        for _ in 0..<3 { s.showAnswer(); s.grade(.easy) }
        XCTAssertEqual(s.dueCount, 1, "只剩忘记的那一题，它仍然到期")
        s.showAnswer(); s.grade(.easy)
        XCTAssertEqual(s.dueCount, 0)
        XCTAssertNil(s.currentReview)
        let logged = s.review.log.count
        s.grade(.good)
        XCTAssertEqual(s.review.log.count, logged, "队列走完或没有显示答案时评分无效")
    }

    func testMistakeEditDeleteRestore() {
        let s = ExercitareStore()
        let n = s.mistakes.count
        s.saveEdit("m3", stem: "新题干", mine: "1", answer: "2", solution: "", kp: "kp5", difficulty: 2)
        XCTAssertEqual(s.mistake("m3")?.stem, "新题干")
        s.deleteMistake("m3")
        XCTAssertEqual(s.mistakes.count, n - 1)
        XCTAssertEqual(s.trash.count, 1)
        XCTAssertFalse(s.review.queue.contains("m3"))
        s.restoreFromTrash(s.trash[0])
        XCTAssertEqual(s.mistakes.count, n)
        XCTAssertEqual(s.mistake("m3")?.stem, "新题干")
    }

    func testFilterAndBooks() {
        let s = ExercitareStore()
        s.filter.query = "椭圆"
        XCTAssertEqual(s.filteredMistakes.map(\.id), ["m6"])
        s.filter = ExercitareMistakeFilter(); s.filter.status = .u
        XCTAssertEqual(s.filteredMistakes.count, s.count(.u))
        s.filter = ExercitareMistakeFilter(); s.filter.book = "b2"
        XCTAssertTrue(s.filteredMistakes.allSatisfy { $0.kp == "kp3" && $0.status == .u }, "智能笔记本按规则自动收录")
        s.toggleBook("m1", "b1")
        XCTAssertTrue(s.books[0].ids.contains("m1"))
        s.toggleBook("m1", "b1")
        XCTAssertFalse(s.books[0].ids.contains("m1"))
    }

    func testCaptureAndImport() {
        let s = ExercitareStore()
        let n = s.mistakes.count
        s.startCapture(.photo)
        XCTAssertTrue(s.cap.form.stem.contains("2x^2"))
        XCTAssertTrue(s.saveCapture())
        XCTAssertEqual(s.mistakes.count, n + 1)
        XCTAssertEqual(s.dueCount, 6)
        s.startCapture(.manual)
        XCTAssertFalse(s.saveCapture(), "题干和答案为空时不能保存")
        s.startCapture(.page)
        s.cap.regions = [true, false, true]
        s.importCaptureRegions()
        XCTAssertEqual(s.mistakes.count, n + 3)
        XCTAssertEqual(s.cap.saved.count, 2)
    }

    func testTutorRulesAndQuota() async throws {
        let s = ExercitareStore()
        let sid = s.contextSession(ExercitareLink(kind: .mistake, id: "m2"))
        s.sendTutor("给我一个提示", to: sid)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertTrue(s.session(sid)!.messages.last!.text.contains("配方"))
        XCTAssertFalse(s.session(sid)!.messages.last!.text.contains("所以答案是"), "只给提示时不得揭示答案")
        s.toggleReveal(sid)
        s.sendTutor("告诉我答案", to: sid)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertTrue(s.session(sid)!.messages.last!.text.contains("完整思路"))
        XCTAssertEqual(s.usage[.tutor], 2)

        s.usage[.tutor] = s.quota
        let before = s.session(sid)!.messages.count
        s.sendTutor("再来", to: sid)
        XCTAssertEqual(s.session(sid)!.messages.count, before, "用量用完后不再发送")
    }

    func testContextTutorKeepsConversationAndDraftAcrossEntryPoints() {
        let s = ExercitareStore()
        let generalSession = s.tutorSession
        let link = ExercitareLink(kind: .mistake, id: "m2")
        let sid = s.contextSession(link)
        s.setTutorDraft("保留我的问题", for: sid)
        s.setTutorDraft("另一个对话的草稿", for: generalSession)
        s.aiPanelPresented = true

        s.openTutorSession(sid)

        XCTAssertEqual(s.page, .tutor)
        XCTAssertEqual(s.tutorMode, .chat)
        XCTAssertEqual(s.tutorSession, sid)
        XCTAssertEqual(s.currentSession.sources, [link])
        XCTAssertEqual(s.tutorDraft(for: sid), "保留我的问题")
        XCTAssertFalse(s.aiPanelPresented)

        s.sendTutor(s.tutorDraft(for: sid), to: sid)
        XCTAssertEqual(s.tutorDraft(for: sid), "")
        XCTAssertEqual(s.tutorDraft(for: generalSession), "另一个对话的草稿")
        XCTAssertEqual(s.session(sid)?.messages.last?.text, "保留我的问题")
    }

    func testTutorModelSelectionIsPerSessionAndInherited() {
        let s = ExercitareStore()
        let first = s.newSession(sources: [])
        let other = s.newSession(sources: [])

        s.selectTutorModel("glm", sessionID: first)
        XCTAssertEqual(s.session(first)?.routeID, "glm")
        XCTAssertEqual(s.session(other)?.routeID, "")

        let inherited = s.newSession(sources: [])
        XCTAssertEqual(s.session(inherited)?.routeID, "glm")
        s.selectTutorModel("", sessionID: other)
        XCTAssertEqual(s.session(first)?.routeID, "glm")
        let inheritedDefault = s.newSession(sources: [])
        XCTAssertEqual(s.session(inheritedDefault)?.routeID, "")
    }

    func testTutorModelPreferenceRestoresPerAccountAndEnvironment() throws {
        let suite = "ExercitareStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = ExercitareStore(tutorModelDefaults: defaults)
        first.loadTutorModelPreference(for: "https://api-a.example|alice")
        let session = first.newSession(sources: [])
        first.selectTutorModel("glm", sessionID: session)

        let reopened = ExercitareStore(tutorModelDefaults: defaults)
        reopened.loadTutorModelPreference(for: "https://api-a.example|alice")
        XCTAssertEqual(reopened.lastTutorRouteID, "glm")
        XCTAssertEqual(reopened.session(reopened.newSession(sources: []))?.routeID, "glm")

        reopened.loadTutorModelPreference(for: "https://api-a.example|bob")
        XCTAssertEqual(reopened.lastTutorRouteID, "")
        reopened.loadTutorModelPreference(for: "https://api-b.example|alice")
        XCTAssertEqual(reopened.lastTutorRouteID, "")
        reopened.loadTutorModelPreference(for: "https://api-a.example|alice")
        XCTAssertEqual(reopened.lastTutorRouteID, "glm")
    }

    func testCloudRouteRequiresPreview() {
        let s = ExercitareStore()
        XCTAssertFalse(s.needsPreview(.tutor))
        s.toggleProvider("deepseek")
        XCTAssertEqual(s.availableModels.count, 3, "没有密钥时云端模型不可用")
        s.setProvider("deepseek", key: "sk-demo")
        XCTAssertEqual(s.availableModels.count, 5)
        s.routes[.tutor] = ExercitareRoute("deepseek", "deepseek-chat")
        XCTAssertTrue(s.needsPreview(.tutor))
        let sid = s.contextSession(ExercitareLink(kind: .mistake, id: "m1"))
        s.sendTutor("提示", to: sid)
        if case .preview = s.modal {} else { XCTFail("使用云端模型时发送前必须先预览") }
        XCTAssertEqual(s.session(sid)!.messages.count, 0, "确认预览之前不得发送")
        s.setProvider("deepseek", key: "")
        XCTAssertEqual(s.routes[.tutor]?.provider, "ollama", "密钥被清掉后路由应回退到可用的服务商")
    }

    func testCrossVerifyWarning() {
        let s = ExercitareStore()
        XCTAssertTrue(s.crossVerifyDisabled)
        s.toggleProvider("deepseek"); s.setProvider("deepseek", key: "k")
        s.routes[.verify] = ExercitareRoute("deepseek", "deepseek-chat")
        XCTAssertFalse(s.crossVerifyDisabled)
    }

    func testAssessmentEvidenceRule() async throws {
        let s = ExercitareStore()
        s.startAssess("m2")
        s.assessGo(2); s.assessGo(3)
        s.assessRun()
        try await Task.sleep(nanoseconds: 1_100_000_000)
        XCTAssertEqual(s.assess.result?.map(\.points), [nil, nil, nil, 2])
        s.assess.step = 4
        s.assess.review[0] = 1
        s.assessSave()
        XCTAssertTrue(s.mistake("m2")!.history[0].result.contains("我的复核 3 / 10"))

        s.startAssess("m2")
        s.assess.text = "解：最大值 3，最小值 0。"
        s.assessGo(2); s.assessGo(3); s.assessRun()
        try await Task.sleep(nanoseconds: 1_100_000_000)
        XCTAssertEqual(s.assess.result?.map(\.points), [nil, nil, nil, nil], "文字里找不到证据时一律不评分")
    }

    func testKnowledgeSearch() {
        let s = ExercitareStore()
        let r = s.kbSearch("对称轴")
        XCTAssertTrue((3...8).contains(r.count))
        XCTAssertTrue(r.contains { $0.kind == .section })
        XCTAssertTrue(s.kbSearch("象限").contains { $0.kind == .file }, "导入资料里的段落也能检索")
        XCTAssertTrue(s.kbSearch("zzzz").isEmpty)
        XCTAssertTrue(s.kbSearch("  ").isEmpty)
    }

    func testPracticeFlow() async throws {
        let s = ExercitareStore()
        s.practice.count = 5
        let history = s.practiceHistory.count, mistakes = s.mistakes.count
        s.generatePractice()
        XCTAssertEqual(s.practice.items.count, 5)
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(s.practice.mode, .running)
        for i in 0..<5 {
            let wrong = s.practice.items[s.practice.index].order.first { $0 != 0 }!
            s.pickAnswer(i == 0 ? wrong : 0); s.submitPractice()
            if i == 0 { s.addPracticeMistake() }
            s.nextPractice()
        }
        XCTAssertEqual(s.practice.mode, .done)
        XCTAssertEqual(s.practiceHistory.count, history + 1)
        XCTAssertEqual(s.practiceHistory.last?.correct, 4)
        XCTAssertEqual(s.mistakes.count, mistakes + 1)
    }

    func testPlanValidationAndSuggestions() {
        let s = ExercitareStore()
        XCTAssertNotNil(s.addEvent(day: 1, start: "19:00", end: "19:30", title: "  ", type: .review))
        XCTAssertNotNil(s.addEvent(day: 1, start: "21:00", end: "20:00", title: "x", type: .review))
        let n = s.events.count
        XCTAssertNil(s.addEvent(day: 1, start: "20:00", end: "21:00", title: "背诵公式", type: .note))
        XCTAssertEqual(s.events.count, n + 1)
        let list = s.planSuggestions()
        XCTAssertEqual(list.count, 3)
        s.acceptSuggestions(list)
        XCTAssertEqual(s.events.count, n + 4)
        XCTAssertEqual(s.planDay, 4)
    }

    func testClassesFamilyAndTeaching() {
        let s = ExercitareStore()
        XCTAssertFalse(s.joinClass(code: "abc"))
        XCTAssertTrue(s.joinClass(code: "ab12cd"))
        XCTAssertEqual(s.classes.count, 2)
        for q in ["q2", "q3", "q4"] { s.assignPicks["a1|\(q)"] = 0 }
        s.submitAssignment("a1")
        XCTAssertEqual(s.assignments[0].score, "3 / 3")
        let events = s.events.count
        s.acceptProposal("fp1", minutes: 20)
        XCTAssertEqual(s.events.count, events + 1)
        XCTAssertEqual(s.events.last?.end, "20:50")
        s.generateRecoveryCodes()
        XCTAssertEqual(s.family.recoveryCodes.count, 6)
        XCTAssertTrue(s.family.recoveryCodes.allSatisfy { $0.range(of: "^[A-Z2-9]{4}-[A-Z2-9]{4}$", options: .regularExpression) != nil })
        XCTAssertFalse(s.teachGrade(assignment: "ta1", student: 1, score: "  ", note: ""))
        XCTAssertTrue(s.teachGrade(assignment: "ta1", student: 1, score: "2 / 3", note: "好"))
        XCTAssertEqual(s.teaching[0].subs[1].state, .graded)
        s.teachAssign(title: "二次函数专项", kp: "kp3", due: Date())
        XCTAssertEqual(s.teaching[0].questions.count, 5)
        XCTAssertEqual(s.teaching[0].subs.count, 5)
    }

    func testBackupRoundTripAndValidation() throws {
        let s = ExercitareStore()
        let data = try JSONEncoder().encode(s.makeBackup())
        s.mistakes = []; s.notes = []
        let (b, err) = s.decodeBackup(data)
        XCTAssertNil(err)
        s.apply(try XCTUnwrap(b))
        XCTAssertEqual(s.mistakes.count, 10)
        XCTAssertEqual(s.review.queue.count, s.dueCount)
        XCTAssertNotNil(s.decodeBackup(Data("not json".utf8)).1)
        var bad = s.makeBackup(); bad.app = "other"
        XCTAssertNotNil(s.validate(bad))
        var broken = s.makeBackup(); broken.mistakes[0].kp = "nope"
        XCTAssertNotNil(s.validate(broken))
    }

    func testNotesAndExcerpt() {
        let s = ExercitareStore()
        let n = s.notes.count
        s.newNote()
        s.updateNote(s.libNote!, title: "临时", body: "内容")
        XCTAssertEqual(s.note(s.libNote!)?.title, "临时")
        s.deleteNote(s.libNote!)
        XCTAssertEqual(s.notes.count, n)
        XCTAssertEqual(s.trash.count, 1)
        s.excerpt("当 x = 2 时", from: "s34")
        XCTAssertEqual(s.notes.first?.link, ExercitareLink(kind: .section, id: "s34"))
        XCTAssertTrue(s.notes.first!.body.contains("「当 x = 2 时」"))
    }

    func testPlainTextAndKeySentence() {
        XCTAssertEqual(ExercitareText.plain(#"令 $x+3=0$，得 $x=-3$。"#), "令 x+3=0，得 x=-3。")
        XCTAssertEqual(ExercitareText.plain(#"$\frac{4}{5}$"#), "(4)/(5)")
        XCTAssertEqual(ExercitareSeed.sections()[1].keySentence, #"当 $x=2$ 时，平方项取到最小值 0，此时函数值为 $-1$。"#)
    }

    func testFocusTimer() async throws {
        let s = ExercitareStore()
        s.setFocusMinutes(45)
        s.startFocus()
        try await Task.sleep(nanoseconds: 2_300_000_000)
        XCTAssertLessThan(s.focus.left, 2700)
        s.togglePauseFocus()
        let left = s.focus.left
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(s.focus.left, left, "暂停时不计时")
        let logs = s.focusLog.count
        s.finishFocus(completed: false)
        XCTAssertEqual(s.focusLog.count, logs + 1)
        XCTAssertFalse(s.focus.on)
    }

    func testSeedIntegrity() {
        let s = ExercitareStore()
        for m in s.mistakes { XCTAssertNotNil(s.kps.first { $0.id == m.kp }, "错题 \(m.id) 的知识点不存在") }
        for e in s.edges { XCTAssertNotNil(s.kps.first { $0.id == e.0 }); XCTAssertNotNil(s.kps.first { $0.id == e.1 }) }
        for q in s.bank { XCTAssertEqual(q.options.count, 4); XCTAssertNotNil(s.kps.first { $0.id == q.kp }) }
        for (id, _) in ExercitareSeed.diagnoses { XCTAssertNotNil(s.mistake(id)) }
        XCTAssertEqual(ExercitareSeed.time().count, 2)
    }

    func testBackendLatexIsConvertedForTypesetting() {
        XCTAssertEqual(ExercitareLatex.normalize(#"若 \(a=\frac{1}{2}\) 求值"#), "若 $a=\\frac{1}{2}$ 求值")
        XCTAssertEqual(ExercitareLatex.normalize("先算\n\\[\nx+1\n\\]\n再算"), "先算\n$x+1$\n再算")
        XCTAssertEqual(ExercitareLatex.normalize(nil), "")
    }

    func testOCRCompletionPublishesStemAnswerAndAnalysis() {
        let s = ExercitareStore()
        let id = UUID()
        let key = id.uuidString.lowercased()
        s.mistakes = []
        s.selectedMistake = nil
        s.cap.remoteID = key

        s.applyLiveRecognition(Mistake(
            id: id,
            subjectID: 1,
            content: MistakeContent(images: ["question.jpg"]),
            ocrStatus: .recognizing,
            difficulty: 3
        ))
        XCTAssertEqual(s.mistake(key)?.stem, "正在识别题干、答案和解析…")
        XCTAssertTrue(s.cap.form.stem.isEmpty)

        s.applyLiveRecognition(Mistake(
            id: id,
            subjectID: 1,
            content: MistakeContent(
                stemText: "识别题干",
                images: ["question.jpg"],
                answer: "识别答案",
                analysis: "识别解析"
            ),
            ocrStatus: .done,
            difficulty: 3,
            kpIDs: [108]
        ))

        XCTAssertEqual(s.mistake(key)?.stem, "识别题干")
        XCTAssertEqual(s.mistake(key)?.answer, "识别答案")
        XCTAssertEqual(s.mistake(key)?.solution, "识别解析")
        XCTAssertEqual(s.cap.form.stem, "识别题干")
        XCTAssertEqual(s.cap.form.answer, "识别答案")
        XCTAssertEqual(s.cap.form.solution, "识别解析")
        XCTAssertEqual(s.liveOriginals[key]?.ocrStatus, .done)
        XCTAssertEqual(s.selectedMistake, key)
    }

    func testKnowledgeGraphKeepsAncestorsAndAggregatesMastery() {
        let points: [Int64: KnowledgePoint] = [
            1: KnowledgePoint(id: 1, parentID: nil, name: "四年级", level: 1),
            2: KnowledgePoint(id: 2, parentID: 1, name: "大数", level: 2),
            3: KnowledgePoint(id: 3, parentID: 2, name: "近似数", level: 3),
            9: KnowledgePoint(id: 9, parentID: nil, name: "无关", level: 1)
        ]
        func m(_ id: String, _ kp: String, _ st: ExercitareStatus) -> ExercitareMistake {
            ExercitareMistake(id: id, kp: kp, stem: "", mine: "", answer: "", solution: "", hints: [], causes: [], tags: [], difficulty: 1,
                      source: "", createdAt: "", status: st, due: false, interval: 0, history: [])
        }
        let g = ExercitareMap.graph(points: points, mistakes: [m("a", "kp3", .m), m("b", "kp3", .u)])
        XCTAssertEqual(Set(g.kps.map(\.id)), ["kp1", "kp2", "kp3"], "没有错题的无关分支不画")
        XCTAssertEqual(Set(g.edges.map { "\($0.0)>\($0.1)" }), ["kp1>kp2", "kp2>kp3"])
        XCTAssertEqual(g.kps.first { $0.id == "kp1" }?.mastery, 50, "上级节点的掌握度由整条分支的错题汇总")
        XCTAssertTrue(g.kps.allSatisfy { $0.x >= 0 && $0.x <= 800 && $0.y >= 0 && $0.y <= g.size.height })
    }
}
