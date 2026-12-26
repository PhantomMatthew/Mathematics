import AppKit
import PDFKit
import SwiftUI
import XCTest
import ExercitareClientCore
@testable import ExercitareMac

/// 连本机真实后端的集成测试（需要 make devstack-up，并已用 scripts/import_samples.py 导入样例）。
/// 只有设置了 TEST_RUNNER_EXERCITARE_LIVE_PHONE=13800001212 才会运行；用内存令牌和内存库，不碰 Keychain 和本机数据库。
/// 设置 TEST_RUNNER_EXERCITARE_SNAPSHOT_DIR 可顺便截图。
@MainActor
final class ExercitareLiveTests: XCTestCase {
    @MainActor
    private final class BatchCleanup {
        var candidates: [UUID] = []
    }

    private func loggedInStore() async throws -> ExercitareStore {
        guard let phone = ProcessInfo.processInfo.environment["EXERCITARE_LIVE_PHONE"] else { throw XCTSkip("未设置 EXERCITARE_LIVE_PHONE，跳过真实后端测试") }
        let env = AppEnvironment.live(tokenStore: InMemoryTokenStore(), localStore: try GRDBLocalStore.makeInMemory())
        let store = ExercitareStore(env: env)
        XCTAssertFalse(store.loggedIn, "连后端时应先停在登录页")
        try await store.liveSendCode(phone: phone)
        let code = await ExercitareStore.devSMSCode(phone: phone)
        try await store.liveLogin(phone: phone, code: try XCTUnwrap(code, "读不到开发验证码"))
        return store
    }

    private func snapshot(_ store: ExercitareStore, _ name: String, size: CGSize = CGSize(width: 1440, height: 900)) throws {
        guard let dir = ProcessInfo.processInfo.environment["EXERCITARE_SNAPSHOT_DIR"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) else { return }
        let host = NSHostingView(rootView: ExercitareRootView().environmentObject(store))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
    }

    func testRetestPaperRealExport() async throws {
        let s = try await loggedInStore()
        let source = try XCTUnwrap(s.mistakes.first)
        s.retestScope = .kp
        s.retestKP = source.kp
        s.retestShuffle = false
        s.createRetestPaper()
        for _ in 0..<600 where s.retestBusy { try await Task.sleep(nanoseconds: 200_000_000) }
        let job = try XCTUnwrap(s.retestJob, s.retestError ?? "未返回整卷任务")
        XCTAssertEqual(job.status, .done, s.retestError ?? "整卷渲染失败")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try await ExportPDFDownloader.download(job: job, to: directory)
        let document = try XCTUnwrap(PDFDocument(url: file))
        XCTAssertGreaterThan(document.pageCount, 0)
        let text = document.string ?? ""
        XCTAssertTrue(text.contains("错题再测试卷"))
        XCTAssertTrue(text.contains("姓名"))
        XCTAssertTrue(text.contains("班级"))
        XCTAssertTrue(text.contains("日期"))
        XCTAssertFalse(text.contains("答案："))
        XCTAssertFalse(text.contains("解析："))
    }

    private func verifyRealBatch(photoMarker: String, expectedCount: Int, requireMarks: Bool, useAIJudge: Bool = false) async throws {
        let s = try await loggedInStore()
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("samples/20261212-math")
        let photo = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: sample, includingPropertiesForKeys: nil).first {
            $0.lastPathComponent.contains(photoMarker)
        })
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: photo, to: folder.appendingPathComponent(photo.lastPathComponent))
        let cleanup = BatchCleanup()
        addTeardownBlock { @MainActor in
            if let env = s.env {
                for id in cleanup.candidates { try? await env.mistakes.delete(id: id) }
                await env.sync.syncNow()
            }
            try? FileManager.default.removeItem(at: folder)
        }

        s.liveStartCapture(.folder)
        if useAIJudge {
            s.cap.markFilter = []
            s.toggleBatchAIJudge()
        }
        s.liveCaptureFolder(folder)
        for _ in 0..<1800 where s.cap.batchRunning { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertFalse(s.cap.batchRunning)
        XCTAssertEqual(s.cap.batchItems.count, expectedCount)
        cleanup.candidates = s.cap.batchItems.compactMap(\.remoteID)
        if expectedCount > 1 {
            XCTAssertTrue(s.cap.batchItems.allSatisfy(\.splitCandidate), "多题图片应展开成独立题项")
            if requireMarks {
                let marked = s.cap.batchItems.filter { !$0.marks.isEmpty }
                XCTAssertFalse(marked.isEmpty, "没有识别到任何错题标记")
                XCTAssertTrue(marked.allSatisfy { $0.status == .ready && $0.selected })
            }
            if useAIJudge {
                let judged = s.cap.batchItems.filter { $0.content?.llmIncorrect == true }
                XCTAssertFalse(judged.isEmpty, "LLM 没有明确判错任何题目")
                XCTAssertTrue(judged.allSatisfy { $0.status == .ready && $0.selected })
            }
            XCTAssertTrue(s.cap.batchItems.allSatisfy { $0.content?.questionCount == 1 })
        } else {
            let item = try XCTUnwrap(s.cap.batchItems.first)
            XCTAssertEqual(item.content?.questionCount, 1)
            XCTAssertEqual(item.status, .ready, item.failure ?? "未满足批量导入条件")
        }
        let selectedCount = s.cap.batchItems.filter { $0.status == .ready && $0.selected }.count
        s.liveImportBatch()
        for _ in 0..<300 where s.cap.step != 3 { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(s.cap.step, 3)
        XCTAssertEqual(s.cap.saved.count, selectedCount)
        cleanup.candidates.append(contentsOf: s.cap.saved.compactMap { UUID(uuidString: $0) })
        if requireMarks {
            XCTAssertNotNil(s.liveOriginals.values.first { $0.content.mistakeMarks?.isEmpty == false })
        }
    }

    func testBatchFolderRealOCR() async throws {
        try await verifyRealBatch(photoMarker: "20261212193822_90", expectedCount: 2, requireMarks: true)
    }

    func testBatchFolderRealLLMJudge() async throws {
        try await verifyRealBatch(photoMarker: "20261212193822_90", expectedCount: 2, requireMarks: false, useAIJudge: true)
    }

    func testSingleQuestionFolderRealOCR() async throws {
        try await verifyRealBatch(photoMarker: "20261212193825_91", expectedCount: 1, requireMarks: false)
    }

    /// 桌面端没有签名证书时（ad-hoc）Keychain 也要能存取令牌，否则登录后重启就丢会话
    func testKeychainRoundTripWhenAdHocSigned() throws {
        guard ProcessInfo.processInfo.environment["EXERCITARE_LIVE_PHONE"] != nil else { throw XCTSkip("未设置 EXERCITARE_LIVE_PHONE") }
        let store = KeychainTokenStore(service: "com.phantommatthew.exercitare.test-\(UUID().uuidString)")
        let tokens = StoredTokens(accessToken: "a", accessTokenExpiresAt: Date().addingTimeInterval(60), refreshToken: "r", refreshTokenExpiresAt: Date().addingTimeInterval(600))
        try store.save(tokens)
        XCTAssertEqual(try store.load()?.refreshToken, "r")
        try store.clear()
        XCTAssertNil(try store.load())
    }

    func testEmptyAccountLoginRendersHome() async throws {
        let s = try await loggedInStore()
        XCTAssertTrue(s.loggedIn)
        XCTAssertNil(s.liveError)
        XCTAssertTrue(s.mistakes.isEmpty, "该用例需要没有错题的测试账号")
        try snapshot(s, "empty-account-home")
    }

    func testLoginLoadsRealData() async throws {
        let s = try await loggedInStore()
        XCTAssertTrue(s.loggedIn)
        XCTAssertNil(s.liveError)
        XCTAssertGreaterThanOrEqual(s.mistakes.count, 75, "样例 75 题应全部同步下来")
        XCTAssertGreaterThanOrEqual(s.dueCount, 50, "75 题都已到期，今日复习队列至少放满 50 题（本地队列上限 50）")
        XCTAssertFalse(s.kps.isEmpty)
        XCTAssertFalse(s.edges.isEmpty, "知识点应带上级连线")
        XCTAssertTrue(s.tags.contains { $0.name == "行程与时钟" })

        let first = try XCTUnwrap(s.mistakes.first { $0.source.contains("第 1 题") })
        XCTAssertFalse(first.stem.contains("\\("), "后端的 \\( \\) 应转成 $ $ 才能排版")
        XCTAssertFalse(first.images.isEmpty, "样例题带原图")
        XCTAssertFalse(first.answer.isEmpty)

        let key = try XCTUnwrap(first.images.first)
        s.loadPhoto(key)
        for _ in 0..<50 where s.photos[key] == nil { try await Task.sleep(nanoseconds: 200_000_000) }
        let img = try XCTUnwrap(s.photos[key], "受保护的原图应能读出来")
        XCTAssertGreaterThan(img.size.width, 500)

        // 拍照录入：用样例照片走完 上传 → 识别 → 校对 → 保存，再删掉这道测试题
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("samples/20261212-math")
        let photo = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: sample, includingPropertiesForKeys: nil).first { $0.pathExtension.lowercased() == "jpg" })
        let before = s.mistakes.count
        s.liveCapture(photo: try Data(contentsOf: photo), name: "集成测试")
        for _ in 0..<1800 where s.cap.progress < 100 { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(s.cap.progress, 100, "识别等待应有界（5 分钟 + 同步请求余量）")
        XCTAssertNil(s.cap.failure)
        let remote = try XCTUnwrap(s.cap.remoteID)
        s.cap.form.stem = "集成测试题：$1+1=$ ？"
        s.cap.form.answer = "2"
        XCTAssertTrue(s.saveCapture())
        for _ in 0..<150 where s.cap.step != 3 { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(s.cap.step, 3, "保存后应进入完成页")
        for _ in 0..<50 where s.mistakes.count == before { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(s.mistakes.count, before + 1)
        XCTAssertEqual(s.mistake(remote)?.stem, "集成测试题：$1+1=$ ？")
        s.deleteMistake(remote)
        await s.env?.sync.syncNow()
        XCTAssertNil(s.mistake(remote))

        // 真实 AI 导师：服务端预览前不得调用模型，确认后返回引用和模型来源。
        let sid = s.newSession(sources: [ExercitareLink(kind: .mistake, id: first.id)])
        s.sendTutor("请只给一个提示", to: sid)
        for _ in 0..<600 where s.tutorPreview == nil { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertNotNil(s.tutorPreview)
        XCTAssertNotNil(s.tutorPreview?["preview_token"])
        s.closeModal()
        s.sendTutor("请只给一个提示", to: sid, confirmed: true)
        for _ in 0..<600 where s.session(sid)?.messages.isEmpty ?? true { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(s.session(sid)?.messages.count, 2)
        let reply = try XCTUnwrap(s.session(sid)?.messages.last)
        XCTAssertFalse(reply.text.isEmpty)
        XCTAssertNotNil(reply.provider)
        XCTAssertEqual(reply.model, "k3.1-pro-highspeed")
        s.deleteSession(sid)
        for _ in 0..<100 where s.session(sid) != nil { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertNil(s.session(sid))

        // 真实分步评估：确认转写和量规，预览后评分，再由本人复核保存。
        s.startAssess(first.id)
        for _ in 0..<600 where s.assess.remoteID == nil || s.assess.busy { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertNotNil(s.assess.remoteID)
        s.assess.text = "将等式两边同时减去 1，得到 x=1。"
        s.assess.confirmed = true
        s.assess.rubric = [ExercitareRubricItem(criterion: "写出等式变形和结论", max: 2)]
        s.assessGo(2)
        for _ in 0..<600 where s.assess.step != 2 || s.assess.busy { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(s.assess.step, 2, s.liveError ?? "转写提交失败")
        s.assessRun()
        for _ in 0..<600 where s.assessmentPreview == nil || s.assess.busy { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertNotNil(s.assessmentPreview, s.toastText ?? "评分预览失败")
        s.closeModal()
        s.confirmAssessmentPreview()
        for _ in 0..<600 where s.assess.result == nil || s.assess.busy { try await Task.sleep(nanoseconds: 200_000_000) }
        var gradedStep = try XCTUnwrap(s.assess.result?.first)
        if gradedStep.evidence.isEmpty {
            gradedStep.evidence = "将等式两边同时减去 1，得到 x=1。"
            s.assess.result![0] = gradedStep
        }
        s.assess.decision = "accepted"
        s.assess.note = "原生集成测试复核"
        s.assessSave()
        for _ in 0..<600 where !s.assess.saved || s.assess.busy { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertTrue(s.assess.saved)
        XCTAssertEqual(s.mistake(first.id)?.history.first?.type, "分步评估")
        if let assessmentID = s.assess.remoteID {
            _ = try await s.learningRequest("/learning/assessments/\(assessmentID)", "DELETE")
        }

        s.go(.mistakes); s.selectedMistake = first.id
        try snapshot(s, "live-mistakes")
        s.go(.review)
        try snapshot(s, "live-review")
        s.go(.graph)
        try snapshot(s, "live-graph")
        s.go(.home)
        try snapshot(s, "live-home")
    }
}
