import AppKit
import ExercitareClientCore
import XCTest
@testable import ExercitareMac

@MainActor
final class ExercitareBatchCaptureTests: XCTestCase {
    private final class Capture: CaptureService, @unchecked Sendable {
        var uploads = 0
        var uploadFailures = 0
        var confirmFailures = 0
        var allSingleQuestion = false
        var splitQuestions: [MistakeContent]?
        var recognitionDelay: UInt64 = 0
        var staged: [UUID: Mistake] = [:]
        var confirmed: [UUID: Mistake] = [:]

        func uploadImage(data: Data, fileExt: String, contentType: String) async throws -> String {
            uploads += 1
            if uploadFailures > 0 {
                uploadFailures -= 1
                throw MockServices.MockError.failed("模拟上传失败")
            }
            return "batch/\(uploads).jpg"
        }

        func createLocalMistake(subjectID: Int, difficulty: Int, objectKey: String) async throws -> Mistake {
            let mistake = Mistake(
                subjectID: subjectID,
                content: MistakeContent(
                    stemText: "第 \(uploads) 题",
                    images: [objectKey],
                    answer: "答案 \(uploads)",
                    mistakeMarks: uploads == 1 ? ["circle"] : [],
                    questionCount: splitQuestions?.count ?? (allSingleQuestion || uploads == 3 ? 1 : 2),
                    questions: splitQuestions
                ),
                ocrStatus: .done,
                difficulty: difficulty,
                kpIDs: [11]
            )
            staged[mistake.id] = mistake
            return mistake
        }

        func mistake(id: UUID) async throws -> Mistake? {
            if recognitionDelay > 0 { try await Task.sleep(nanoseconds: recognitionDelay) }
            return staged[id]
        }

        func confirmOCR(id: UUID, content: MistakeContent, kpIDs: [Int64], accepted: Bool) async throws -> Mistake {
            if confirmFailures > 0 {
                confirmFailures -= 1
                throw MockServices.MockError.failed("模拟确认失败")
            }
            guard var mistake = staged[id] else { throw MockServices.MockError.failed("候选不存在") }
            mistake.content = content
            mistake.kpIDs = kpIDs
            mistake.ocrStatus = .done
            confirmed[id] = mistake
            return mistake
        }
    }

    private final class Mistakes: MistakeService, @unchecked Sendable {
        let capture: Capture
        var deleted: [UUID] = []
        init(capture: Capture) { self.capture = capture }
        func list(tagID: UUID?) async throws -> [Mistake] { Array(capture.confirmed.values) }
        func detail(id: UUID) async throws -> Mistake? { capture.confirmed[id] }
        func update(_ mistake: Mistake) async throws -> Mistake { mistake }
        func create(subjectID: Int, content: MistakeContent, difficulty: Int, kpIDs: [Int64], tagIDs: [UUID]) async throws -> Mistake {
            let mistake = Mistake(subjectID: subjectID, content: content, difficulty: difficulty, tagIDs: tagIDs, kpIDs: kpIDs)
            capture.confirmed[mistake.id] = mistake
            return mistake
        }
        func delete(id: UUID) async throws { deleted.append(id) }
        func snapshots(mistakeID: UUID) async throws -> [LocalSnapshot] { [] }
        func batch(ids: [UUID], action: MistakeBatchAction) async throws -> MistakeBatchResult {
            MistakeBatchResult(results: [])
        }
    }

    private func makeStore() -> (ExercitareStore, Capture, Mistakes) {
        let capture = Capture()
        let mistakes = Mistakes(capture: capture)
        let env = AppEnvironment(
            auth: MockServices.Auth(), review: MockServices.Review(), mistakes: mistakes,
            tags: MockServices.Tags(), knowledge: MockServices.Knowledge(), deadLetters: MockServices.DeadLetters(),
            capture: capture, practice: MockServices.Practice(), stats: MockServices.Stats(),
            export: MockServices.Export(), pushTokens: MockServices.PushTokens(), profile: MockServices.Profile(),
            sync: MockServices.Sync(), onDeviceOCR: MockServices.OnDeviceOCR()
        )
        return (ExercitareStore(env: env), capture, mistakes)
    }

    private func wait(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("等待批量录入状态超时")
    }

    private func pngData() throws -> Data {
        let image = NSImage(size: NSSize(width: 12, height: 12))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 12, height: 12).fill()
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func makeImageFolder(count: Int) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try pngData()
        for index in 0..<count {
            try data.write(to: folder.appendingPathComponent("\(index).png"))
        }
        return folder
    }

    func testBatchFolderFiltersAndImportsOnlyMatchingImages() async throws {
        let (s, capture, mistakes) = makeStore()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = folder.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = try pngData()
        try data.write(to: folder.appendingPathComponent("a.png"))
        try data.write(to: nested.appendingPathComponent("b.png"))
        try data.write(to: nested.appendingPathComponent("c.png"))
        try data.write(to: folder.appendingPathComponent(".hidden.png"))
        try Data("text".utf8).write(to: folder.appendingPathComponent("notes.txt"))

        s.liveStartCapture(.folder)
        s.cap.markFilter = [.circle]
        s.liveCaptureFolder(folder)
        try await wait { !s.cap.batchRunning && s.cap.batchItems.count == 3 }

        XCTAssertEqual(s.cap.batchItems.filter { $0.status == .ready }.count, 2)
        XCTAssertEqual(s.cap.batchItems.filter { $0.status == .excluded }.count, 1)
        XCTAssertEqual(s.cap.batchItems.first { $0.content?.questionCount == 2 && $0.status == .ready }?.marks, [.circle])
        let single = try XCTUnwrap(s.cap.batchItems.first { $0.content?.questionCount == 1 })
        XCTAssertEqual(single.status, .ready, "单题图片没有标记也应允许导入")
        XCTAssertTrue(single.marks.isEmpty)
        XCTAssertEqual(mistakes.deleted.count, 1, "只有多题且无匹配标记的候选应删除")

        s.liveImportBatch()
        try await wait { s.cap.step == 3 }
        XCTAssertEqual(s.cap.saved.count, 2)
        XCTAssertEqual(capture.confirmed.count, 2)
        XCTAssertEqual(capture.confirmed.values.first { $0.content.questionCount == 2 }?.content.mistakeMarks, ["circle"])
        XCTAssertEqual(s.mistakes.count, 2)
        XCTAssertTrue(ExercitareStore.batchMarksMatch([], required: [.circle]), "单题图片直接导入")
        XCTAssertFalse(ExercitareStore.batchMarksMatch([], required: [.circle], questionCount: 2))
        XCTAssertFalse(ExercitareStore.batchMarksMatch([.cross], required: [.circle], questionCount: 2))
        XCTAssertFalse(ExercitareStore.batchMarksMatch([.cross], required: [], questionCount: 2))
        XCTAssertTrue(ExercitareStore.batchMarksMatch([.cross], required: [.circle, .cross], questionCount: 2))
        XCTAssertTrue(ExercitareStore.batchMarksMatch([], required: [], questionCount: 2, llmIncorrect: true, aiJudgeEnabled: true))
        XCTAssertFalse(ExercitareStore.batchMarksMatch([], required: [], questionCount: 2, llmIncorrect: true, aiJudgeEnabled: false))
        XCTAssertFalse(ExercitareStore.batchMarksMatch([], required: [], questionCount: 2, llmIncorrect: false, aiJudgeEnabled: true))
        XCTAssertFalse(ExercitareStore.batchMarksMatch([], required: [], questionCount: 2, llmIncorrect: nil, aiJudgeEnabled: true))
    }

    func testMultipleQuestionsAreFilteredAndImportedIndividually() async throws {
        let (s, capture, mistakes) = makeStore()
        let folder = try makeImageFolder(count: 1)
        defer { try? FileManager.default.removeItem(at: folder) }
        capture.splitQuestions = [
            MistakeContent(stemText: "被打叉的错题", answer: "答案一", mistakeMarks: ["cross"], questionCount: 1),
            MistakeContent(stemText: "没有标记的题", answer: "答案二", questionCount: 1)
        ]

        s.liveStartCapture(.folder)
        s.liveCaptureFolder(folder)
        try await wait { !s.cap.batchRunning && s.cap.batchItems.count == 2 }

        let wrong = try XCTUnwrap(s.cap.batchItems.first { $0.content?.stemText == "被打叉的错题" })
        let unmarked = try XCTUnwrap(s.cap.batchItems.first { $0.content?.stemText == "没有标记的题" })
        XCTAssertEqual(wrong.status, .ready)
        XCTAssertTrue(wrong.selected)
        XCTAssertEqual(wrong.questionNumber, 1)
        XCTAssertTrue(wrong.splitCandidate)
        XCTAssertEqual(unmarked.status, .excluded)
        XCTAssertFalse(unmarked.selected)
        XCTAssertEqual(unmarked.questionNumber, 2)
        XCTAssertEqual(mistakes.deleted.count, 1, "展开后应删除父 OCR 候选")

        s.liveImportBatch()
        try await wait { s.cap.step == 3 }
        XCTAssertEqual(capture.confirmed.count, 1, "只创建符合筛选条件的那一道题")
        XCTAssertEqual(capture.confirmed.values.first?.content.stemText, "被打叉的错题")
        XCTAssertEqual(capture.confirmed.values.first?.content.questionCount, 1)
        XCTAssertEqual(capture.confirmed.values.first?.content.images, ["batch/1.jpg"])
        XCTAssertEqual(s.cap.saved.count, 1)
        XCTAssertEqual(s.captureHistory.first?.status, .completed)
    }

    func testLLMJudgeOptionSelectsOnlyExplicitlyIncorrectQuestion() async throws {
        let (s, capture, _) = makeStore()
        let folder = try makeImageFolder(count: 1)
        defer { try? FileManager.default.removeItem(at: folder) }
        capture.splitQuestions = [
            MistakeContent(stemText: "没有批改但答错", answer: "标准答案", llmIncorrect: true, incorrectReason: "学生计算结果与验算不符"),
            MistakeContent(stemText: "无法判断的题", answer: "标准答案", llmIncorrect: nil),
            MistakeContent(stemText: "作答正确的题", answer: "标准答案", llmIncorrect: false)
        ]
        s.liveStartCapture(.folder)
        s.cap.markFilter = []
        s.toggleBatchAIJudge()
        XCTAssertTrue(s.cap.aiJudgeEnabled)
        XCTAssertTrue(s.cap.hasBatchFilter)

        s.liveCaptureFolder(folder)
        try await wait { !s.cap.batchRunning && s.cap.batchItems.count == 3 }
        XCTAssertEqual(s.cap.batchItems.filter { $0.status == .ready }.map(\.content?.stemText), ["没有批改但答错"])
        XCTAssertEqual(s.cap.batchItems.filter { $0.status == .excluded }.count, 2)

        s.liveImportBatch()
        try await wait { s.cap.step == 3 }
        XCTAssertEqual(capture.confirmed.count, 1)
        XCTAssertEqual(capture.confirmed.values.first?.content.stemText, "没有批改但答错")
        XCTAssertEqual(capture.confirmed.values.first?.content.llmIncorrect, true)
        XCTAssertEqual(s.captureHistory.first?.aiJudgeEnabled, true)
    }

    func testHistoryRetriesRecognitionFailureWithoutDuplicatingReadyItems() async throws {
        let (s, capture, _) = makeStore()
        let folder = try makeImageFolder(count: 2)
        defer { try? FileManager.default.removeItem(at: folder) }
        capture.uploadFailures = 1
        capture.allSingleQuestion = true

        s.liveStartCapture(.folder)
        s.liveCaptureFolder(folder)
        try await wait { !s.cap.batchRunning && s.cap.batchItems.count == 2 }
        let history = try XCTUnwrap(s.captureHistory.first)
        XCTAssertEqual(history.failedCount, 1)
        XCTAssertEqual(history.status, .failed)
        XCTAssertTrue(history.canRetry)

        s.retryCaptureHistory(history.id)
        try await wait { s.cap.step == 3 }
        XCTAssertEqual(capture.uploads, 3, "只重新上传识别失败的图片")
        XCTAssertEqual(capture.confirmed.count, 2)
        XCTAssertEqual(s.cap.saved.count, 2)
        XCTAssertEqual(s.captureHistory.first?.status, .completed)
        XCTAssertEqual(s.captureHistory.first?.savedIDs.count, 2)
    }

    func testHistoryRetriesOnlyFailedConfirmation() async throws {
        let (s, capture, _) = makeStore()
        let folder = try makeImageFolder(count: 2)
        defer { try? FileManager.default.removeItem(at: folder) }
        capture.confirmFailures = 1
        capture.allSingleQuestion = true

        s.liveStartCapture(.folder)
        s.liveCaptureFolder(folder)
        try await wait { !s.cap.batchRunning && s.cap.batchItems.count == 2 }
        s.liveImportBatch()
        try await wait { !s.cap.batchImporting && s.cap.saved.count == 1 }
        let history = try XCTUnwrap(s.captureHistory.first)
        XCTAssertEqual(history.status, .partial)
        XCTAssertEqual(history.failedCount, 1)

        s.retryCaptureHistory(history.id)
        try await wait { s.cap.step == 3 }
        XCTAssertEqual(capture.uploads, 2, "确认失败不需要重新上传或识别")
        XCTAssertEqual(capture.confirmed.count, 2)
        XCTAssertEqual(s.captureHistory.first?.status, .completed)
        XCTAssertEqual(s.captureHistory.first?.failedCount, 0)
    }

    func testPhotoHistoryRetriesRecognitionAndThenSaves() async throws {
        let (s, capture, _) = makeStore()
        capture.uploadFailures = 1
        s.liveCapture(photo: try pngData(), name: "失败照片")
        try await wait { s.captureHistory.first?.status == .failed }

        let history = try XCTUnwrap(s.captureHistory.first)
        s.retryCaptureHistory(history.id)
        try await wait { s.captureHistory.first?.status == .awaitingImport }
        s.cap.form.stem = "重试后的题干"
        s.cap.form.answer = "答案"
        XCTAssertTrue(s.saveCapture())
        try await wait { s.cap.step == 3 }
        XCTAssertEqual(capture.confirmed.count, 1)
        XCTAssertEqual(s.captureHistory.first?.status, .completed)
        XCTAssertEqual(s.captureHistory.first?.savedIDs, s.cap.saved)
    }

    func testBatchPauseResumeAndCancel() async throws {
        let (s, capture, mistakes) = makeStore()
        let folder = try makeImageFolder(count: 2)
        defer { try? FileManager.default.removeItem(at: folder) }
        capture.recognitionDelay = 2_000_000_000
        s.liveStartCapture(.folder)
        s.liveCaptureFolder(folder)
        try await wait { capture.uploads == 1 && s.cap.batchItems.first?.remoteID != nil }

        s.toggleBatchPause()
        XCTAssertTrue(s.cap.batchPaused)
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertEqual(capture.uploads, 1, "暂停时不应上传下一张")

        s.toggleBatchPause()
        XCTAssertFalse(s.cap.batchPaused)
        try await wait { !s.cap.batchRunning && s.cap.batchItems.count == 2 }
        XCTAssertEqual(capture.uploads, 2, "继续后应完成剩余图片")

        capture.recognitionDelay = 5_000_000_000
        s.liveCaptureFolder(folder)
        try await wait { capture.uploads == 3 && s.cap.batchItems.first?.remoteID != nil }
        s.toggleBatchPause()
        let deletedBefore = mistakes.deleted.count
        s.resetCapture()
        try await wait { mistakes.deleted.count > deletedBefore }
        XCTAssertEqual(s.cap.step, 1)
        XCTAssertTrue(s.cap.batchItems.isEmpty)
        XCTAssertFalse(s.cap.batchRunning)
        XCTAssertFalse(s.cap.batchPaused)
    }

    func testFolderCaptureDoesNotResetOnDisappear() {
        XCTAssertFalse(ExercitareCapturePage.shouldResetCapture(ExercitareCapture(step: 2, mode: .folder)))
        XCTAssertTrue(ExercitareCapturePage.shouldResetCapture(ExercitareCapture(step: 2, mode: .photo)))
        XCTAssertFalse(ExercitareCapturePage.shouldResetCapture(ExercitareCapture(step: 1, mode: .folder)))
    }

    func testBatchCleanupOnlyIncludesUnconfirmedCandidates() {
        let s = ExercitareStore()
        let ids = (0..<7).map { _ in UUID() }
        let statuses: [ExercitareBatchCaptureItem.Status] = [.waiting, .recognizing, .ready, .excluded, .failed, .saving, .saved]
        s.cap.batchItems = statuses.enumerated().map { index, status in
            var item = ExercitareBatchCaptureItem(name: "\(index).png", url: URL(fileURLWithPath: "/tmp/\(index).png"))
            item.remoteID = ids[index]
            item.status = status
            return item
        }
        XCTAssertEqual(Set(s.batchRemoteIDsForCleanup()), Set(ids.prefix(3)))
    }

    func testMistakeMarksCodingRoundTrip() throws {
        let content = MistakeContent(
            stemText: "题干",
            mistakeMarks: ["circle", "red_pen"],
            questionCount: 2,
            questions: [MistakeContent(stemText: "第一题", mistakeMarks: ["circle"], questionCount: 1, llmIncorrect: true, incorrectReason: "验算不符")]
        )
        let data = try JSONEncoder().encode(content)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("mistake_marks"))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("question_count"))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("questions"))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("llm_incorrect"))
        XCTAssertEqual(try JSONDecoder().decode(MistakeContent.self, from: data), content)
    }
}
