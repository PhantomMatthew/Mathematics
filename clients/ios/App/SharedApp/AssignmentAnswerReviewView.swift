import ExercitareClientCore
import SwiftUI

struct AssignmentAnswerReviewView: View {
    let client: CompetitionClient
    let assignmentID: String
    let studentID: String
    let studentName: String
    @State private var result: PracticeResult?
    @State private var scores: [UUID: String] = [:]
    @State private var comments: [UUID: String] = [:]
    @State private var loading = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if loading { ProgressView() }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
                Button("重试") { Task { await load() } }
            }
            if let result {
                Section(result.set.title ?? "成绩单") {
                    Text("总分 \(result.set.score ?? 0, format: .number) / 满分 \(result.maxTotal ?? 0, format: .number)")
                    Text("人工评分优先于自动得分").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(result.items) { item in
                    Section("第 \(item.seq ?? 0) 题 \(item.partLabel ?? "") · 满分 \(item.maxScore ?? 0, format: .number)") {
                        Text(item.problem?.content?.partPromptText ?? item.problem?.content?.stemText ?? "")
                        Text("学生答案：\(item.userAnswer?.isEmpty == false ? item.userAnswer! : "（未作答）")")
                        if let answer = item.problem?.content?.answer, !answer.isEmpty { Text("参考答案：\(answer)") }
                        if let analysis = item.problem?.content?.analysis, !analysis.isEmpty { Text("解析：\(analysis)") }
                        if item.provisional == true { Text("当前为暂定得分") }
                        TextField("得分率（0–100）", text: Binding(
                            get: { scores[item.itemID] ?? "0" },
                            set: { scores[item.itemID] = $0 }
                        ))
                        .keyboardNumberCompat()
                        TextField("教师评语", text: Binding(
                            get: { comments[item.itemID] ?? "" },
                            set: { comments[item.itemID] = $0 }
                        ), axis: .vertical)
                        Button(item.review == nil ? "提交评分" : "更新评分") { Task { await review(item) } }
                            .disabled(item.attemptID == nil || loading)
                    }
                }
            }
        }
        .navigationTitle("\(studentName)的作答")
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let value = try await client.answers(assignmentID: assignmentID, studentID: studentID)
            result = value
            for item in value.items {
                scores[item.itemID] = "\(Int(((item.effectiveScoreRatio ?? 0) * 100).rounded()))"
                comments[item.itemID] = item.review?.comment ?? ""
            }
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    private func review(_ item: PracticeResultItem) async {
        guard let attemptID = item.attemptID, let percent = Double(scores[item.itemID] ?? ""), (0...100).contains(percent) else {
            errorMessage = "得分率须在 0–100 之间"
            return
        }
        loading = true
        defer { loading = false }
        do {
            try await client.reviewAnswer(
                assignmentID: assignmentID, studentID: studentID, attemptID: attemptID,
                ratio: percent / 100, comment: comments[item.itemID] ?? "", version: item.review?.version ?? 0
            )
            await load()
        } catch { errorMessage = error.localizedDescription }
    }
}

private extension View {
    @ViewBuilder func keyboardNumberCompat() -> some View {
        #if os(iOS)
        self.keyboardType(.numberPad)
        #else
        self
        #endif
    }
}
