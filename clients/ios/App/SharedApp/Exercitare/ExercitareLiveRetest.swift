import Foundation
import ExercitareClientCore

extension ExercitareStore {
    var retestFilters: ExportFilters {
        var filters = ExportFilters()
        switch retestScope {
        case .all, .due:
            break
        case .unmastered:
            filters.mastery = [Mastery.unmastered.rawValue]
        case .kp:
            filters.kpIDs = ExercitareMap.kpNumber(retestKP).map { [$0] }
        }
        return filters
    }

    var retestCandidates: [ExercitareMistake] {
        mistakes.filter { mistake in
            switch retestScope {
            case .all: true
            case .unmastered: mistake.status == .u
            case .due: mistake.due
            case .kp: mistake.kp == retestKP
            }
        }
    }

    var retestSelection: [ExercitareMistake] {
        var selected = retestCandidates
        if retestShuffle { selected.shuffle() }
        return Array(selected.prefix(retestCount))
    }

    func createRetestPaper() {
        guard !retestBusy else { return }
        retestCount = min(500, max(1, retestCount))
        if !isLive {
            exportScope = retestScope
            exportKP = retestKP
            exportAnswers = false
            exportBlank = true
            closeModal()
            ExercitarePrinter.print(self, mistakes: retestSelection)
            return
        }
        guard let env else { return }
        retestBusy = true
        retestError = nil
        retestPreview = nil
        retestJob = nil
        Task {
            do {
                let result = try await env.export.create(
                    type: .retestPaper,
                    filters: retestFilters,
                    includeAnswers: false,
                    shuffle: retestShuffle,
                    questionLimit: retestCount
                )
                retestJob = ExportJob(id: result.exportID, type: .retestPaper, status: result.status)
                for _ in 0..<120 {
                    try Task.checkCancellation()
                    let job = try await env.export.job(id: result.exportID)
                    retestJob = job
                    if job.status?.isTerminal ?? true { break }
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                }
                if retestJob?.status == .failed {
                    retestError = "整卷渲染失败，请重试"
                } else if retestJob?.status != .done {
                    retestError = "整卷仍在渲染，可稍后打开导出记录重试"
                }
            } catch {
                retestError = "创建整卷失败：\(error.localizedDescription)"
            }
            retestBusy = false
        }
    }

    func openRetestPreview() {
        guard retestJob?.status == .done else { return }
        retestPreview = retestJob
    }
}
