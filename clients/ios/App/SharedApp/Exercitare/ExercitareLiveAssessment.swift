import ExercitareClientCore
import SwiftUI

extension ExercitareStore {
    private func assessmentPath(_ suffix: String = "") -> String {
        "/learning/assessments/\(assess.remoteID ?? "")\(suffix)"
    }

    func applyLiveAssessment(_ value: JSONValue) {
        assess.remoteID = value.familyText("id")
        let transcript = value["transcript"]?.stringValue ?? value["original_transcript"]?.stringValue ?? ""
        if !transcript.isEmpty || assess.text.isEmpty {
            assess.text = transcript
        }
        assess.confirmed = value["transcript_confirmed"] == .bool(true)
        let rubricRows = value["rubric"]?.familyRows ?? []
        if !rubricRows.isEmpty {
            assess.rubric = rubricRows.map { row in
                ExercitareRubricItem(
                    id: UUID(uuidString: row.familyText("id")) ?? UUID(),
                    criterion: row.familyText("criterion"),
                    max: Int(row["max_points"]?.doubleValue?.rounded() ?? 0)
                )
            }
        }
        if let grade = value["grade"], grade != .null {
            let steps = grade["steps"]?.familyRows ?? []
            assess.result = steps.map { step in
                ExercitareAssessStep(
                    points: step["points"]?.doubleValue.map { Int($0.rounded()) },
                    evidence: step.familyText("evidence"),
                    feedback: step.familyText("feedback")
                )
            }
            assess.review = assess.result?.map { $0.points ?? 0 } ?? []
            if assess.step < 3 { assess.step = 3 }
        }
        if let decision = value["final_decision"], decision != .null {
            assess.saved = true
            assess.step = 4
            assess.decision = decision.familyText("decision")
            assess.note = decision.familyText("note")
            let manual = decision["steps"]?.familyRows ?? []
            if !manual.isEmpty {
                assess.review = manual.map { Int($0["points"]?.doubleValue?.rounded() ?? 0) }
                if assess.result?.count == manual.count {
                    for index in assess.result!.indices {
                        assess.result![index].evidence = manual[index].familyText("evidence")
                    }
                }
            }
        }
    }

    func liveStartAssessment(_ mistakeID: String) {
        assess = ExercitareAssessState(step: 1, mistakeID: mistakeID)
        let assessmentID = UUID().uuidString.lowercased()
        assess.busy = true
        Task {
            defer { assess.busy = false }
            do {
                let source = try assistedSource(ExercitareLink(kind: .mistake, id: mistakeID))
                let value = try await learningRequest("/learning/assessments", "POST", [
                    "id": .string(assessmentID),
                    "source": source,
                    "mode": .string("handwritten"),
                ])
                applyLiveAssessment(value)
            } catch {
                assess.remoteID = nil
                learningToast("创建评估失败", error)
            }
        }
    }

    private func ensureAssessment() async throws {
        if assess.remoteID != nil { return }
        assess.remoteID = UUID().uuidString.lowercased()
        let source = try assistedSource(ExercitareLink(kind: .mistake, id: assess.mistakeID))
        let value = try await learningRequest("/learning/assessments", "POST", [
            "id": .string(assess.remoteID!),
            "source": source,
            "mode": .string("handwritten"),
        ])
        applyLiveAssessment(value)
    }

    private func confirmAssessmentTranscript() async throws {
        guard assess.confirmed, !assess.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExercitareLearningFailure.message("请先核对解题过程文字")
        }
        let value = try await learningRequest(assessmentPath("/transcription"), "POST", [
            "text": .string(assess.text),
            "confirmed": .bool(true),
        ])
        applyLiveAssessment(value)
    }

    func liveAssessGo(_ next: Int) {
        if next == 4 {
            guard assess.result != nil else { return }
            assess.step = 4
            return
        }
        if next == 1 || next == 3 {
            assess.step = next
            return
        }
        guard next == 2, !assess.busy else { return }
        assess.busy = true
        Task {
            defer { assess.busy = false }
            do {
                try await ensureAssessment()
                try await confirmAssessmentTranscript()
                assess.step = 2
            } catch {
                if !(error is CancellationError) { liveError = String(describing: error) }
                learningToast("提交评估文字失败", error)
            }
        }
    }

    func liveAssessRun() {
        guard !assess.busy, !assess.rubric.isEmpty else {
            toast("请至少添加一步评分标准")
            return
        }
        assess.busy = true
        Task {
            defer { assess.busy = false }
            do {
                try await ensureAssessment()
                try await confirmAssessmentTranscript()
                let steps = assess.rubric.map { item in
                    JSONValue.object([
                        "id": .string(item.id.uuidString.lowercased()),
                        "criterion": .string(item.criterion),
                        "max_points": .number(Double(item.max)),
                    ])
                }
                _ = try await learningRequest(assessmentPath("/rubric"), "POST", [
                    "steps": .array(steps),
                    "declaration": .string("user_declared"),
                ])
                assessmentPreview = try await learningRequest(assessmentPath("/preview"), "POST", [:])
                modal = .assessmentPreview
            } catch {
                learningToast("生成评分预览失败", error)
            }
        }
    }

    func confirmAssessmentPreview() {
        guard let token = assessmentPreview?["preview_token"], !assess.busy else { return }
        assess.busy = true
        Task {
            defer { assess.busy = false }
            do {
                let value = try await learningRequest(assessmentPath("/grade"), "POST", [
                    "request_id": .string(stableLearningRequestID("assessment:\(token.pretty)")),
                    "preview_token": token,
                    "external_consent": .bool(true),
                ])
                applyLiveAssessment(value)
                assessmentPreview = nil
                assess.step = 3
            } catch {
                learningToast("评分失败", error)
            }
        }
    }

    func liveAssessSave() {
        guard let result = assess.result, result.allSatisfy({ !$0.evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            toast("请为每一步填写证据或不支持说明")
            return
        }
        assess.busy = true
        Task {
            defer { assess.busy = false }
            do {
                let steps = assess.rubric.enumerated().map { index, item in
                    JSONValue.object([
                        "id": .string(item.id.uuidString.lowercased()),
                        "points": .number(Double(assess.review.indices.contains(index) ? assess.review[index] : 0)),
                        "evidence": .string(result[index].evidence),
                    ])
                }
                let value = try await learningRequest(assessmentPath("/finalize"), "POST", [
                    "decision": .string(assess.decision),
                    "note": .string(assess.note),
                    "steps": .array(steps),
                ])
                applyLiveAssessment(value)
                let ai = result.reduce(0) { $0 + ($1.points ?? 0) }
                let mine = assess.review.reduce(0, +)
                update(assess.mistakeID) { mistake in
                    mistake.history.insert(ExercitareHistory(date: "今天", type: "分步评估", result: "AI 暂定 \(ai) 分 · 我的复核 \(mine) / \(assessTotal) 分" + (assess.note.isEmpty ? "" : " · \(assess.note)")), at: 0)
                }
                toast("复核已保存")
            } catch {
                learningToast("保存复核失败", error)
            }
        }
    }
}
