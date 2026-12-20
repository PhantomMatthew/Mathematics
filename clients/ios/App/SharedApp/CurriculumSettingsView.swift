import ExercitareClientCore
import SwiftUI

/// 设置 → 教材版本：按学科列出教材版本与当前选择（GET/PUT /knowledge/curricula[/selection]）。
/// 不预设任何学科/教材；未选择＝显示全部版本。
@MainActor
final class CurriculumSettingsViewModel: ObservableObject {
    @Published private(set) var overview: CurriculaOverview?
    @Published private(set) var subjects: [Subject] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    @Published var stage: CurriculumStage
    @Published var gradeFilter = 0
    let userGrade: Int?
    private let service: KnowledgeService

    init(service: KnowledgeService, grade: Int? = nil) {
        self.service = service
        stage = .forGrade(grade)
        userGrade = grade.flatMap { (1...12).contains($0) ? $0 : nil }
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let overview = try await service.curricula()
            self.overview = overview
            let known = Set(overview.curricula.map(\.subjectID) + overview.selections.map(\.subjectID))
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
            overview.curricula, subjectID: subjectID, selectedID: overview.selectionBySubject[subjectID],
            stage: stage, grade: gradeFilter)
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
                let grade = try? await env.profile.load().grade
                let model = CurriculumSettingsViewModel(service: env.knowledge, grade: grade)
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
            Picker("学段", selection: $vm.stage) {
                ForEach(CurriculumStage.allCases, id: \.self) { stage in
                    Text(stage.name).tag(stage)
                }
                Picker("适用年级", selection: $vm.gradeFilter) {
                    Text("全年级").tag(0)
                    ForEach(1...12, id: \.self) { grade in
                        Text("\(grade) 年级" + (grade == vm.userGrade ? "（我的年级）" : "")).tag(grade)
                    }
                }
            }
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
                    if vm.options(for: subject.id).isEmpty {
                        Text("当前筛选暂无版本，可切换学段或选择全年级").foregroundStyle(.secondary)
                    }
                    if vm.selectedID(for: subject.id) > 0 &&
                        !vm.options(for: subject.id).contains(where: { $0.id == vm.selectedID(for: subject.id) }) {
                        Text("已选版本不在当前目录，选择仍保留；可切换版本或选择全部版本。")
                    }
                    ForEach(vm.options(for: subject.id)) { curriculum in
                        row(subjectID: subject.id, curriculumID: curriculum.id,
                            title: curriculum.name + (curriculum.deprecated ? "（已停用）" : ""),
                            subtitle: [curriculum.subtitle, vm.stage.matches(curriculum) ? nil : "已选 · 不在当前学段",
                                       curriculum.includesGrade(vm.gradeFilter) ? nil : "已选 · 不在当前年级"]
                                .compactMap { $0 }.joined(separator: " · "))
                    }
                }
            }
            if let overview = vm.overview, overview.curricula.isEmpty, vm.errorMessage == nil {
                Text("暂无可选教材版本").foregroundStyle(.secondary)
            }
            Section {
                Text("学段与年级仅筛选目录，不改变已选版本或已有错题关联；选择“全年级”可跨年级浏览。草案概念节点可试用，未审核的关系边不用于权威诊断，框架不代表已发布教材。知识树在所选版本无内容时显示全部。体育、艺术、劳动、技术等实践类学科的文字练习仅用于知识理解与反思，不自动评定体能、艺术表现或操作技能。")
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
