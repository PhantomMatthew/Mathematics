import Foundation
import ExercitareClientCore

private enum ExercitareBatchCaptureError: LocalizedError {
    case unreadableImage
    case recognitionFailed
    case recognitionTimeout

    var errorDescription: String? {
        switch self {
        case .unreadableImage: "不是可识别的图片"
        case .recognitionFailed: "OCR 识别失败"
        case .recognitionTimeout: "识别超时，可稍后改用单张录入重试"
        }
    }
}

enum ExercitareBatchFolder {
    static let supportedExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp", "bmp", "gif"]

    static func imageURLs(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        return enumerator.compactMap { $0 as? URL }
            .filter { supportedExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

extension ExercitareStore {
    static func batchMarksMatch(_ detected: Set<ExercitareMistakeMark>, required: Set<ExercitareMistakeMark>, questionCount: Int = 1,
                                llmIncorrect: Bool? = nil, aiJudgeEnabled: Bool = false) -> Bool {
        questionCount <= 1 || (aiJudgeEnabled && llmIncorrect == true) || (!required.isEmpty && !detected.isDisjoint(with: required))
    }

    func updateCaptureHistory(_ id: UUID?, _ change: (inout ExercitareCaptureHistoryEntry) -> Void) {
        guard let id, let index = captureHistory.firstIndex(where: { $0.id == id }) else { return }
        change(&captureHistory[index])
    }

    func beginCaptureHistory(mode: ExercitareCapture.Mode, title: String, total: Int) -> UUID {
        let entry = ExercitareCaptureHistoryEntry(mode: mode, title: title, total: total)
        captureHistory.insert(entry, at: 0)
        return entry.id
    }

    private func syncBatchCaptureHistory() {
        guard let id = cap.historyID else { return }
        let items = cap.batchItems
        let saved = cap.saved
        let running = cap.batchRunning || cap.batchImporting
        updateCaptureHistory(id) { entry in
            entry.items = items
            entry.savedIDs = saved
            entry.total = items.count
            entry.markFilter = cap.markFilter
            entry.aiJudgeEnabled = cap.aiJudgeEnabled
            entry.failure = items.compactMap(\.failure).first
            let failed = items.contains { $0.status == .failed || $0.failure != nil }
            let pending = items.contains {
                switch $0.status {
                case .waiting, .recognizing, .ready, .saving: true
                case .excluded, .failed, .saved: false
                }
            }
            if running {
                entry.status = .processing
            } else if failed {
                entry.status = saved.isEmpty ? .failed : .partial
            } else if pending {
                entry.status = saved.isEmpty ? .awaitingImport : .partial
            } else {
                entry.status = .completed
            }
        }
    }

    func ensureSingleCaptureHistory() -> UUID {
        if let id = cap.historyID, captureHistory.contains(where: { $0.id == id }) { return id }
        let title = cap.form.source.isEmpty ? (cap.mode == .manual ? "手动录入" : "拍照录入") : cap.form.source
        let id = beginCaptureHistory(mode: cap.mode, title: title, total: 1)
        cap.historyID = id
        updateCaptureHistory(id) { entry in
            entry.form = cap.form
            entry.image = cap.image
            entry.remoteID = cap.remoteID
        }
        return id
    }

    func syncLiveCaptureHistory(_ status: ExercitareCaptureHistoryEntry.Status, failure: String? = nil) {
        let id = ensureSingleCaptureHistory()
        let saved = cap.saved
        updateCaptureHistory(id) { entry in
            entry.status = status
            entry.failure = failure
            entry.form = cap.form
            entry.image = cap.image
            entry.remoteID = cap.remoteID
            if !saved.isEmpty { entry.savedIDs = saved }
        }
    }

    func markCaptureHistoryCancelled() {
        guard cap.step == 2, cap.historyID != nil else { return }
        if cap.mode == .folder {
            updateCaptureHistory(cap.historyID) { $0.status = .cancelled }
        } else {
            syncLiveCaptureHistory(.cancelled)
        }
    }

    func retryCaptureHistory(_ id: UUID) {
        guard let env, let entry = captureHistory.first(where: { $0.id == id }), entry.canRetry else { return }
        captureTask?.cancel()
        var restored = ExercitareCapture()
        restored.step = 2
        restored.mode = entry.mode
        restored.progress = 100
        restored.form = entry.form
        restored.saved = entry.savedIDs
        restored.image = entry.image
        restored.remoteID = entry.remoteID
        restored.failure = nil
        restored.historyID = entry.id
        if entry.mode == .folder {
            restored.folderName = entry.title
            restored.markFilter = entry.markFilter
            restored.aiJudgeEnabled = entry.aiJudgeEnabled
            restored.batchItems = entry.items.map { item in
                var item = item
                switch item.status {
                case .recognizing:
                    item.status = .waiting
                case .saving:
                    item.status = .ready
                    item.selected = true
                case .ready where item.failure != nil:
                    item.selected = true
                default:
                    break
                }
                return item
            }
            cap = restored
            liveRetryBatchItems()
            return
        }
        cap = restored
        if entry.status == .awaitingImport { return }
        if !restored.form.stem.trimmingCharacters(in: .whitespaces).isEmpty,
           !restored.form.answer.trimmingCharacters(in: .whitespaces).isEmpty {
            liveSaveCapture()
            return
        }
        guard let data = entry.photoData else {
            toast("原图片已不可用，请重新选择")
            return
        }
        let oldRemote = entry.remoteID.flatMap(UUID.init)
        captureTask = Task {
            if let oldRemote { try? await env.mistakes.delete(id: oldRemote) }
            cap.remoteID = nil
            let image = restored.image ?? ExercitareImage(data: data)
            let uploadData = image.flatMap { Self.jpeg($0, maxEdge: 1800) } ?? data
            await liveRecognize(data: uploadData)
        }
    }

    func toggleBatchMark(_ mark: ExercitareMistakeMark) {
        guard cap.folderName == nil, !cap.batchRunning else { return }
        if cap.markFilter.contains(mark) {
            cap.markFilter.remove(mark)
        } else {
            cap.markFilter.insert(mark)
        }
    }

    func toggleBatchAIJudge() {
        guard cap.folderName == nil, !cap.batchRunning else { return }
        cap.aiJudgeEnabled.toggle()
    }

    func toggleBatchPause() {
        guard cap.batchRunning else { return }
        cap.batchPaused.toggle()
    }

    private func waitForBatchResume() async throws {
        while cap.mode == .folder && cap.batchPaused {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        try Task.checkCancellation()
    }

    func liveChooseCaptureFolder() {
        guard cap.mode == .folder, cap.hasBatchFilter, !cap.batchRunning else { return }
        #if os(macOS)
        guard let folder = ExercitareFiles.pickFolder() else { return }
        liveCaptureFolder(folder)
        #else
        fileRequest = .captureFolder
        #endif
    }

    func liveCaptureFolder(_ folder: URL) {
        guard let env, cap.mode == .folder, cap.hasBatchFilter else { return }
        let urls = ExercitareBatchFolder.imageURLs(in: folder)
        guard !urls.isEmpty else {
            toast("文件夹中没有支持的图片")
            return
        }
        markCaptureHistoryCancelled()
        captureTask?.cancel()
        var current = cap
        current.folderName = folder.lastPathComponent
        current.batchItems = urls.map { ExercitareBatchCaptureItem(name: $0.lastPathComponent, url: $0) }
        current.batchRunning = true
        current.batchPaused = false
        current.batchImporting = false
        current.progress = 0
        current.failure = nil
        current.saved = []
        current.historyID = beginCaptureHistory(mode: .folder, title: folder.lastPathComponent, total: urls.count)
        cap = current
        syncBatchCaptureHistory()

        let scoped = folder.startAccessingSecurityScopedResource()
        captureTask = Task {
            defer {
                if scoped { folder.stopAccessingSecurityScopedResource() }
                if cap.mode == .folder {
                    cap.batchRunning = false
                    cap.batchPaused = false
                    syncBatchCaptureHistory()
                }
            }
            for (index, item) in cap.batchItems.enumerated() {
                guard !Task.isCancelled else { return }
                try? await waitForBatchResume()
                guard !Task.isCancelled else { return }
                await liveRecognizeBatchItem(item.id)
                guard cap.mode == .folder else { return }
                cap.progress = Double(index + 1) / Double(urls.count) * 100
            }
            guard !Task.isCancelled else { return }
            try? await waitForBatchResume()
            guard !Task.isCancelled else { return }
            await env.sync.syncNow()
            await reloadLive()
            let ready = cap.batchItems.filter { $0.status == .ready }.count
            let excluded = cap.batchItems.filter { $0.status == .excluded }.count
            let failed = cap.batchItems.filter { $0.status == .failed }.count
            toast("扫描完成：\(ready) 道可导入，排除 \(excluded) 项，失败 \(failed) 张")
        }
    }

    private func updateBatchItem(_ id: UUID, _ change: (inout ExercitareBatchCaptureItem) -> Void) {
        guard cap.mode == .folder, let index = cap.batchItems.firstIndex(where: { $0.id == id }) else { return }
        change(&cap.batchItems[index])
        syncBatchCaptureHistory()
    }

    private func liveRecognizeBatchItem(_ id: UUID) async {
        guard let env, let item = cap.batchItems.first(where: { $0.id == id }) else { return }
        updateBatchItem(id) {
            $0.status = .recognizing
            $0.failure = nil
            $0.remoteID = nil
            $0.content = nil
            $0.kpIDs = []
            $0.marks = []
        }
        do {
            let url = item.url
            let data = try await Task.detached(priority: .utility) { try Data(contentsOf: url) }.value
            guard let image = ExercitareImage(data: data) else { throw ExercitareBatchCaptureError.unreadableImage }
            if let thumbnail = Self.jpeg(image, maxEdge: 480), let preview = ExercitareImage(data: thumbnail) {
                updateBatchItem(id) { $0.image = preview }
            }
            let key = try await env.capture.uploadImage(
                data: Self.jpeg(image, maxEdge: 1800) ?? data,
                fileExt: "jpg",
                contentType: "image/jpeg"
            )
            try await waitForBatchResume()
            let mistake = try await env.capture.createLocalMistake(subjectID: 1, difficulty: 3, objectKey: key)
            updateBatchItem(id) { $0.remoteID = mistake.id }
            let latest = try await waitForBatchOCR(mistake.id)
            if let questions = latest.content.questions, questions.count > 1 {
                await splitBatchItem(id, parent: latest, questions: questions)
                return
            }
            let marks = Set((latest.content.mistakeMarks ?? []).compactMap(ExercitareMistakeMark.init(rawValue:)))
            let matched = Self.batchMarksMatch(
                marks,
                required: cap.markFilter,
                questionCount: latest.content.questionCount ?? 1,
                llmIncorrect: latest.content.llmIncorrect,
                aiJudgeEnabled: cap.aiJudgeEnabled
            )
            updateBatchItem(id) {
                $0.content = latest.content
                $0.kpIDs = latest.kpIDs ?? []
                $0.marks = marks
                $0.status = matched ? .ready : .excluded
                $0.selected = matched
            }
            if !matched {
                try await env.mistakes.delete(id: mistake.id)
            }
        } catch {
            guard !Task.isCancelled else { return }
            let remoteID = cap.batchItems.first(where: { $0.id == id })?.remoteID
            updateBatchItem(id) {
                $0.status = .failed
                $0.selected = false
                $0.failure = error.localizedDescription
            }
            if let remoteID {
                try? await env.mistakes.delete(id: remoteID)
            }
        }
    }

    private func splitBatchItem(_ id: UUID, parent: Mistake, questions: [MistakeContent]) async {
        guard let env, let index = cap.batchItems.firstIndex(where: { $0.id == id }) else { return }
        let source = cap.batchItems[index]
        let children = questions.enumerated().map { offset, question -> ExercitareBatchCaptureItem in
            var content = question
            content.images = parent.content.images
            content.questionCount = 1
            content.questions = nil
            let marks = Set((question.mistakeMarks ?? []).compactMap(ExercitareMistakeMark.init(rawValue:)))
            let matched = Self.batchMarksMatch(
                marks,
                required: cap.markFilter,
                questionCount: 2,
                llmIncorrect: question.llmIncorrect,
                aiJudgeEnabled: cap.aiJudgeEnabled
            )
            var child = ExercitareBatchCaptureItem(groupID: source.groupID, name: source.name, url: source.url)
            child.image = source.image
            child.content = content
            child.kpIDs = parent.kpIDs ?? []
            child.marks = marks
            child.status = matched ? .ready : .excluded
            child.selected = matched
            child.questionNumber = offset + 1
            child.splitCandidate = true
            return child
        }
        cap.batchItems.replaceSubrange(index...index, with: children)
        syncBatchCaptureHistory()
        try? await env.mistakes.delete(id: parent.id)
    }

    private func waitForBatchOCR(_ id: UUID) async throws -> Mistake {
        guard let env else { throw ExercitareBatchCaptureError.recognitionFailed }
        let started = Date()
        while Date().timeIntervalSince(started) < 300 {
            try await waitForBatchResume()
            await env.sync.syncNow()
            if let latest = try await env.capture.mistake(id: id) {
                switch latest.ocrStatus {
                case .done: return latest
                case .failed: throw ExercitareBatchCaptureError.recognitionFailed
                default: break
                }
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        throw ExercitareBatchCaptureError.recognitionTimeout
    }

    private func liveRetryBatchItems() {
        guard cap.mode == .folder, !cap.batchRunning, !cap.batchImporting else { return }
        let ids = cap.batchItems.filter { item in
            switch item.status {
            case .waiting, .recognizing, .failed: true
            case .ready, .excluded, .saving, .saved: false
            }
        }.map(\.id)
        let needsRecognition = !ids.isEmpty
        let needsConfirmation = cap.batchItems.contains { $0.status == .ready && $0.selected }
        guard needsRecognition || needsConfirmation else {
            toast("没有需要重新导入的项目")
            return
        }
        if !needsRecognition {
            liveImportBatch()
            return
        }
        cap.batchRunning = true
        syncBatchCaptureHistory()
        captureTask = Task {
            for id in ids {
                guard !Task.isCancelled, cap.mode == .folder else { return }
                await liveRecognizeBatchItem(id)
                if let item = cap.batchItems.first(where: { $0.id == id }), item.status == .ready {
                    updateBatchItem(id) { $0.selected = true }
                }
            }
            guard !Task.isCancelled, cap.mode == .folder else { return }
            cap.batchRunning = false
            syncBatchCaptureHistory()
            if cap.batchItems.contains(where: { $0.status == .ready && $0.selected }) {
                liveImportBatch()
            } else {
                toast("重新识别仍未成功，可稍后再次重试")
            }
        }
    }

    func toggleBatchItemSelection(_ id: UUID) {
        guard !cap.batchRunning, !cap.batchImporting else { return }
        updateBatchItem(id) { item in
            if item.status == .ready { item.selected.toggle() }
        }
    }

    func liveImportBatch() {
        guard let env, cap.mode == .folder, !cap.batchRunning, !cap.batchImporting else { return }
        let ids = cap.batchItems.filter { $0.status == .ready && $0.selected }.map(\.id)
        guard !ids.isEmpty else { return }
        cap.batchImporting = true
        syncBatchCaptureHistory()
        captureTask = Task {
            var failures = 0
            for id in ids {
                guard !Task.isCancelled, cap.mode == .folder else { return }
                guard let item = cap.batchItems.first(where: { $0.id == id }), let content = item.content else { continue }
                updateBatchItem(id) { $0.status = .saving; $0.failure = nil }
                do {
                    let savedID: UUID
                    if item.splitCandidate {
                        let created = try await env.mistakes.create(
                            subjectID: 1,
                            content: content,
                            difficulty: 3,
                            kpIDs: item.kpIDs,
                            tagIDs: []
                        )
                        savedID = created.id
                        updateBatchItem(id) { $0.content = created.content }
                    } else {
                        guard let remoteID = item.remoteID else { throw ExercitareBatchCaptureError.recognitionFailed }
                        let confirmed = try await env.capture.confirmOCR(
                            id: remoteID,
                            content: content,
                            kpIDs: item.kpIDs,
                            accepted: true
                        )
                        savedID = confirmed.id
                        updateBatchItem(id) { $0.content = confirmed.content }
                    }
                    updateBatchItem(id) {
                        $0.status = .saved
                        $0.selected = false
                        $0.remoteID = savedID
                    }
                    cap.saved.append(savedID.uuidString.lowercased())
                    syncBatchCaptureHistory()
                } catch {
                    failures += 1
                    updateBatchItem(id) {
                        $0.status = .ready
                        $0.failure = "导入失败：\(error.localizedDescription)"
                    }
                }
            }
            guard !Task.isCancelled, cap.mode == .folder else { return }
            let unselected = cap.batchItems.filter { $0.status == .ready && !$0.selected }
            for item in unselected {
                if let remoteID = item.remoteID {
                    try? await env.mistakes.delete(id: remoteID)
                }
                updateBatchItem(item.id) { $0.status = .excluded }
            }
            await env.sync.syncNow()
            await reloadLive()
            cap.batchImporting = false
            syncBatchCaptureHistory()
            if failures == 0 {
                let saved = cap.saved
                cap = ExercitareCapture(step: 3, saved: saved)
                toast("已导入 \(saved.count) 道错题")
            } else {
                toast("已导入 \(cap.saved.count) 道，\(failures) 道失败，可重试")
            }
        }
    }

    func batchRemoteIDsForCleanup() -> [UUID] {
        cap.batchItems.compactMap { item -> UUID? in
            guard let remoteID = item.remoteID else { return nil }
            switch item.status {
            case .waiting, .recognizing, .ready: return remoteID
            case .excluded, .failed, .saving, .saved: return nil
            }
        }
    }

    func cleanupBatchRemoteIDs(_ ids: [UUID]) {
        guard let env, !ids.isEmpty else { return }
        Task {
            for id in ids {
                try? await env.mistakes.delete(id: id)
            }
            await env.sync.syncNow()
            await reloadLive()
        }
    }
}
