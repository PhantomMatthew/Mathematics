import Foundation
import ExercitareClientCore
import SwiftUI
import UniformTypeIdentifiers

extension JSONValue {
  var notebookItems: [JSONValue] {
    if case .array(let values) = self { return values }
    return []
  }
  var display: String {
    switch self {
    case .string(let value): return value
    case .int(let value): return String(value)
    case .number(let value): return String(value)
    case .bool(let value): return value ? "是" : "否"
    case .null: return "未自评"
    default: return pretty
    }
  }
  var pretty: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return (try? String(data: encoder.encode(self), encoding: .utf8)) ?? ""
  }
}

@MainActor
private final class NotebookWorkspaceModel: ObservableObject {
  @Published var data: JSONValue = .object([:])
  @Published var attempts: [JSONValue] = []
  @Published var duplicates: [JSONValue] = []
  @Published var membershipBooks: [JSONValue] = []
  @Published var fields: [String: String] = [:] { didSet { persistDraft() } }
  @Published var learningStore: LearningStore?
  private var hydrating = false
  var draftKey: String { "workspace:\(mistakeID ?? "all")" }
  func submissionID(_ current: String) -> String {
    guard let learningStore else { return current }
    return learningStore.pending.contains { $0.body["id"] == .string(current) }
      ? current : UUID().uuidString.lowercased()
  }
  func persistDraft() {
    guard !hydrating, let learningStore else { return }
    do {
      try learningStore.saveDraft(
        draftKey,
        .object([
          "fields": .object(fields.mapValues(JSONValue.string)),
          "base": baseUpdatedAt ?? .null, "attempt": .string(attemptID),
          "plan": .string(planSubmitID),
          "kind": .string(kind), "cause": .string(cause), "correctness": .string(correctness),
          "independent": .bool(independent), "hints": .bool(hintsUsed), "causes": .array(causes),
        ]))
    } catch { self.error = "本机草稿保存失败：\(error.localizedDescription)" }
  }
  func initialize(store providedStore: LearningStore?) async {
    do {
      if let scope = await service?.notebookScope() {
        let store =
          try providedStore.flatMap { $0.scope == scope ? $0 : nil } ?? LearningStore(scope: scope)
        learningStore = store
        if let saved = store.drafts[draftKey]?.fields {
          hydrating = true
          if case .object(let values) = saved["fields"] {
            fields = values.mapValues { $0.stringValue ?? "" }
          }
          baseUpdatedAt = saved["base"] == .null ? nil : saved["base"]
          attemptID = saved["attempt"]?.stringValue ?? attemptID
          planSubmitID = saved["plan"]?.stringValue ?? planSubmitID
          kind = saved["kind"]?.stringValue ?? kind
          cause = saved["cause"]?.stringValue ?? cause
          correctness = saved["correctness"]?.stringValue ?? correctness
          independent = saved["independent"] == .bool(true)
          hintsUsed = saved["hints"] == .bool(true)
          causes = saved["causes"]?.notebookItems ?? []
          dirty = true
          hydrating = false
        }
        try await replay()
      }
    } catch { self.error = "本机草稿 / 待发送保留：\(error.localizedDescription)" }
    load()
  }
  func replay() async throws {
    guard let store = learningStore, let service else { return }
    try store.prepareAutomaticRetry()
    _ = try await store.replay(
      sameAccount: { await service.notebookScope() == store.scope },
      send: {
        try await service.scopedNotebookRequest(path: $0, method: $1, body: $2, scope: store.scope)
      })
    objectWillChange.send()
  }
  @Published var causes: [JSONValue] = [] { didSet { persistDraft() } }
  @Published var section = "notebooks"
  @Published var notebookID: String?
  @Published var planID: String?
  @Published var busy = false
  @Published var error: String?
  @Published var notice: String?
  @Published var dirty = false
  @Published var simple = false
  @Published var backup = ""
  @Published var hint = ""
  @Published var kind = "redo" { didSet { persistDraft() } }
  @Published var cause = "concept" { didSet { persistDraft() } }
  @Published var correctness = "unknown" { didSet { persistDraft() } }
  @Published var independent = true { didSet { persistDraft() } }
  @Published var hintsUsed = false { didSet { persistDraft() } }
  var attemptID = UUID().uuidString.lowercased()
  var planSubmitID = UUID().uuidString.lowercased()
  var baseUpdatedAt: JSONValue?
  var mistakeID: String?
  var service: (any NotebookService)?

  func value(_ key: String) -> String {
    fields[key, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
  }
  func binding(_ key: String) -> Binding<String> {
    Binding(
      get: { self.fields[key, default: ""] },
      set: {
        self.fields[key] = $0
        self.dirty = true
      })
  }
  func request(_ path: String, _ method: String = "GET", _ body: JSONValue? = nil) async throws
    -> JSONValue
  {
    guard let service else { throw NotebookInput.InputError.invalid("在线服务尚未连接，请联网重试") }
    if let store = learningStore {
      guard await service.notebookScope() == store.scope else {
        throw NotebookInput.InputError.invalid("账号已改变，请重新打开工作区")
      }
      if let body, method != "GET",
        path.hasSuffix("/learning-record") || path.hasSuffix("/attempts")
          || path == "/study/plans" || path == "/notebooks"
      {
        persistDraft()
        let mutation = try store.enqueue(draftKey, path: path, method: method, body: body)
        let result = try await store.replay(
          limit: 20,
          sameAccount: { await service.notebookScope() == store.scope },
          send: {
            try await service.scopedNotebookRequest(
              path: $0, method: $1, body: $2, scope: store.scope)
          })
        guard !store.pending.contains(where: { $0.id == mutation }) else {
          throw NotebookInput.InputError.invalid("待发送保留；请先处理前序失败/冲突")
        }
        return result ?? .object([:])
      }
    }
    return try await service.notebookRequest(path: path, method: method, body: body)
  }
  func run(_ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    error = nil
    notice = nil
    Task {
      defer {
        busy = false
        persistDraft()
      }
      do { try await action() } catch {
        self.error = "在线操作失败，输入保留，请联网后重试：\(error.localizedDescription)"
      }
    }
  }
  func load() { run { try await self.fetch() } }
  func fetch() async throws {
    let path: String
    switch section {
    case "record": path = "/mistakes/\(mistakeID ?? "")/learning-record"
    case "recycle": path = "/recycle-bin/mistakes"
    case "report": path = "/study/report?days=30"
    case "plans": path = planID.map { "/study/plans/\($0)" } ?? "/study/plans"
    case "backup": return
    default: path = notebookID.map { "/notebooks/\($0)/mistakes" } ?? "/notebooks"
    }
    let response = try await request(path)
    if section == "record", let id = mistakeID {
      let history = try await request("/mistakes/\(id)/attempts")
      let matches = try await request("/mistakes/\(id)/duplicates")
      attempts = history["items"]?.notebookItems ?? []
      duplicates = matches["items"]?.notebookItems ?? []
      if !dirty {
        for key in NotebookInput.dossierKeys {
          fields[key] = response["dossier"]?[key]?.stringValue ?? ""
        }
        causes = response["dossier"]?["causes"]?.notebookItems ?? []
        baseUpdatedAt = response["updated_at"]
      }
    }
    data = response
  }
  func saveRecord() {
    run {
      guard self.data["dossier"] != nil else {
        throw NotebookInput.InputError.invalid("请先成功读取档案，再保存修改")
      }
      var dossier = Dictionary(
        uniqueKeysWithValues: NotebookInput.dossierKeys.map {
          ($0, JSONValue.string(self.value($0)))
        })
      dossier["causes"] = .array(self.causes)
      var body: [String: JSONValue] = ["dossier": .object(dossier)]
      body["base_updated_at"] = self.baseUpdatedAt
      _ = try await self.request(
        "/mistakes/\(self.mistakeID ?? "")/learning-record", "PUT", .object(body))
      self.dirty = false
      try await self.fetch()
      self.notice = "档案已保存；原始快照未更改"
    }
  }
  func submitAttempt() {
    run {
      self.attemptID = self.submissionID(self.attemptID)
      guard let duration = Int64(self.value("duration").isEmpty ? "0" : self.value("duration")),
        duration >= 0
      else {
        throw NotebookInput.InputError.invalid("非负整数秒")
      }
      let body: JSONValue = .object([
        "id": .string(self.attemptID), "kind": .string(self.kind),
        "answer": .string(self.value("attempt_answer")),
        "note": .string(self.value("attempt_note")),
        "is_correct": self.correctness == "unknown" ? .null : .bool(self.correctness == "true"),
        "independent": .bool(self.independent), "hints_used": .bool(self.hintsUsed),
        "duration_seconds": .int(duration),
      ])
      _ = try await self.request("/mistakes/\(self.mistakeID ?? "")/attempts", "POST", body)
      self.attemptID = UUID().uuidString.lowercased()
      self.fields["attempt_answer"] = ""
      self.fields["attempt_note"] = ""
      self.fields["duration"] = ""
      let history = try await self.request("/mistakes/\(self.mistakeID ?? "")/attempts")
      self.attempts = history["items"]?.notebookItems ?? []
      self.notice = "作答已保存（自评，不更改掌握度）"
    }
  }
  func saveNotebook(_ kind: String) {
    run {
      guard !self.value("notebook_name").isEmpty else {
        throw NotebookInput.InputError.invalid("名称")
      }
      let id = self.value("edit_notebook_id")
      var filters: JSONValue = .object([:])
      if kind == "smart" { filters = try NotebookInput.filters(self.fields) }
      var notebookBody: [String: JSONValue] = [
        "name": .string(self.value("notebook_name")), "kind": .string(kind),
        "filters": filters,
      ]
      if id.isEmpty {
        let current =
          self.value("notebook_create_id").isEmpty
          ? UUID().uuidString.lowercased() : self.value("notebook_create_id")
        self.fields["notebook_create_id"] = self.submissionID(current)
        notebookBody["id"] = .string(self.value("notebook_create_id"))
      }
      let body: JSONValue = .object(notebookBody)
      _ = try await self.request(
        id.isEmpty ? "/notebooks" : "/notebooks/\(id)",
        id.isEmpty ? "POST" : "PUT", body)
      self.fields["edit_notebook_id"] = ""
      self.fields["notebook_create_id"] = ""
      self.dirty = false
      try await self.fetch()
      self.notice = "笔记本已保存"
    }
  }
  func createPlan() {
    run {
      self.planSubmitID = self.submissionID(self.planSubmitID)
      guard let minutes = Int64(self.value("minutes_per_day")), (5...240).contains(minutes),
        let estimate = Int64(
          self.value("estimated_minutes").isEmpty ? "5" : self.value("estimated_minutes")),
        (1...60).contains(estimate), !self.value("plan_name").isEmpty,
        self.value("exam_date").range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression)
          != nil
      else { throw NotebookInput.InputError.invalid("名称、日期 YYYY-MM-DD 或分钟数范围") }
      var body: [String: JSONValue] = [
        "id": .string(self.planSubmitID), "time_zone": .string(TimeZone.current.identifier),
        "name": .string(self.value("plan_name")), "exam_date": .string(self.value("exam_date")),
        "minutes_per_day": .int(minutes), "estimated_minutes_per_question": .int(estimate),
      ]
      if !self.value("plan_subject").isEmpty {
        guard let id = Int64(self.value("plan_subject")) else {
          throw NotebookInput.InputError.invalid("学科 ID")
        }
        body["subject_id"] = .int(id)
      }
      if !self.value("plan_notebook").isEmpty {
        body["notebook_id"] = .string(self.value("plan_notebook"))
      }
      if !self.value("plan_kps").isEmpty {
        body["kp_ids"] = .array(
          try self.value("plan_kps").split(separator: ",").map {
            guard let id = Int64($0.trimmingCharacters(in: .whitespaces)) else {
              throw NotebookInput.InputError.invalid("知识点 ID")
            }
            return .int(id)
          })
      }
      _ = try await self.request("/study/plans", "POST", .object(body))
      self.planSubmitID = UUID().uuidString.lowercased()
      self.dirty = false
      try await self.fetch()
      self.notice = "计划已保存"
    }
  }
}

private struct NotebookJSONDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.json] }
  var text = ""
  init(text: String) { self.text = text }
  init(configuration: ReadConfiguration) throws {
    text = String(data: configuration.file.regularFileContents ?? Data(), encoding: .utf8) ?? ""
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: Data(text.utf8))
  }
}

struct NotebookWorkspace: View {
  @EnvironmentObject private var env: AppEnvironment
  @Environment(\.closeSettings) private var closeSettings
  @StateObject private var model = NotebookWorkspaceModel()
  var mistakeID: String?
  var providedStore: LearningStore?
  var initialPlanID: String?
  @State private var initialized = false
  @State private var confirmation = ""
  @State private var pendingAction: (() -> Void)?
  @State private var importing = false
  @State private var exporting = false
  @Environment(\.scenePhase) private var scenePhase

  private let dossierLabels = ["学期", "章节", "来源", "题号", "正确答案", "订正说明", "个人笔记"]
  private let reportLabels = [
    "attempts": "作答次数", "independent_attempts": "独立作答",
    "independent_correct": "独立且自评正确", "repeat_wrong_mistakes": "重复自评错误题",
    "correction_recurrence": "订正后复发",
  ]
  var body: some View {
    Form {
      Section {
        Text("持久本机草稿与 REST 待发送队列；不是旧同步协议。服务端备份不包含本机草稿。")
        if let store = model.learningStore, let service = model.service {
          NavigationLink("整卷 / 分步过程 / 逐步反馈 / 迁移与延迟 / 补救学习") {
            LearningWorkspace(store: store, service: service, mistakeID: mistakeID)
          }
          action("明确保存本机草稿") { model.persistDraft() }
          ForEach(store.pending) { pending in
            Text("\(pending.state) · \(pending.path)\n\(pending.error ?? "")")
            action("重试待发送") {
              model.run {
                try store.retry(pending.id)
                try await model.replay()
              }
            }
            action("丢弃此待发送（冲突不覆盖）") {
              model.run { try store.discard(pending.id) }
            }
          }
          action("丢弃本机草稿") {
            model.run {
              try store.discardDraft(model.draftKey)
              model.fields = [:]
              model.dirty = false
              try await model.fetch()
            }
          }
        }
        Toggle("简明大字模式（不进行能力测评）", isOn: $model.simple)
        if model.dirty { Text("有未保存输入，读取重试不会覆盖输入。").foregroundStyle(.orange) }
        if model.busy {
          ProgressView()
          Text("sending / 正在处理；未确认请求保留在本机")
        }
        if let error = model.error { Text(error).foregroundStyle(.red) }
        if let notice = model.notice { Text(notice) }
        action("重新加载 / 重试读取（保留输入）") { model.load() }
      }
      if mistakeID == nil { navigation }
      switch model.section {
      case "record": record
      case "plans": plans
      case "report": report
      case "recycle": recycle
      case "backup": backup
      default: notebooks
      }
    }
    .font(model.simple ? .title3 : .body)
    .controlSize(.large)
    .navigationTitle(mistakeID == nil ? "笔记工作区" : "档案与重做")
    .interactiveDismissDisabled(model.dirty)
    .task {
      guard !initialized else { return }
      initialized = true
      model.service = env.notebook
      model.mistakeID = mistakeID
      if mistakeID != nil { model.section = "record" }
      if let initialPlanID { model.section = "plans"; model.planID = initialPlanID }
      await model.initialize(store: providedStore)
    }
    .onChange(of: scenePhase) { phase in
      if phase == .active { model.run { try await model.replay() } }
    }
    .alert(
      "请确认",
      isPresented: Binding(get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } })
    ) {
      Button("取消", role: .cancel) { pendingAction = nil }
      Button("确认") {
        let action = pendingAction
        pendingAction = nil
        action?()
      }
    } message: {
      Text(confirmation)
    }
    .fileExporter(
      isPresented: $exporting, document: NotebookJSONDocument(text: model.backup),
      contentType: .json, defaultFilename: "notebook-backup"
    ) { result in
      if case .failure(let error) = result { model.error = error.localizedDescription }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      do {
        let url = try result.get()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        model.backup = try String(contentsOf: url, encoding: .utf8)
        model.dirty = true
      } catch { model.error = "导入失败，输入保留：\(error.localizedDescription)" }
    }
  }
  private func action(_ label: String, _ perform: @escaping () -> Void) -> some View {
    Button(label, action: perform).disabled(model.busy).frame(minHeight: 44)
  }
  private func input(_ key: String, _ label: String, multiline: Bool = false) -> some View {
    TextField(label, text: model.binding(key), axis: multiline ? .vertical : .horizontal)
      .disabled(model.busy)
      .lineLimit(multiline ? 3...8 : 1...1)
      .accessibilityLabel(label)
  }
  private func ask(_ message: String, _ action: @escaping () -> Void) {
    confirmation = message
    pendingAction = action
  }
  private func show(_ item: JSONValue) -> String {
    item["content"]?["stem_text"]?.stringValue ?? item["id"]?.display ?? ""
  }
  private var navigation: some View {
    Section("工作区") {
      ForEach(["notebooks", "plans", "report", "recycle", "backup"], id: \.self) { key in
        action(
          [
            "notebooks": "笔记本", "plans": "学习计划", "report": "学习报告",
            "recycle": "回收站", "backup": "完整备份",
          ][key] ?? key
        ) {
          let change = {
            model.dirty = false
            model.section = key
            model.notebookID = nil
            model.planID = nil
            model.data = .object([:])
            model.load()
          }
          if model.dirty { ask("放弃当前未保存输入并切换？", change) } else { change() }
        }
      }
    }
  }
  private var record: some View {
    Group {
      if model.data["dossier"] == nil {
        Section { Text("请先成功读取在线档案，再编辑或提交。读取失败可在上方重试。") }
      } else {
        Section("原始快照（只读，不会被重做覆盖）") {
          Text("错题 ID：\(mistakeID ?? "")").textSelection(.enabled)
          Text(model.data["original_content"]?.pretty ?? "").textSelection(.enabled)
          if model.data["historical_original_unavailable"] == .bool(true) {
            Text("历史原始快照不可用；现存内容不是最初作答证据。")
          }
        }
        Section("学习档案") {
          ForEach(Array(NotebookInput.dossierKeys.enumerated()), id: \.offset) { index, key in
            input(key, dossierLabels[index], multiline: index > 3)
          }
          Picker("本人确认的错因", selection: $model.cause) {
            ForEach(
              ["concept", "reading", "method", "calculation", "expression", "memory", "other"],
              id: \.self
            ) {
              Text(
                [
                  "concept": "概念", "reading": "审题", "method": "方法", "calculation": "计算",
                  "expression": "表达", "memory": "记忆", "other": "其他",
                ][$0] ?? $0
              ).tag($0)
            }
          }
          input("cause_step", "出错步骤")
          input("cause_note", "错因说明")
          action("确认并添加此错因（不自动猜测）") {
            model.causes.append(
              .object([
                "code": .string(model.cause), "step": .string(model.value("cause_step")),
                "note": .string(model.value("cause_note")), "confirmed": .bool(true),
              ]))
            model.dirty = true
          }
          ForEach(Array(model.causes.enumerated()), id: \.offset) { index, cause in
            HStack {
              Text(
                "\(cause["code"]?.display ?? "") · \(cause["step"]?.display ?? "") · \(cause["note"]?.display ?? "")"
              )
              Spacer()
              Button("移除错因") {
                model.causes.remove(at: index)
                model.dirty = true
              }
            }
          }
          action("在线保存档案", model.saveRecord)
        }
        Section("分级提示（使用后请在重做中如实记录）") {
          ForEach(1...3, id: \.self) { level in
            action(level == 3 ? "提示 3：明确揭示答案" : "提示 \(level)：\(level == 1 ? "思考方向" : "方法")") {
              let load = {
                model.run {
                  let result = try await model.request(
                    "/mistakes/\(mistakeID ?? "")/hints?level=\(level)")
                  model.hint = result["hint"]?.display ?? ""
                  model.hintsUsed = true
                  model.dirty = true
                }
              }
              if level == 3 { ask("将揭示记录中的答案，确定查看？", load) } else { load() }
            }
          }
          Text(model.hint).textSelection(.enabled)
        }
        attempt
        Section("加入多个笔记本") {
          input("membership_id", "手动笔记本 ID")
          action("选择我的手动笔记本") {
            model.run {
              let response = try await model.request("/notebooks")
              model.membershipBooks = (response["items"]?.notebookItems ?? []).filter {
                $0["kind"] == .string("manual")
              }
              if model.membershipBooks.isEmpty { model.notice = "尚无手动笔记本，请先在工作区创建" }
            }
          }
          ForEach(Array(model.membershipBooks.enumerated()), id: \.offset) { _, book in
            action("选择：\(book["name"]?.display ?? "")") {
              model.fields["membership_id"] = book["id"]?.stringValue
            }
          }
          action("加入此笔记本") { membership("PUT") }
          action("从此笔记本移除（不删除题目）") { membership("DELETE") }
        }
        Section("可能重复（请人工核对）") {
          ForEach(Array(model.duplicates.enumerated()), id: \.offset) { _, item in
            Text(show(item))
            NavigationLink("查看候选题") {
              NotebookWorkspace(
                mistakeID: item["id"]?.stringValue, providedStore: model.learningStore)
            }
            action("合并到此题 \(item["id"]?.display ?? "")") {
              ask("当前题将归档，历史保留，合并到此候选题。请核对是否同题；此处不能撤销。") {
                model.run {
                  _ = try await model.request(
                    "/mistakes/\(mistakeID ?? "")/merge", "POST",
                    .object(["target_id": item["id"] ?? .null]))
                  model.notice = "合并成功，源题已归档；请刷新原错题列表"
                }
              }
            }
          }
        }
      }
    }
  }
  private var attempt: some View {
    Group {
      Section("重做 / 订正（自评，不代表掌握度）") {
        Picker("记录类型", selection: $model.kind) {
          Text("重新作答").tag("redo")
          Text("订正").tag("correction")
        }
        input("attempt_answer", "本次答案", multiline: true)
        input("attempt_note", "本次说明", multiline: true)
        input("duration", "耗时（秒，非负整数）")
        Picker("自评正确性", selection: $model.correctness) {
          Text("未自评").tag("unknown")
          Text("自评正确").tag("true")
          Text("自评错误").tag("false")
        }
        Toggle("独立完成", isOn: $model.independent)
        Toggle("本次使用过提示", isOn: $model.hintsUsed)
        action("提交本次记录 / 重试提交", model.submitAttempt)
      }
      Section("作答历史（自评证据）") {
        ForEach(Array(model.attempts.enumerated()), id: \.offset) { _, item in
          VStack(alignment: .leading) {
            Text("\(item["kind"]?.display ?? "") · \(item["answer"]?.display ?? "")")
            Text(
              "自评：\(item["is_correct"]?.display ?? "未评价") · 独立：\(item["independent"]?.display ?? "") · 提示：\(item["hints_used"]?.display ?? "")"
            )
            Text("\(item["note"]?.display ?? "") · \(item["created_at"]?.display ?? "")")
          }
        }
      }
    }
  }
  private func membership(_ method: String) {
    model.run {
      guard !model.value("membership_id").isEmpty else {
        throw NotebookInput.InputError.invalid("笔记本 ID")
      }
      _ = try await model.request(
        "/notebooks/\(model.value("membership_id"))/mistakes/\(mistakeID ?? "")", method)
      model.notice = method == "PUT" ? "已加入，其他笔记本不受影响" : "已移除，题目保留"
    }
  }
  private var notebooks: some View {
    Group {
      if let id = model.notebookID {
        Section("笔记本 \(id)") {
          action("返回笔记本列表") {
            model.notebookID = nil
            model.load()
          }
          input("member_mistake_id", "错题 ID")
          action("按 ID 加入（仅手动本）") {
            model.run {
              guard !model.value("member_mistake_id").isEmpty else {
                throw NotebookInput.InputError.invalid("错题 ID")
              }
              _ = try await model.request(
                "/notebooks/\(id)/mistakes/\(model.value("member_mistake_id"))", "PUT")
              try await model.fetch()
            }
          }
          ForEach(Array((model.data["items"]?.notebookItems ?? []).enumerated()), id: \.offset) {
            _, item in
            NavigationLink(show(item)) {
              NotebookWorkspace(
                mistakeID: item["id"]?.stringValue, providedStore: model.learningStore)
            }
            action("从本中移除（不删除题目）") {
              model.run {
                _ = try await model.request(
                  "/notebooks/\(id)/mistakes/\(item["id"]?.display ?? "")", "DELETE")
                try await model.fetch()
              }
            }
          }
        }
      } else {
        Section("创建 / 编辑笔记本") {
          input("notebook_name", "笔记本名称")
          Text("智能筛选（可选，归档默认排除，各条件同时满足）")
          input("subject_id", "学科 ID")
          input("q", "题干关键词")
          input("tag_ids", "标签 UUID，逗号分隔")
          input("kp_id", "知识点 ID，逗号分隔")
          input("mastery", "掌握度 UNMASTERED / REVIEWING / MASTERED")
          input("archived", "归档 exclude 排除 / include 包含 / only 仅归档")
          input(
            "causes", "错因代码，逗号分隔：concept, reading, method, calculation, expression, memory, other")
          action("保存手动笔记本") { model.saveNotebook("manual") }
          action("保存智能笔记本") { model.saveNotebook("smart") }
        }
        Section("我的笔记本") {
          ForEach(Array((model.data["items"]?.notebookItems ?? []).enumerated()), id: \.offset) {
            _, item in
            action("\(item["name"]?.display ?? "") · \(item["kind"]?.display ?? "")") {
              model.notebookID = item["id"]?.stringValue
              model.load()
            }
            Text(item["id"]?.display ?? "").textSelection(.enabled)
            action("编辑此笔记本") {
              model.fields["edit_notebook_id"] = item["id"]?.stringValue
              model.fields["notebook_name"] = item["name"]?.stringValue
              for key in ["subject_id", "q", "tag_ids", "kp_id", "mastery", "archived", "causes"] {
                let value = item["filters"]?[key == "kp_id" ? "kp_ids" : key]
                if key == "tag_ids" || key == "kp_id" || key == "causes" {
                  model.fields[key] =
                    value?.notebookItems.map(\.display).joined(separator: ",") ?? ""
                } else {
                  model.fields[key] = value?.display ?? ""
                }
              }
              model.dirty = true
            }
            action("删除此笔记本") {
              ask("仅删除笔记分类，不删除题目。继续？") {
                model.run {
                  _ = try await model.request("/notebooks/\(item["id"]?.display ?? "")", "DELETE")
                  try await model.fetch()
                }
              }
            }
          }
        }
      }
      Section("打开错题档案") {
        input("open_mistake_id", "错题 ID")
        if !model.value("open_mistake_id").isEmpty {
          NavigationLink("档案 / 重做 / 提示") {
            NotebookWorkspace(
              mistakeID: model.value("open_mistake_id"), providedStore: model.learningStore)
          }
        }
        action("继续原有复习") { reuse(.review) }
        action("继续原有练习") { reuse(.practice) }
        action("原有打印 / 导出") { reuse(.export) }
      }
    }
  }
  private func reuse(_ tab: MainTab) {
    let change = {
      closeSettings()
      env.selectedTab = tab
    }
    if model.dirty { ask("离开前请保存。确定放弃当前未保存输入？", change) } else { change() }
  }
  private var plans: some View {
    Group {
      if let id = model.planID {
        Section(model.data["name"]?.display ?? "学习计划") {
          action("返回计划列表") {
            model.planID = nil
            model.load()
          }
          ForEach(Array((model.data["warnings"]?.notebookItems ?? []).enumerated()), id: \.offset) {
            _, item in Text("提醒：\(item.display)")
          }
          Text("未安排：\(model.data["unscheduled"]?.notebookItems.count ?? 0) 题")
          ForEach(Array((model.data["tasks"]?.notebookItems ?? []).enumerated()), id: \.offset) {
            _, task in
            Text("\(task["date"]?.display ?? "") · \(task["estimated_minutes"]?.display ?? "") 分钟")
            NavigationLink("打开题目") {
              NotebookWorkspace(
                mistakeID: task["mistake_id"]?.stringValue, providedStore: model.learningStore)
            }
            action(task["status"] == .string("done") ? "标记未完成" : "标记已完成") {
              model.run {
                _ = try await model.request(
                  "/study/plans/\(id)/tasks/\(task["id"]?.display ?? "")/complete", "POST",
                  .object(["completed": .bool(task["status"] != .string("done"))]))
                try await model.fetch()
              }
            }
          }
          action("删除计划（保留错题历史）") {
            ask("删除此计划？") {
              model.run {
                _ = try await model.request("/study/plans/\(id)", "DELETE")
                model.planID = nil
                try await model.fetch()
              }
            }
          }
        }
      } else {
        Section("创建学习计划") {
          input("plan_name", "名称")
          input("exam_date", "考试日期 YYYY-MM-DD")
          input("minutes_per_day", "每天 5–240 分钟")
          input("estimated_minutes", "每题 1–60 分钟（默认 5）")
          input("plan_subject", "学科 ID（可选）")
          input("plan_notebook", "笔记本 ID（可选）")
          input("plan_kps", "知识点 ID，逗号分隔（可选）")
          action("创建计划", model.createPlan)
        }
        Section("计划列表") {
          ForEach(Array((model.data["items"]?.notebookItems ?? []).enumerated()), id: \.offset) {
            _, item in
            action("\(item["name"]?.display ?? "") · \(item["exam_date"]?.display ?? "")") {
              model.planID = item["id"]?.stringValue
              model.load()
            }
          }
        }
      }
    }
  }
  private var report: some View {
    Section("近 30 天学习报告") {
      Text("仅 self_reported 自评作答证据；不是教师批改、自动评分或实际技能测评。")
      if (model.data["attempts"]?.intValue ?? 0) == 0 { Text("数据不足：先记录几次重做，暂无可解释结论。") }
      ForEach(
        [
          "attempts", "independent_attempts", "independent_correct", "repeat_wrong_mistakes",
          "correction_recurrence",
        ], id: \.self
      ) { key in
        Text("\(reportLabels[key] ?? key)：\(model.data[key]?.display ?? "—")")
      }
      ForEach(
        Array((model.data["recommendations"]?.notebookItems ?? []).enumerated()), id: \.offset
      ) { _, value in Text("建议：\(value.display)") }
    }
  }
  private var recycle: some View {
    Section("回收站（只恢复，不永久删除）") {
      if model.data["items"]?.notebookItems.isEmpty != false { Text("回收站为空") }
      ForEach(Array((model.data["items"]?.notebookItems ?? []).enumerated()), id: \.offset) {
        _, item in
        Text(show(item))
        action("恢复 \(item["id"]?.display ?? "")") {
          model.run {
            _ = try await model.request(
              "/recycle-bin/mistakes/\(item["id"]?.display ?? "")/restore", "POST")
            try await model.fetch()
            model.notice = "已恢复，请刷新原错题列表"
          }
        }
      }
    }
  }
  private var backup: some View {
    Section("完整版本化 JSON 备份（不是 PDF）") {
      action("获取在线备份") {
        model.run {
          model.backup = try await model.request("/backups/notebook").pretty
          model.notice = "已获取，可保存 JSON 文件"
        }
      }
      TextEditor(text: $model.backup).frame(minHeight: 160).accessibilityLabel("备份 JSON，可粘贴导入")
      action("保存 JSON 文件") { exporting = true }
      action("选择 JSON 文件导入") { importing = true }
      action("预览并确认恢复") {
        do {
          let archive = try JSONDecoder().decode(JSONValue.self, from: Data(model.backup.utf8))
          var counts = ""
          if case .object(let values) = archive {
            counts = values.sorted(by: { $0.key < $1.key }).compactMap {
              if case .array(let rows) = $0.value { return "\($0.key): \(rows.count)" }
              return nil
            }.joined(separator: "\n")
          }
          ask(
            "格式版本：\(archive["format_version"]?.display ?? archive["version"]?.display ?? "未知")\n\(counts)\n"
              + "恢复将写入当前账号。服务端校验所有者和资源；请先导出当前备份。确定恢复？"
          ) {
            model.run {
              _ = try await model.request("/backups/notebook/restore", "POST", archive)
              model.dirty = false
              model.notice = "恢复成功，请刷新原错题与笔记列表"
            }
          }
        } catch { model.error = "JSON 无效，输入保留：\(error.localizedDescription)" }
      }
    }
  }
}
