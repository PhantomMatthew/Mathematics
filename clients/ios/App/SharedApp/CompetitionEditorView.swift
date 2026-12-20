import ExercitareClientCore
import SwiftUI

struct CompetitionEditorRequest: Identifiable {
    let requestID = UUID()
    let kind: String
    let original: ContentDocument?
    let tracks: [CompetitionTrack]
    let tags: [CompetitionTag]
    var id: UUID { requestID }

    init(kind: String, original: ContentDocument? = nil, tracks: [CompetitionTrack], tags: [CompetitionTag]) {
        self.kind = kind
        self.original = original
        self.tracks = tracks
        self.tags = tags
    }
}

private struct PartInput: Identifiable {
    let id = UUID()
    var label = "(1)"
    var prompt = ""
    var promptLatex = ""
    var answerType = "numeric"
    var options = ""
    var answer = ""
    var solution = ""
    var maxScore = "5"
    var rubric = ""

    init() {}
    init(_ part: ContentProblemPart) {
        label = part.label
        prompt = part.prompt
        promptLatex = part.promptLatex
        answerType = part.answerType
        options = part.options.joined(separator: "\n")
        answer = part.answer
        solution = part.solution
        maxScore = String(part.maxScore)
        rubric = part.rubric.map { "\($0["point"]?.displayText ?? "")|\($0["score"]?.displayText ?? "")" }.joined(separator: "\n")
    }
}

struct CompetitionEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let vm: CompetitionViewModel
    let request: CompetitionEditorRequest
    @State private var title = ""
    @State private var subjectID = 0
    @State private var trackID = 0
    @State private var level = ""
    @State private var stage = "junior"
    @State private var difficulty = 3
    @State private var stem = ""
    @State private var stemLatex = ""
    @State private var code = ""
    @State private var kpIDs = ""
    @State private var year = ""
    @State private var round = ""
    @State private var number = ""
    @State private var sourceTitle = ""
    @State private var sourceURL = ""
    @State private var contestTagID = 0
    @State private var license = "original"
    @State private var rightsHolder = ""
    @State private var evidence = ""
    @State private var proposals = ""
    @State private var changeNote = ""
    @State private var duration = "60"
    @State private var instructions = ""
    @State private var parts: [PartInput] = [PartInput()]
    @State private var selectedTagIDs: Set<Int> = []
    @State private var selectedProblemIDs: Set<String> = []
    @State private var publishedProblems: [ContentDocument] = []
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("保存后仍是草稿，必须由其他具备范围的审核人独立审核。仅录入原创或已获合法授权的内容。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("基本信息") {
                    Picker("学科", selection: $subjectID) {
                        ForEach(uniqueSubjects, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .disabled(request.original != nil)
                    TextField("标题", text: $title)
                    Picker("轨道", selection: $trackID) {
                        Text("不指定").tag(0)
                        ForEach(request.tracks.filter { $0.subjectID == subjectID }) { Text($0.name).tag($0.id) }
                    }
                    Picker("竞赛等级", selection: $level) {
                        Text("不指定").tag("")
                        ForEach(request.tracks.first(where: { $0.id == trackID })?.levels ?? []) {
                            Text($0.name).tag($0.code)
                        }
                    }
                    Picker("学段", selection: $stage) {
                        Text("小学").tag("primary")
                        Text("初中").tag("junior")
                        Text("高中").tag("senior")
                    }
                    Picker("赛事标签", selection: $contestTagID) {
                        Text("请选择").tag(0)
                        ForEach(request.tags.filter { $0.subjectID == subjectID && $0.facet == "contest" }) {
                            Text($0.name).tag($0.id)
                        }
                    }
                    TextField("年份", text: $year).keyboardNumberCompat()
                    TextField("轮次", text: $round)
                }
                if request.kind == "problem" { problemSections } else { paperSections }
                Section("权利声明") {
                    Picker("许可", selection: $license) {
                        Text("原创").tag("original")
                        Text("CC BY").tag("cc_by")
                        Text("CC BY-SA").tag("cc_by_sa")
                        Text("公有领域").tag("public_domain")
                        Text("已获授权").tag("permission")
                        Text("官方授权题库").tag("official_authorized")
                    }
                    TextField("权利人（非原创必填）", text: $rightsHolder)
                    TextField("授权证据说明", text: $evidence, axis: .vertical)
                    TextField("本次修改说明", text: $changeNote)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                Button(saving ? "保存中…" : "保存草稿") { Task { await save() } }.disabled(saving)
            }
            .navigationTitle(request.kind == "problem" ? "题目投稿" : "组卷投稿")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task { populate() }
        }
    }

    private var uniqueSubjects: [(Int, String)] {
        var result: [Int: String] = [:]
        for track in request.tracks { result[track.subjectID] = track.name }
        if let original = request.original { result[original.subjectID] = "学科 \(original.subjectID)" }
        return result.keys.sorted().map { ($0, result[$0]!) }
    }

    @ViewBuilder private var problemSections: some View {
        Section("题干") {
            TextField("题干文字", text: $stem, axis: .vertical)
            TextField("题干 LaTeX（可选）", text: $stemLatex, axis: .vertical)
            TextField("代码文本（信息学笔试可选）", text: $code, axis: .vertical)
            TextField("知识点 ID（逗号分隔）", text: $kpIDs)
            Picker("难度", selection: $difficulty) {
                ForEach(1...5, id: \.self) { Text("\($0)").tag($0) }
            }
            TextField("题号", text: $number)
            TextField("来源名称", text: $sourceTitle)
            TextField("来源 URL（可选）", text: $sourceURL)
            TextField("新标签提议（每行 contest:名称 或 topic:名称）", text: $proposals, axis: .vertical)
        }
        Section("专题标签") {
            ForEach(request.tags.filter { $0.subjectID == subjectID && $0.facet == "topic" }) { tag in
                Toggle(tag.name, isOn: Binding(
                    get: { selectedTagIDs.contains(tag.id) },
                    set: { selected in
                        if selected { selectedTagIDs.insert(tag.id) } else { selectedTagIDs.remove(tag.id) }
                    }
                ))
            }
        }
        Section("小问") {
            ForEach($parts) { $part in
                PartEditor(part: $part)
            }
            .onDelete { parts.remove(atOffsets: $0) }
            if parts.count < 12 {
                Button("添加小问") { parts.append(PartInput()) }
            }
        }
    }

    @ViewBuilder private var paperSections: some View {
        Section("试卷设置") {
            TextField("时长（分钟）", text: $duration).keyboardNumberCompat()
            TextField("作答说明", text: $instructions, axis: .vertical)
        }
        Section("选择已发布题目") {
            ForEach(publishedProblems) { problem in
                Toggle(problem.title, isOn: Binding(
                    get: { selectedProblemIDs.contains(problem.id) },
                    set: { selected in
                        if selected { selectedProblemIDs.insert(problem.id) } else { selectedProblemIDs.remove(problem.id) }
                    }
                ))
            }
            if publishedProblems.isEmpty { Text("暂无可选题目").foregroundStyle(.secondary) }
        }
        .task(id: subjectID) {
            guard subjectID > 0 else { return }
            do { publishedProblems = try await vm.client.content(kind: "problem", subjectID: subjectID).items }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func populate() {
        guard let original = request.original else {
            subjectID = request.tracks.first?.subjectID ?? 0
            year = String(Calendar.current.component(.year, from: Date()))
            return
        }
        subjectID = original.subjectID
        title = original.title
        if let problem = original.problem {
            stem = problem.stem
            stemLatex = problem.stemLatex
            kpIDs = problem.kpIDs.map(String.init).joined(separator: ",")
            stage = problem.stages.first ?? "junior"
            difficulty = problem.difficulty
            level = problem.competitionLevel
            selectedTagIDs = Set(problem.tagIDs)
            contestTagID = problem.provenance["contest_tag_id"]?.intValue.map(Int.init) ?? 0
            year = problem.provenance["year"]?.displayText ?? ""
            round = problem.provenance["round"]?.displayText ?? ""
            number = problem.provenance["problem_number"]?.displayText ?? ""
            sourceTitle = problem.provenance["source_title"]?.displayText ?? ""
            sourceURL = problem.provenance["source_url"]?.displayText ?? ""
            license = problem.rights["license"]?.displayText ?? "original"
            rightsHolder = problem.rights["rights_holder"]?.displayText ?? ""
            evidence = problem.rights["evidence_note"]?.displayText ?? ""
            code = problem.codeBlocks.compactMap { $0["source"]?.stringValue }.joined(separator: "\n")
            proposals = problem.proposedTags.compactMap { tag in
                guard let facet = tag["facet"]?.stringValue, let name = tag["name"]?.stringValue else { return nil }
                return "\(facet):\(name)"
            }.joined(separator: "\n")
            parts = problem.parts.map(PartInput.init)
        }
        if let paper = original.paper {
            contestTagID = paper.contestTagID
            year = String(paper.year)
            round = paper.round
            duration = String(paper.durationMinutes)
            stage = paper.stages.first ?? "junior"
            level = paper.competitionLevel
            trackID = paper.trackID
            instructions = paper.instructions
            license = paper.rights["license"]?.displayText ?? "original"
            rightsHolder = paper.rights["rights_holder"]?.displayText ?? ""
            evidence = paper.rights["evidence_note"]?.displayText ?? ""
            selectedProblemIDs = Set(paper.sections.flatMap { $0.items.map(\.contentID) })
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            let body = try request.kind == "problem" ? problemBody() : paperBody()
            _ = try await vm.client.save(
                id: request.original?.id ?? UUID().uuidString.lowercased(), kind: request.kind,
                subjectID: subjectID, revision: request.original?.revision ?? 0, body: body
            )
            await vm.load()
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }

    private func problemBody() throws -> JSONValue {
        let ids = try kpIDs.split { $0 == "," || $0 == "，" || $0.isWhitespace }.map { raw -> Int64 in
            guard let id = Int64(raw) else { throw CompetitionEditorError.invalid("知识点 ID") }
            return id
        }
        guard !ids.isEmpty, ids.count <= 10, contestTagID > 0 else { throw CompetitionEditorError.invalid("知识点或赛事标签") }
        let proposed = proposals.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        guard proposed.count <= 3 else { throw CompetitionEditorError.invalid("最多三个标签提议") }
        let proposedJSON = try proposed.enumerated().map { index, line -> JSONValue in
            let fields = line.split(separator: ":", maxSplits: 1).map(String.init)
            guard fields.count == 2, ["contest", "topic"].contains(fields[0]), !fields[1].isEmpty else {
                throw CompetitionEditorError.invalid("标签提议格式")
            }
            return .object(["key": .string("proposal-\(index + 1)"), "facet": .string(fields[0]), "name": .string(fields[1])])
        }
        let originalProblem = request.original?.problem
        let originalCode = originalProblem?.codeBlocks.compactMap { $0["source"]?.stringValue }.joined(separator: "\n") ?? ""
        return .object([
            "title": .string(title),
            "stem": .object(["text": .string(stem), "latex": .string(stemLatex)]),
            "code_blocks": .array(CompetitionEditorCodec.codeBlocks(original: originalProblem, originalText: originalCode, editedText: code)),
            "images": .array(originalProblem?.images.map(JSONValue.string) ?? []),
            "parts": .array(try parts.map(partBody)),
            "kp_ids": .array(ids.map(JSONValue.int)),
            "competition_level": .string(level),
            "stages": .array([.string(stage)]),
            "difficulty": .int(Int64(difficulty)),
            "tag_ids": .array(selectedTagIDs.sorted().map { .int(Int64($0)) }),
            "proposed_tags": .array(proposedJSON),
            "provenance": .object([
                "contest_tag_id": .int(Int64(contestTagID)), "year": .int(Int64(try integer(year, "年份"))),
                "round": .string(round), "problem_number": .string(number), "source_title": .string(sourceTitle),
                "source_url": .string(sourceURL),
            ]),
            "rights": rightsBody(),
            "change_note": .string(changeNote),
        ])
    }

    private func paperBody() throws -> JSONValue {
        guard !selectedProblemIDs.isEmpty, selectedProblemIDs.count <= 60, contestTagID > 0 else { throw CompetitionEditorError.invalid("请选择 1–60 道题和赛事标签") }
        return .object([
            "title": .string(title), "contest_tag_id": .int(Int64(contestTagID)),
            "year": .int(Int64(try integer(year, "年份"))), "round": .string(round),
            "duration_minutes": .int(Int64(try integer(duration, "时长"))),
            "stages": .array([.string(stage)]), "competition_level": .string(level), "track_id": .int(Int64(trackID)),
            "sections": .array(CompetitionEditorCodec.paperSections(original: request.original?.paper, selectedIDs: selectedProblemIDs, available: publishedProblems)),
            "instructions": .string(instructions), "rights": rightsBody(), "change_note": .string(changeNote),
        ])
    }

    private func partBody(_ part: PartInput) throws -> JSONValue {
        guard let score = Double(part.maxScore), score > 0, score <= 100 else { throw CompetitionEditorError.invalid("小问分值") }
        let options = part.options.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        if part.answerType == "choice" && !(2...10).contains(options.count) { throw CompetitionEditorError.invalid("选择题选项数") }
        var rubric: [JSONValue] = []
        var sum = 0.0
        for line in part.rubric.split(separator: "\n") {
            let fields = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2, let value = Double(fields[1]), value > 0 else { throw CompetitionEditorError.invalid("得分点格式") }
            rubric.append(.object(["point": .string(String(fields[0])), "score": .number(value)]))
            sum += value
        }
        if part.answerType == "proof" && rubric.isEmpty || !rubric.isEmpty && sum != score {
            throw CompetitionEditorError.invalid("得分点合计须等于小问满分")
        }
        return .object([
            "label": .string(part.label),
            "prompt": .object(["text": .string(part.prompt), "latex": .string(part.promptLatex)]),
            "answer_type": .string(part.answerType), "options": .array(options.map(JSONValue.string)),
            "answer": .string(part.answer), "solution": .string(part.solution), "max_score": .number(score),
            "rubric": .array(rubric),
        ])
    }

    private func rightsBody() -> JSONValue {
        .object([
            "license": .string(license), "rights_holder": .string(rightsHolder), "evidence_note": .string(evidence),
        ])
    }

    private func integer(_ value: String, _ name: String) throws -> Int {
        guard let result = Int(value) else { throw CompetitionEditorError.invalid(name) }
        return result
    }
}

private struct PartEditor: View {
    @Binding var part: PartInput
    var body: some View {
        Group {
            TextField("小问标号", text: $part.label)
            TextField("小问题干", text: $part.prompt, axis: .vertical)
            TextField("小问 LaTeX", text: $part.promptLatex)
            Picker("作答类型", selection: $part.answerType) {
                Text("选择").tag("choice")
                Text("数值").tag("numeric")
                Text("表达式").tag("expression")
                Text("简答").tag("short_text")
                Text("证明").tag("proof")
                Text("程序输出（不评测代码）").tag("program_output")
            }
            if part.answerType == "choice" { TextField("选项（每行一个）", text: $part.options, axis: .vertical) }
            TextField("参考答案", text: $part.answer, axis: .vertical)
            TextField("解析", text: $part.solution, axis: .vertical)
            TextField("满分", text: $part.maxScore).keyboardNumberCompat()
            TextField("得分点（描述|分值，每行一个）", text: $part.rubric, axis: .vertical)
        }
    }
}

private enum CompetitionEditorError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let field): return "请检查：\(field)" }
    }
}

struct CompetitionReviewerAdminView: View {
    @Environment(\.dismiss) private var dismiss
    let vm: CompetitionViewModel
    @State private var items: [JSONValue] = []
    @State private var userID = ""
    @State private var kind = "problem"
    @State private var subjectID = ""
    @State private var trackID = ""
    @State private var stage = ""
    @State private var evidence = ""
    @State private var reason = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("现有资格") {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading) {
                            Text("\(item["kind"]?.displayText ?? "全部") · \(item["user_id"]?.displayText ?? "")")
                            Text(item["evidence_note"]?.displayText ?? "").font(.caption)
                            if item["revoked_at"] == nil || item["revoked_at"] == .null {
                                TextField("撤销原因", text: $reason)
                                Button("撤销") { Task { await revoke(item) } }
                            }
                        }
                    }
                }
                Section("授予审核范围（空白字段不限）") {
                    TextField("审核人账号 UUID", text: $userID)
                    Picker("内容类型", selection: $kind) {
                        Text("全部").tag("")
                        Text("讲义").tag("lesson")
                        Text("题目").tag("problem")
                        Text("试卷").tag("paper")
                    }
                    TextField("学科 ID", text: $subjectID).keyboardNumberCompat()
                    TextField("轨道 ID", text: $trackID).keyboardNumberCompat()
                    Picker("学段", selection: $stage) {
                        Text("全部").tag("")
                        Text("小学").tag("primary")
                        Text("初中").tag("junior")
                        Text("高中").tag("senior")
                    }
                    TextField("资格证据说明", text: $evidence, axis: .vertical)
                    Button("授予") { Task { await grant() } }
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            }
            .navigationTitle("审核资格")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task { await load() }
        }
    }

    private func load() async {
        do { items = try await vm.client.reviewers() }
        catch { errorMessage = error.localizedDescription }
    }

    private func grant() async {
        do {
            try await vm.client.grantReviewer(
                id: UUID(), userID: userID, kind: kind, subjectID: Int(subjectID) ?? 0,
                trackID: Int(trackID) ?? 0, stage: stage, evidence: evidence
            )
            await load()
        } catch { errorMessage = error.localizedDescription }
    }

    private func revoke(_ item: JSONValue) async {
        guard let id = item["id"]?.stringValue, !reason.isEmpty else { return }
        do {
            try await vm.client.revokeReviewer(id: id, reason: reason)
            reason = ""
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
