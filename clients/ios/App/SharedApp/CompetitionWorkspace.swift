import ExercitareClientCore
import SwiftUI

@MainActor
final class CompetitionViewModel: ObservableObject {
    @Published var tracks: [CompetitionTrack] = []
    @Published var allowed = false
    @Published var disabledReason = ""
    @Published var tags: [CompetitionTag] = []
    @Published var documents: [ContentDocument] = []
    @Published var canReview = false
    @Published var canManageReviewers = false
    @Published var kind = "problem"
    @Published var scope = "published"
    @Published var subjectID = 0
    @Published var trackID = 0
    @Published var selected: Set<String> = []
    @Published var trees: [Int: CompetitionTree] = [:]
    @Published var loading = false
    @Published var errorMessage: String?

    let client: CompetitionClient
    init(service: any NotebookService) { client = CompetitionClient(service: service) }

    func load() async {
        loading = true
        defer { loading = false }
        do {
            let page = try await client.tracks()
            tracks = page.tracks
            allowed = page.allowed
            disabledReason = page.reason
            if allowed {
                tags = try await client.tags(subjectID: subjectID)
                try await loadContent()
            } else {
                documents = []
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadContent() async throws {
        let page = try await client.content(kind: kind, scope: scope, subjectID: subjectID, trackID: trackID)
        documents = page.items
        canReview = page.canReview
        canManageReviewers = page.canManageReviewers
        selected = []
    }

    func reloadContent() { Task { await load() } }

    func join(_ track: CompetitionTrack, _ joined: Bool) async {
        do {
            try await client.setEnrollment(trackID: track.id, joined: joined)
            if let index = tracks.firstIndex(where: { $0.id == track.id }) { tracks[index].joined = joined }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadTree(_ track: CompetitionTrack) async {
        guard trees[track.id] == nil else { return }
        do { trees[track.id] = try await client.tree(trackID: track.id) }
        catch { errorMessage = error.localizedDescription }
    }
}

struct CompetitionWorkspace: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: CompetitionViewModel?
    @State private var selectedDocument: ContentDocument?
    @State private var editor: CompetitionEditorRequest?
    @State private var showReviewers = false

    var body: some View {
        NavigationStack {
            Group {
                if let vm {
                    CompetitionContent(vm: vm, selectedDocument: $selectedDocument, editor: $editor, showReviewers: $showReviewers)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("K12 竞赛")
        }
        .task {
            guard vm == nil, let notebook = env.notebook else { return }
            let model = CompetitionViewModel(service: notebook)
            vm = model
            await model.load()
        }
        .sheet(item: $selectedDocument) { document in
            if let vm {
                CompetitionDocumentView(vm: vm, document: document)
            }
        }
        .sheet(item: $editor) { request in
            if let vm {
                CompetitionEditorView(vm: vm, request: request)
            }
        }
        .sheet(isPresented: $showReviewers) {
            if let vm { CompetitionReviewerAdminView(vm: vm) }
        }
    }
}

private struct CompetitionContent: View {
    @ObservedObject var vm: CompetitionViewModel
    @Binding var selectedDocument: ContentDocument?
    @Binding var editor: CompetitionEditorRequest?
    @Binding var showReviewers: Bool
    @EnvironmentObject private var env: AppEnvironment
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            if !vm.allowed && !vm.loading {
                Text(vm.disabledReason == "COMPETITION_STAGE_DISABLED" ? "当前学段未开放竞赛功能" : "部署方尚未开放竞赛功能")
                    .foregroundStyle(.secondary).padding()
            }
            if let error = vm.errorMessage {
                Text(error).foregroundStyle(.red).padding(.horizontal)
                Button("重试") { Task { await vm.load() } }
            }
            if vm.loading { ProgressView().padding(.vertical, 4) }
            TabView(selection: $tab) {
                bankPage.tag(0).tabItem { Label("题库", systemImage: "books.vertical") }
                tracksPage.tag(1).tabItem { Label("轨道", systemImage: "point.3.connected.trianglepath.dotted") }
                governancePage.tag(2).tabItem { Label("投稿审核", systemImage: "checkmark.shield") }
            }
        }
    }

    private var filters: some View {
        Form {
            Picker("内容类型", selection: $vm.kind) {
                Text("题目").tag("problem")
                Text("试卷").tag("paper")
            }
            .pickerStyle(.segmented)
            Picker("学科", selection: $vm.subjectID) {
                Text("全部学科").tag(0)
                ForEach(vm.tracks) { track in Text(track.name).tag(track.subjectID) }
            }
            Picker("轨道", selection: $vm.trackID) {
                Text("全部轨道").tag(0)
                ForEach(vm.tracks.filter { vm.subjectID == 0 || $0.subjectID == vm.subjectID }) { track in
                    Text(track.name).tag(track.id)
                }
            }
        }
        .frame(height: 210)
        .onChange(of: vm.kind) { _ in vm.reloadContent() }
        .onChange(of: vm.subjectID) { _ in vm.trackID = 0; vm.reloadContent() }
        .onChange(of: vm.trackID) { _ in vm.reloadContent() }
    }

    private var bankPage: some View {
        VStack(spacing: 0) {
            filters
            contentList(published: true)
            if !vm.selected.isEmpty {
                Button("用选中的 \(vm.selected.count) 道题开始练习") {
                    Task { await startSelected() }
                }
                .buttonStyle(.borderedProminent).padding()
                .disabled(vm.selected.count > 30)
            }
        }
    }

    private var governancePage: some View {
        VStack(spacing: 0) {
            Form {
                Picker("范围", selection: $vm.scope) {
                    Text("我的投稿").tag("mine")
                    Text("待我审核").tag("review")
                }
                .pickerStyle(.segmented)
                .onChange(of: vm.scope) { _ in vm.reloadContent() }
                Button("题目投稿") { editor = CompetitionEditorRequest(kind: "problem", tracks: vm.tracks, tags: vm.tags) }
                Button("组卷投稿") { editor = CompetitionEditorRequest(kind: "paper", tracks: vm.tracks, tags: vm.tags) }
                if vm.canManageReviewers {
                    Button("审核资格登记") { showReviewers = true }
                }
            }
            .frame(height: vm.canManageReviewers ? 250 : 200)
            contentList(published: false)
        }
    }

    private func contentList(published: Bool) -> some View {
        List {
            if vm.documents.isEmpty {
                Text(published ? "当前筛选下暂无已发布内容" : "暂无内容；审核队列仅显示授权范围内项目")
                    .foregroundStyle(.secondary)
            }
            ForEach(vm.documents) { document in
                HStack {
                    if published && document.kind == "problem" {
                        Image(systemName: vm.selected.contains(document.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(.blue)
                            .onTapGesture {
                                if vm.selected.contains(document.id) { vm.selected.remove(document.id) }
                                else { vm.selected.insert(document.id) }
                            }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(document.title)
                        Text("修订 \(document.revision) · \(document.status)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { selectedDocument = document }
            }
        }
    }

    private var tracksPage: some View {
        List {
            Text("轨道框架可能仍是草稿；加入不代表题目已获授权或内容已审核。")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(vm.tracks) { track in
                DisclosureGroup {
                    if let tree = vm.trees[track.id] {
                        ForEach(tree.nodes) { node in
                            VStack(alignment: .leading) {
                                Text(node.name).padding(.leading, CGFloat(node.level * 8))
                                if !node.summary.isEmpty {
                                    Text(node.summary).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        ProgressView()
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(track.name)
                            Text(track.reviewStatus).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { track.joined }, set: { value in Task { await vm.join(track, value) } }))
                            .labelsHidden()
                    }
                }
                .task { await vm.loadTree(track) }
            }
        }
    }

    private func startSelected() async {
        do {
            let documents = vm.documents.filter { vm.selected.contains($0.id) }
            let id = try await vm.client.createPractice(problems: documents, requestID: UUID())
            env.openPractice(setID: id)
        } catch {
            vm.errorMessage = error.localizedDescription
        }
    }
}

private struct CompetitionDocumentView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: CompetitionViewModel
    @State var document: ContentDocument
    @State private var acting = false
    @State private var errorMessage: String?
    @State private var showAssignment = false
    @State private var editor: CompetitionEditorRequest?

    var body: some View {
        NavigationStack {
            List {
                if acting { ProgressView() }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                Section(document.title) {
                    Text("修订 \(document.revision) · \(document.status) · \(document.origin)")
                    if !document.reviewNote.isEmpty { Text("审核意见：\(document.reviewNote)") }
                }
                if let problem = document.problem {
                    Section("题干") {
                        Text(problem.stem)
                        if !problem.stemLatex.isEmpty { Text(problem.stemLatex).textSelection(.enabled) }
                        ForEach(Array(problem.codeBlocks.enumerated()), id: \.offset) { _, block in
                            Text(block["source"]?.stringValue ?? "")
                                .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        }
                        ForEach(problem.parts) { part in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(part.label) · \(part.maxScore, format: .number) 分 · \(part.answerType)").bold()
                                Text(part.prompt)
                                if !part.options.isEmpty { Text("选项：\(part.options.joined(separator: " / "))") }
                                if !part.answer.isEmpty { Text("参考答案：\(part.answer)") }
                                if !part.solution.isEmpty { Text("解析：\(part.solution)") }
                            }
                        }
                        Button("展开答案与解析") {
                            Task { await reload(reveal: true) }
                        }
                        Text("来源：\(problem.provenance["source_title"]?.displayText ?? "未填写")")
                        Text("许可：\(problem.rights["license"]?.displayText ?? "未填写")")
                    }
                }
                if let paper = document.paper {
                    Section("试卷") {
                        Text("\(paper.year) · \(paper.round) · \(paper.durationMinutes) 分钟")
                        if !paper.instructions.isEmpty { Text(paper.instructions) }
                        ForEach(paper.sections) { section in
                            Text("\(section.title)：\(section.items.count) 道题")
                        }
                        Text("许可：\(paper.rights["license"]?.displayText ?? "未填写")")
                    }
                }
                Section("操作") {
                    if document.kind == "paper" && vm.scope == "published" {
                        Button("开始整套练习") { Task { await startPaper() } }
                        Button("布置为班级作业") { showAssignment = true }
                    }
                    if document.status == "draft" || document.status == "changes_requested" {
                        Button("编辑新修订") {
                            editor = CompetitionEditorRequest(kind: document.kind, original: document, tracks: vm.tracks, tags: vm.tags)
                        }
                        if vm.scope == "mine" { Button("提交独立审核") { Task { await action("submit") } } }
                    }
                    if vm.scope == "review" && document.status == "in_review" {
                        Button("批准") { Task { await review(approve: true) } }
                        Button("要求修改") { Task { await review(approve: false) } }
                    }
                    if vm.scope == "review" && document.status == "approved" {
                        Button("发布") { Task { await action("publish") } }
                    }
                }
            }
            .navigationTitle(document.title)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task { await reload(reveal: false) }
            .sheet(isPresented: $showAssignment) {
                CompetitionAssignmentSheet(vm: vm, document: document)
            }
            .sheet(item: $editor) { request in
                CompetitionEditorView(vm: vm, request: request)
            }
        }
    }

    private func reload(reveal: Bool) async {
        do { document = try await vm.client.document(id: document.id, kind: document.kind, reveal: reveal) }
        catch { errorMessage = error.localizedDescription }
    }

    private func action(_ name: String, extra: [String: JSONValue] = [:]) async {
        acting = true
        defer { acting = false }
        do {
            document = try await vm.client.action(name, document: document, extra: extra)
            await vm.load()
        } catch { errorMessage = error.localizedDescription }
    }

    private func review(approve: Bool) async {
        var extra: [String: JSONValue] = [
            "decision": .string(approve ? "approve" : "request_changes"),
            "comment": .string(approve ? "已核对内容、答案、来源与权利声明" : "请根据审核意见修改后重新提交"),
        ]
        if approve, let proposed = document.problem?.proposedTags, !proposed.isEmpty {
            extra["tag_resolutions"] = .array(proposed.map {
                .object(["key": .string($0["key"]?.stringValue ?? ""), "decision": .string("accept")])
            })
        }
        await action("review", extra: extra)
    }

    private func startPaper() async {
        do {
            let id = try await vm.client.createPractice(paper: document, requestID: UUID())
            dismiss()
            env.openPractice(setID: id)
        } catch { errorMessage = error.localizedDescription }
    }
}

private struct CompetitionAssignmentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let vm: CompetitionViewModel
    let document: ContentDocument
    @State private var classes: [SchoolClass] = []
    @State private var classID = ""
    @State private var title = ""
    @State private var review = false
    @State private var errorMessage: String?
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        NavigationStack {
            Form {
                TextField("作业标题", text: $title)
                Picker("班级", selection: $classID) {
                    Text("请选择").tag("")
                    ForEach(classes) { Text($0.name).tag($0.id) }
                }
                Toggle("允许教师人工评分（仍需学生分享作答）", isOn: $review)
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                Button("派发") { Task { await assign() } }.disabled(classID.isEmpty || title.isEmpty)
            }
            .navigationTitle("布置题库作业")
            .task {
                title = document.title
                do { classes = try await env.org.listMyClasses().filter(\.isTeacher) }
                catch { errorMessage = error.localizedDescription }
            }
        }
    }

    private func assign() async {
        do {
            try await vm.client.createAssignment(classID: classID, title: title, paper: document, review: review)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}
