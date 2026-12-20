import ExercitareClientCore
import SwiftUI

struct MistakeCreateView: View {
    let subjects: [Subject]
    let knowledgePoints: [KnowledgePoint]
    let tags: [Tag]
    let onSave: (Int, MistakeContent, Int, [Int64], [UUID]) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var subjectID: Int?
    @State private var stem = ""
    @State private var stemLatex = ""
    @State private var answer = ""
    @State private var myAnswer = ""
    @State private var analysis = ""
    @State private var difficulty = 3
    @State private var selectedKpIDs: Set<Int64> = []
    @State private var selectedTagIDs: Set<UUID> = []
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var availableKps: [KnowledgePoint] {
        knowledgePoints.filter { $0.subjectID == subjectID }
    }

    private var canSave: Bool {
        subjects.contains { $0.id == subjectID } && !stem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    Picker("学科", selection: $subjectID) {
                        Text("请选择").tag(nil as Int?)
                        ForEach(subjects) { Text($0.name).tag($0.id as Int?) }
                    }
                    .onChange(of: subjectID) { _ in selectedKpIDs = [] }
                    if subjects.isEmpty {
                        Text("暂无学科目录，请先同步知识目录").foregroundStyle(.secondary)
                    }
                    Picker("难度", selection: $difficulty) {
                        ForEach(1...5, id: \.self) { Text("\($0) 级").tag($0) }
                    }
                }
                Section("题干") {
                    TextEditor(text: $stem).frame(minHeight: 100)
                    TextField("题干 LaTeX（可选）", text: $stemLatex)
                }
                Section("正确答案") {
                    TextField("正确答案", text: $answer)
                }
                Section("我的答案（可选）") {
                    TextField("我的错误答案", text: $myAnswer)
                }
                Section("解析（可选）") {
                    TextEditor(text: $analysis).frame(minHeight: 80)
                }
                Section("知识点") {
                    if availableKps.isEmpty {
                        Text(subjectID == nil ? "请先选择学科" : "当前学科暂无知识点")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(availableKps) { point in
                        selectionRow(point.name, selected: selectedKpIDs.contains(point.id)) {
                            if selectedKpIDs.contains(point.id) {
                                selectedKpIDs.remove(point.id)
                            } else {
                                selectedKpIDs.insert(point.id)
                            }
                        }
                    }
                }
                Section("标签") {
                    ForEach(tags) { tag in
                        selectionRow(tag.name, selected: selectedTagIDs.contains(tag.id)) {
                            if selectedTagIDs.contains(tag.id) {
                                selectedTagIDs.remove(tag.id)
                            } else {
                                selectedTagIDs.insert(tag.id)
                            }
                        }
                    }
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
            .navigationTitle("新建错题")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中…" : "保存") { Task { await save() } }
                        .disabled(!canSave)
                }
            }
        }
    }

    private func selectionRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
        }
    }

    private func save() async {
        guard let subjectID, canSave else { return }
        isSaving = true
        errorMessage = nil
        let content = MistakeContent(
            stemText: stem.trimmingCharacters(in: .whitespacesAndNewlines),
            stemLatex: stemLatex.trimmingCharacters(in: .whitespacesAndNewlines),
            answer: answer.trimmingCharacters(in: .whitespacesAndNewlines),
            myAnswer: myAnswer.trimmingCharacters(in: .whitespacesAndNewlines),
            analysis: analysis.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        do {
            try await onSave(subjectID, content, difficulty, selectedKpIDs.sorted(), selectedTagIDs.sorted { $0.uuidString < $1.uuidString })
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            isSaving = false
        }
    }
}

#Preview {
    MistakeCreateView(subjects: [Subject(id: 1, name: "数学")], knowledgePoints: [], tags: []) { _, _, _, _, _ in }
}
