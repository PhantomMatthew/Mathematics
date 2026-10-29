import MistakeClientCore
import SwiftUI

/// 设置 → 教材版本：按学科列出教材版本与当前选择（GET/PUT /knowledge/curricula[/selection]）。
/// 不预设任何学科/教材；未选择＝显示全部版本。
@MainActor
final class CurriculumSettingsViewModel: ObservableObject {
    @Published private(set) var overview: CurriculaOverview?
    @Published private(set) var subjects: [Subject] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    private let service: KnowledgeService

    init(service: KnowledgeService) { self.service = service }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let overview = try await service.curricula()
            self.overview = overview
            let known = Set(overview.curricula.map(\.subjectID))
            let names = (try? await service.forest())?.map(\.subject) ?? []
            subjects = names.filter { known.contains($0.id) }
            let missing = known.subtracting(subjects.map(\.id)).sorted()
            subjects += missing.map { Subject(id: $0, name: "学科 \($0)") }
            errorMessage = nil
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }

    func options(for subjectID: Int) -> [Curriculum] {
        guard let overview else { return [] }
        return CurriculumFilter.selectable(
            overview.curricula, subjectID: subjectID, selectedID: overview.selectionBySubject[subjectID])
    }

    func selectedID(for subjectID: Int) -> Int {
        overview?.selectionBySubject[subjectID] ?? 0
    }

    func select(subjectID: Int, curriculumID: Int) async {
        do {
            try await service.selectCurriculum(subjectID: subjectID, curriculumID: curriculumID)
            await load()
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }
}

struct CurriculumSettingsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: CurriculumSettingsViewModel?

    var body: some View {
        Group {
            if let vm {
                CurriculumSettingsContent(vm: vm)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("教材版本")
        .task {
            if vm == nil {
                let model = CurriculumSettingsViewModel(service: env.knowledge)
                vm = model
                await model.load()
            }
        }
    }
}

private struct CurriculumSettingsContent: View {
    @ObservedObject var vm: CurriculumSettingsViewModel

    var body: some View {
        Form {
            if let message = vm.errorMessage {
                Section {
                    Text(message).foregroundStyle(.red)
                    Button("重试") { Task { await vm.load() } }
                }
            }
            if vm.isLoading && vm.overview == nil {
                ProgressView()
            }
            ForEach(vm.subjects) { subject in
                Section(subject.name) {
                    row(subjectID: subject.id, curriculumID: 0, title: "全部版本", subtitle: "不按教材筛选")
                    ForEach(vm.options(for: subject.id)) { curriculum in
                        row(subjectID: subject.id, curriculumID: curriculum.id,
                            title: curriculum.name + (curriculum.deprecated ? "（已停用）" : ""),
                            subtitle: curriculum.subtitle)
                    }
                }
            }
            if let overview = vm.overview, overview.curricula.isEmpty, vm.errorMessage == nil {
                Text("暂无可选教材版本").foregroundStyle(.secondary)
            }
            Section {
                Text("知识树与选题范围将按所选教材显示；所选教材下没有内容时自动显示全部。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func row(subjectID: Int, curriculumID: Int, title: String, subtitle: String?) -> some View {
        Button {
            Task { await vm.select(subjectID: subjectID, curriculumID: curriculumID) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if vm.selectedID(for: subjectID) == curriculumID {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
        }
    }
}
