import Foundation
import ExercitareClientCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class LearningWorkspaceModel: ObservableObject {
  let store: LearningStore
  let service: any NotebookService
  let key: String
  @Published var fields: [String: String] = [:]
  @Published var tab = "papers"
  @Published var data: JSONValue = .object([:])
  @Published var count = 1
  @Published var busy = false
  @Published var error: String?
  @Published var revealed = false
  @Published var canReview = false
  @Published var materialOpen: String?
  var lastPath = ""
  let materialEvents: MaterialEvents
  init(store: LearningStore, service: any NotebookService, mistakeID: String?) {
    self.store = store
    self.service = service
    self.materialEvents = MaterialEvents(deviceID: DeviceID.current.uuidString.lowercased(),
      send: { path, method, body in
        try await service.scopedNotebookRequest(path:path,method:method,body:body,scope:store.scope)
      },sameAccount:{await service.notebookScope()==store.scope})
    key = "learning:\(mistakeID ?? "all")"
    if let saved = store.drafts[key]?.fields, case .object(let values) = saved {
      fields = values.mapValues { $0.stringValue ?? "" }
      fields.removeValue(forKey:"share_confirm")
      count = Int(fields["_count"] ?? "1") ?? 1
      tab = fields["_tab"] ?? "papers"
    }
    if fields["mistake_id"] == nil { fields["mistake_id"] = mistakeID ?? "" }
  }
  func v(_ key: String, _ fallback: String = "") -> String { fields[key] ?? fallback }
  func id(_ key: String) -> JSONValue {
    if fields[key] == nil { fields[key] = UUID().uuidString.lowercased() }
    return .string(v(key))
  }
  func s(_ key: String, _ fallback: String = "") -> JSONValue { .string(v(key, fallback)) }
  func n(_ key: String, _ fallback: String = "0") throws -> JSONValue {
    guard let number = Double(v(key, fallback)), number.isFinite else {
      throw NotebookInput.InputError.invalid(key)
    }
    return .number(number)
  }
  func b(_ key: String, _ fallback: Bool = false) -> JSONValue {
    .bool(v(key, "\(fallback)") == "true")
  }
  func optionalNumber(_ key: String) throws -> JSONValue { try v(key).isEmpty ? .null : n(key) }
  func save() throws {
    var values = fields
    values.removeValue(forKey: "share_confirm")
    values["_count"] = "\(count)"
    values["_tab"] = tab
    try store.saveDraft(key, .object(values.mapValues(JSONValue.string)))
  }
  func binding(_ key: String, _ fallback: String = "") -> Binding<String> {
    Binding(
      get: { self.v(key, fallback) },
      set: {
        self.fields[key] = $0
        if key.hasPrefix("share_") { self.fields.removeValue(forKey:"share_confirm") }
        do { try self.save() } catch { self.error = error.localizedDescription }
      })
  }
  func run(_ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    error = nil
    Task {
      defer {
        busy = false
        objectWillChange.send()
      }
      do { try await action() } catch { self.error = "输入与待发送保留：\(error.localizedDescription)" }
    }
  }
  func checkAccount() async throws {
    guard await service.notebookScope() == store.scope else {
      throw NotebookInput.InputError.invalid("账号已改变，请重新打开")
    }
  }
  func load(_ path: String) async throws {
    try await checkAccount()
    data = try await service.scopedNotebookRequest(
      path: path, method: "GET", body: nil, scope: store.scope)
    lastPath = path
    if data["can_review"] != nil { canReview = data["can_review"] == .bool(true) }
    revealed = false
  }
  func online(_ path: String, _ method: String = "POST", _ body: [String: JSONValue] = [:]) async throws {
    try await checkAccount()
    data = try await service.scopedNotebookRequest(path: path, method: method,
      body: method == "DELETE" ? nil : .object(body), scope: store.scope)
  }
  func replay() async throws {
    try store.prepareAutomaticRetry()
    _ = try await store.replay(
      limit: 3,
      sameAccount: { await self.service.notebookScope() == self.store.scope },
      send: {
        try await self.service.scopedNotebookRequest(
          path: $0, method: $1, body: $2, scope: self.store.scope)
      })
  }
  func write(_ path: String, _ body: [String: JSONValue], _ method: String = "POST") async throws {
    try save()
    let mutation = try store.enqueue(key, path: path, method: method, body: .object(body))
    let result = try await store.replay(
      limit: 20,
      sameAccount: { await self.service.notebookScope() == self.store.scope },
      send: {
        try await self.service.scopedNotebookRequest(
          path: $0, method: $1, body: $2, scope: self.store.scope)
      })
    guard !store.pending.contains(where: { $0.id == mutation }) else {
      throw NotebookInput.InputError.invalid("请先处理前序失败/冲突；请求仍保留")
    }
    data = result ?? .object([:])
    if path.hasPrefix("/knowledge/content"), !path.hasPrefix("/knowledge/content/issues"),
       data["revision"] != nil {
      fields["content_edit_id"] = data.familyText("id")
      fields["content_revision"] = data.familyText("revision")
      if data["author_id"] != nil { fields["content_author_id"] = data.familyText("author_id") }
    }
    if path.hasPrefix("/learning/papers") {
      fields["paper_edit_id"] = data["id"]?.stringValue ?? v("paper_edit_id")
      fields["paper_base"] = data["updated_at"]?.stringValue ?? v("paper_base")
      fields.removeValue(forKey: "paper_new_id")
    } else if path == "/learning/works" {
      fields["work_id"] = data["id"]?.stringValue ?? v("work_new_id")
      fields.removeValue(forKey: "work_new_id")
      fields = fields.filter { !$0.key.hasPrefix("step_") }
    } else if path.hasSuffix("/feedback") {
      fields.removeValue(forKey: "feedback_id")
    } else if path.hasSuffix("/review-requests") {
      fields.removeValue(forKey: "request_id")
    } else if path == "/learning/checks" {
      fields["check_id"] = data["id"]?.stringValue ?? v("check_new_id")
      fields.removeValue(forKey: "check_new_id")
    } else if path.hasPrefix("/learning/materials") {
      fields["material_edit_id"] = data["id"]?.stringValue ?? v("material_edit_id")
      fields["material_base"] = data["updated_at"]?.stringValue ?? v("material_base")
      fields.removeValue(forKey: "material_new_id")
      if let completed = data["completed"] {
        fields["material_completed"] = completed == .bool(true) ? "true" : "false"
      } else if path.hasSuffix("/complete") {
        fields["material_completed"] = "true"
      }
    }
    try save()
  }
  func openPaper(_ paperID: String) async throws {
    try await load("/learning/papers/\(paperID)")
    fields["paper_edit_id"] = paperID
    fields["paper_base"] = data["updated_at"]?.stringValue
    fields["paper_images"] = data["images"]?.pretty ?? "[]"
    for key in ["name", "subject_id", "kind", "occurred_on", "source_title", "materials"] {
      fields["paper_\(key)"] = data[key]?.display ?? ""
    }
    let questions = data["questions"]?.notebookItems ?? []
    count = questions.count
    for (i, question) in questions.enumerated() {
      fields["q\(i)_images"] = question["images"]?.pretty ?? "[]"
      for key in [
        "id", "number", "stem_text", "material", "max_score", "answer", "analysis",
        "original_location", "omitted", "mistake_id",
      ] {
        fields["q\(i)_\(key)"] = question[key]?.display ?? ""
      }
      fields["q\(i)_earned_score"] =
        question["earned_score"] == .null ? "" : question["earned_score"]?.display ?? ""
      fields["q\(i)_omitted"] = question["omitted"] == .bool(true) ? "true" : "false"
    }
    try save()
  }
  func paperBody() throws -> [String: JSONValue] {
    let edit = v("paper_edit_id")
    var body: [String: JSONValue] = [
      "id": edit.isEmpty ? id("paper_new_id") : .string(edit),
      "name": s("paper_name"), "subject_id": try n("paper_subject_id", "1"),
      "kind": s("paper_kind", "homework"),
      "occurred_on": s(
        "paper_occurred_on", String(ISO8601DateFormatter().string(from: Date()).prefix(10))),
      "source_title": s("paper_source_title"), "materials": s("paper_materials"),
      "images":
        (try? JSONDecoder().decode(JSONValue.self, from: Data(v("paper_images", "[]").utf8)))
        ?? .array([]),
    ]
    body["questions"] = .array(
      try (0..<count).map { i in
        let p = "q\(i)_"
        var q: [String: JSONValue] = [
          "id": id(p + "id"), "number": s(p + "number", "\(i + 1)"),
          "stem_text": s(p + "stem_text"), "material": s(p + "material"),
          "images":
            (try? JSONDecoder().decode(JSONValue.self, from: Data(v(p + "images", "[]").utf8)))
            ?? .array([]),
          "max_score": try n(p + "max_score"),
          "earned_score": try optionalNumber(p + "earned_score"),
          "answer": s(p + "answer"), "analysis": s(p + "analysis"),
          "original_location": s(p + "original_location"), "omitted": b(p + "omitted"),
        ]
        if !v(p + "mistake_id").isEmpty { q["mistake_id"] = s(p + "mistake_id") }
        return .object(q)
      })
    if !edit.isEmpty { body["base_updated_at"] = s("paper_base") }
    return body
  }
  func workBody() throws -> [String: JSONValue] {
    var body: [String: JSONValue] = [
      "id": id("work_new_id"), "answer": s("work_answer"), "status": s("work_status", "uncertain"),
      "confidence": try n("work_confidence"), "duration_seconds": try n("work_duration"),
      "independent": b("work_independent", true), "hints_used": b("work_hints"),
    ]
    if v("work_paper").isEmpty {
      body["mistake_id"] = s("mistake_id")
    } else {
      body["paper_id"] = s("work_paper")
      body["question_id"] = s("work_question")
    }
    let images = v("work_images").components(separatedBy: "\n")
    let lines = v("work_steps").components(separatedBy: "\n")
    body["steps"] = .array(
      (0..<max(lines.count, images.count)).compactMap { i in
        let text = i < lines.count ? lines[i] : ""
        guard
          !text.trimmingCharacters(in: .whitespaces).isEmpty
            || (i < images.count && !images[i].isEmpty)
        else { return nil }
        return .object([
          "id": id("step_\(i)"), "text": .string(text),
          "images": .array(i < images.count && !images[i].isEmpty ? [.string(images[i])] : []),
        ])
      })
    return body
  }
  func openMaterial(_ materialID: String) async throws {
    try await load("/learning/materials/\(materialID)")
    fields["material_edit_id"] = materialID
    fields["material_base"] = data["updated_at"]?.stringValue
    for key in [
      "kp_id", "title", "explanation", "worked_example", "practice_prompt", "practice_answer",
      "source_title",
    ] {
      fields["material_\(key)"] = data[key]?.display ?? ""
    }
    fields["material_completed"] = data["completed"] == .bool(true) ? "true" : "false"
    try save()
    materialOpen = "\(materialID)|\(UUID().uuidString)"
  }
}

struct LearningWorkspace: View {
  @StateObject private var model: LearningWorkspaceModel
  @EnvironmentObject private var env: AppEnvironment
  @Environment(\.scenePhase) private var scenePhase
  @State private var selectingImage = false
  @State private var knownClasses: [JSONValue] = []
  @State private var knownTeachers: [JSONValue] = []
  @State private var pendingShare: [String: JSONValue]?
  @State private var analytics: AnalyticsSession?
  @State private var focus: FocusSession?
  @State private var analyticsMistakeID: String?
  init(store: LearningStore, service: any NotebookService, mistakeID: String?) {
    _model = StateObject(
      wrappedValue: LearningWorkspaceModel(store: store, service: service, mistakeID: mistakeID))
  }
  private func input(_ key: String, _ label: String, _ fallback: String = "", lines: Bool = false)
    -> some View
  {
    TextField(label, text: model.binding(key, fallback), axis: lines ? .vertical : .horizontal)
      .lineLimit(lines ? 3...8 : 1...1)
  }
  private func choice(_ key: String, _ label: String, _ options: [String], _ fallback: String)
    -> some View
  {
    Picker(label, selection: model.binding(key, fallback)) {
      ForEach(options, id: \.self) { Text($0).tag($0) }
    }
  }
  private func toggle(_ key: String, _ label: String, _ fallback: Bool = false) -> some View {
    Toggle(
      label,
      isOn: Binding(
        get: { model.v(key, "\(fallback)") == "true" },
        set: {
          model.fields[key] = "\($0)"
          try? model.save()
        }))
  }
  private func action(_ label: String, _ f: @escaping @MainActor () async throws -> Void)
    -> some View
  {
    Button(label) { model.run(f) }.disabled(model.busy)
  }
  private var items: [JSONValue] { model.data["items"]?.notebookItems ?? [] }
  private var workspaceSections: some View {
    Group {
      Section {
        NavigationLink("本人引导对话 / 暂定分步评估（不保存草稿）") {
          AssistedLearningView(send: { path, method, body in
            try await model.service.scopedNotebookRequest(path:path,method:method,body:body,scope:model.store.scope)
          },sameAccount:{ await model.service.notebookScope() == model.store.scope },mistakeID:model.v("mistake_id"),
            loadImage:{try await model.service.notebookImage(reference:$0,scope:model.store.scope)},
            onAssisted:{kind,source in
              if (kind=="mistake" && source==model.v("mistake_id")) ||
                (kind=="work" && source==model.v("work_id")) || (kind=="paper" && source==model.v("work_paper")){
                model.fields["work_independent"]="false";model.fields["work_hints"]="true"
                model.fields["check_independent"]="false";model.fields["check_hints"]="true"
                try? model.save()
              }
            })
        }
        MaterialSpeechView(sources: model.tab == "materials" ? [
          "当前材料说明": model.v("material_explanation"),
          "当前材料例题": model.v("material_worked_example")
        ] : [:], sameAccount: { await model.service.notebookScope() == model.store.scope })
        .task(id:model.materialOpen) {
          guard let open = model.materialOpen,model.tab == "materials",scenePhase == .active else{return}
          await Task.yield()
          guard !Task.isCancelled,open == model.materialOpen,
                await model.service.notebookScope() == model.store.scope else{return}
          await model.materialEvents.opened(String(open.split(separator:"|")[0]))
        }
        Text("本机持久草稿与独立 REST 待发送队列。仅当前账号与环境可发送；服务端备份不包含本机草稿。")
        Button("学习会话与休息提醒（无需开启分析）") {
          Task { @MainActor in
            await env.restoreFocus()
            focus = env.focusSession
          }
        }
        Button("本人可选分析 / 周月报（在线，不进入草稿队列）") {
          analytics = AnalyticsSession(send: { path, method, body in
            try await model.service.scopedNotebookRequest(path: path, method: method, body: body, scope: model.store.scope)
          }, sameAccount: { await model.service.notebookScope() == model.store.scope })
          analytics?.materialEvents = model.materialEvents
        }
        Picker("学习流程", selection: $model.tab) {
          Text("整卷/作业").tag("papers")
          Text("分步与反馈").tag("works")
          Text("迁移/延迟").tag("checks")
          Text("补救与材料").tag("materials")
          Text("今日 / 进展 / 提议").tag("daily")
          Text("明确教师共享").tag("sharing")
          Text("内容草稿与治理").tag("content")
        }
        if model.busy {
          ProgressView()
          Text("sending / 正在处理；未确认请求保留在本机")
        }
        if let error = model.error { Text(error).foregroundStyle(.red) }
        action("明确保存草稿") { try model.save() }
        toggle("compact_mode","简明显示（折叠服务端证据明细）",true)
        action("丢弃当前学习草稿（不删除待发送历史）") {
          try model.store.discardDraft(model.key)
          model.fields = [:]
          model.count = 1
          model.data = .object([:])
        }
        action("重试待发送（冲突请丢弃旧请求、读取后手动合并）") {
          for pending in model.store.pending { try model.store.retry(pending.id) }
          try await model.replay()
        }
        ForEach(model.store.pending) { pending in
          Text("\(pending.state) · \(pending.path)\n\(pending.error ?? "")")
          action("丢弃待发送 \(pending.id)") { try model.store.discard(pending.id) }
        }
      }
      switch model.tab {
      case "works": work
      case "checks": checks
      case "materials": materials
      case "daily": daily
      case "sharing": teacherSharing
      case "content": governance
      default: paper
      }
    }
  }

      private var daily: some View {
        Group {
          Section("今日收件箱") {
            Text("预算用于安排，不是掌握度。证据不足与不确定性来自真实记录。")
            input("daily_date", "日期 YYYY-MM-DD", Date().ISO8601Format().prefix(10).description)
            input("daily_zone", "IANA 时区", "Asia/Shanghai")
            input("daily_minutes", "今天可用分钟", "30")
            action("读取今日收件箱") {
              let date = model.v("daily_date", Date().ISO8601Format().prefix(10).description)
              let zone = model.v("daily_zone", "Asia/Shanghai").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
              try await model.load("/learning/daily?date=\(date)&time_zone=\(zone)&minutes=\(model.v("daily_minutes","30"))")
            }
            if model.data["budget_minutes"] != nil {
              Text("预算 \(model.data.familyText("budget_minutes")) 分钟 · 已安排 \(model.data.familyText("scheduled_minutes")) 分钟")
            }
            ForEach(Array((model.data["tasks"]?.familyRows ?? []).enumerated()), id: \.offset) { _, task in
              VStack(alignment: .leading) {
                Text("\(task.familyText("title")) · \(task.familyText("estimated_minutes"))分钟").font(.headline)
                Text(task.familyText("reason"))
                Text("依据 \(task["evidence_basis"]?.pretty ?? "")").font(.caption)
                taskNavigation(task)
              }
            }
            ReportFacts(value: model.data["uncertainties"] ?? .null)
            if !(model.data["overflow"]?.familyRows ?? []).isEmpty { Text("超出预算的任务保留到下次，不要求赶完。") }
          }
          Section("进展与诊断") {
            choice("progress_days", "范围", ["7","30","90"], "7")
            input("progress_subject", "学科 ID（可选）")
            action("查看真实进展") {
              try await model.load("/learning/progress?days=\(model.v("progress_days","7"))\(model.v("progress_subject").isEmpty ? "" : "&subject_id=\(model.v("progress_subject"))")")
            }
            action("查看诊断与解释性建议") { try await model.load("/learning/diagnosis") }
            ReportFacts(value: model.data)
          }
          Section("家长计划提议（由我决定）") {
            action("刷新提议") { try await model.load("/learning/plan-proposals") }
            ForEach(Array(items.enumerated()), id: \.offset) { _, p in
              if p["settings"] != nil {
                Text("\(p["settings"]?.familyText("name") ?? "") · \(p.familyText("state"))")
                Text("提议版本 \(p.familyText("updated_at")) · 原计划版本 \(p.familyText("base_updated_at"))")
                Text(p.familyText("note"))
                ReportFacts(value: p["settings"] ?? .null)
                if p.familyText("state") == "pending" {
                  ForEach(["accept","reject"], id: \.self) { decision in
                    action(decision == "accept" ? "接受此版本" : "拒绝此版本") {
                      try await model.write("/learning/plan-proposals/\(p.familyText("id"))/respond",
                        ["decision": .string(decision), "base_updated_at": p["updated_at"] ?? .null])
                    }
                  }
                }
              }
            }
          }
        }
      }
      @ViewBuilder private func taskNavigation(_ task: JSONValue) -> some View {
        switch task.familyText("kind") {
        case "review": NavigationLink("打开复习工作区") { TodayReviewView() }
        case "practice": NavigationLink("打开此练习") { PracticeView(initialSetID:UUID(uuidString:task.familyText("resource_id"))) }
        case "assignment": NavigationLink("打开班级作业") { ClassesView() }
        case "study": NavigationLink("打开此学习计划") { NotebookWorkspace(providedStore:model.store,initialPlanID:task.familyText("resource_id")) }
        default:
          action("打开实际学习资源") {
            let id = task.familyText("resource_id")
            if task.familyText("kind") == "self_check" {
              model.tab = "checks"; model.fields["check_id"] = id
              try await model.load("/learning/checks/\(id)")
            } else {
              try await model.load("/study/plans/\(id)")
            }
          }
        }
      }
      private var teacherSharing: some View {
        Group {
          Section("主动选择单次作答共享") {
            Text("仅共享给实际同班在职教师，不开放整个账号。由服务端校验，不把自评或导入反馈标成教师反馈。")
            input("share_work", "要共享的作答 UUID", model.v("work_id"))
            input("share_teacher", "教师账号 UUID（从真实班级确认）")
            input("share_class", "班级 UUID")
            action("从我的真实班级选择") {
              try await model.load("/classes")
              knownClasses = (model.data["items"]?.familyRows ?? []).filter { $0["archived"] != .bool(true) }
            }
            ForEach(Array(knownClasses.enumerated()), id: \.offset) { _, item in
              action("选择班级 \(item.familyText("name"))") {
                model.fields["share_class"] = item.familyText("id")
                model.fields.removeValue(forKey:"share_teacher"); model.fields.removeValue(forKey:"share_confirm")
                knownTeachers = []
                try await model.load("/classes/\(item.familyText("id"))/members?role=teacher")
                knownTeachers = (model.data["items"]?.familyRows ?? []).filter { $0.familyText("role") == "teacher" }
                try model.save()
              }
            }
            ForEach(Array(knownTeachers.enumerated()), id: \.offset) { _, item in
              action("选择班级教师 \(item.familyText("nickname"))") {
                model.fields["share_teacher"] = item.familyText("user_id")
                model.fields.removeValue(forKey:"share_confirm"); try model.save()
              }
            }
            Text("若成员名单不可见，可填入已从真实班级确认的账号与班级 UUID；仍需服务端校验。")
            toggle("share_confirm", "我主动同意仅共享此作答给所选班级教师")
            action("明确共享此作答") {
              guard pendingShare != nil || model.b("share_confirm") == .bool(true) else { throw NotebookInput.InputError.invalid("主动确认共享") }
              if pendingShare == nil { pendingShare = [
                "id": model.id("teacher_share_id"), "work_id": model.s("share_work",model.v("work_id")),
                "teacher_id": model.s("share_teacher"), "class_id": model.s("share_class"),
              ] }
              try await model.online("/learning/teacher-shares", "POST", pendingShare!)
              pendingShare = nil
              model.fields.removeValue(forKey: "teacher_share_id"); model.fields.removeValue(forKey: "share_confirm"); try model.save()
            }
            if pendingShare != nil {
              Text("请求未确认，重试发送原 UUID 与原目标。服务端可能已保存。")
              action("明确放弃本页待确认共享（不撤销服务端）") {
                pendingShare = nil; model.fields.removeValue(forKey:"teacher_share_id"); model.fields.removeValue(forKey:"share_confirm"); try model.save()
              }
            }
            action("刷新我的共享") { try await model.load("/learning/teacher-shares") }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
              if item["teacher_id"] != nil {
                Text("作答 \(item.familyText("work_id")) → 教师 \(item.familyText("teacher_id")) · 班级 \(item.familyText("class_id"))")
                if item["revoked"] != .bool(true) {
                  action("撤销并刷新") {
                    try await model.online("/learning/teacher-shares/\(item.familyText("id"))", "DELETE")
                    try await model.load("/learning/teacher-shares")
                  }
                } else { Text("已撤销") }
              }
            }
          }
          Section("教师：仅获授权的作答") {
            action("刷新获授权的作答") { try await model.load("/learning/teacher-reviews") }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
              if item["teacher_role"] != nil {
                action("学生 \(item.familyText("learner_id")) · 班级 \(item.familyText("class_id")) · \(item.familyText("teacher_role"))") {
                  model.fields["teacher_review_id"] = item.familyText("id")
                  try await model.load("/learning/teacher-reviews/\(item.familyText("id"))"); try model.save()
                }
              }
            }
            if let work = model.data["work"] {
              Text("学生明确共享的作答：\(work.familyText("answer"))")
              ForEach(Array((work["steps"]?.familyRows ?? []).enumerated()), id: \.offset) { _, step in
                Text("\(step.familyText("id")): \(step.familyText("text"))")
              }
            }
            ForEach(Array((model.data["feedback"]?.familyRows ?? []).enumerated()), id: \.offset) { _, f in
              Text("\(f.familyText("comment")) · 来源 \(f.familyText("source")) · 操作者 \(f.familyText("author_id"))")
            }
            input("teacher_review_id", "已授权共享 UUID")
            input("teacher_step", "步骤 UUID（可选）")
            input("teacher_comment", "教师反馈")
            input("teacher_earned", "得分（可选）"); input("teacher_max", "满分（可选）")
            action("教师：发送真实评阅反馈") {
              var body: [String: JSONValue] = ["feedback_id":model.id("teacher_feedback_id"),"comment":model.s("teacher_comment")]
              if !model.v("teacher_step").isEmpty { body["step_id"] = model.s("teacher_step") }
              if !model.v("teacher_earned").isEmpty { body["earned_score"] = try model.n("teacher_earned") }
              if !model.v("teacher_max").isEmpty { body["max_score"] = try model.n("teacher_max") }
              try await model.write("/learning/teacher-reviews/\(model.v("teacher_review_id"))/feedback", body)
              model.fields.removeValue(forKey: "teacher_feedback_id"); try model.save()
              try await model.load("/learning/teacher-reviews/\(model.v("teacher_review_id"))")
            }
          }
        }
      }
      private func contentBody() throws -> [String: JSONValue] {
        var body: [String: JSONValue] = [
          "id":model.v("content_edit_id").isEmpty ? model.id("content_new_id") : model.s("content_edit_id"),
          "kp_id":try model.n("content_kp_id"),
        ]
        for key in ["title","explanation","worked_example","practice_prompt","practice_answer","source_title","license","change_note"] {
          body[key] = model.s("content_\(key)", key == "license" ? "original" : "")
        }
        if !model.v("content_source_url").isEmpty { body["source_url"] = model.s("content_source_url") }
        if !model.v("content_edit_id").isEmpty { body["base_revision"] = try model.n("content_revision") }
        return body
      }
      private var governance: some View {
        Group {
          Section("内容草稿 / 审核 / 真实覆盖") {
            Text("只展示实际草稿、审核与发布情况，不保证教材完整或教师资质。许可为作者声明，不代表版权已自动核验。")
            input("content_kp_id", "知识点 ID")
            choice("content_scope", "内容范围", model.canReview ? ["published","mine","review"] : ["published","mine"], "mine")
            action("读取内容 / 个人草稿") {
              try await model.load("/knowledge/content?scope=\(model.v("content_scope","mine"))\(model.v("content_kp_id").isEmpty ? "" : "&kp_id=\(model.v("content_kp_id"))")")
            }
            if model.canReview { action("审核员：读取待审内容") { try await model.load("/knowledge/content?scope=review") } }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
              if item["revision"] != nil, item["id"] != nil {
                action("\(item.familyText("title")) · \(item.familyText("status")) · 版本 \(item.familyText("revision"))") {
                  model.fields["content_edit_id"] = item.familyText("id"); model.fields["content_revision"] = item.familyText("revision")
                  model.fields["content_author_id"] = item.familyText("author_id")
                  for key in ["kp_id","title","explanation","worked_example","practice_prompt","practice_answer","source_title","source_url","license","change_note"] {
                    model.fields["content_\(key)"] = item.familyText(key)
                  }
                  try model.save()
                }
              }
            }
            action("开始新草稿（保留已排队请求）") {
              model.fields = model.fields.filter { !$0.key.hasPrefix("content_") || ["content_kp_id","content_scope"].contains($0.key) }; try model.save()
            }
            ForEach(["title","explanation","worked_example","practice_prompt","practice_answer","source_title","source_url","change_note"], id: \.self) { key in
              input("content_\(key)", ["title":"标题","explanation":"解释","worked_example":"例题讲解","practice_prompt":"练习题","practice_answer":"练习参考答案","source_title":"来源标题","source_url":"来源 URL（可选）","change_note":"修改说明"][key]!)
            }
            choice("content_license", "声明许可", ["original","cc_by","cc_by_sa","permission","public_domain","reference_only"], "original")
            Text("当前草稿 \(model.v("content_edit_id")) · 基础版本 \(model.v("content_revision"))")
            action("保存草稿（保留版本冲突）") {
              let edit = model.v("content_edit_id")
              try await model.write("/knowledge/content\(edit.isEmpty ? "" : "/\(edit)")", try contentBody(), edit.isEmpty ? "POST" : "PUT")
              model.fields["content_edit_id"] = model.data.familyText("id")
              model.fields["content_revision"] = model.data.familyText("revision"); try model.save()
            }
          }
          if !model.v("content_edit_id").isEmpty {
            Section("版本工作流") {
              action("提交审核") { try await model.write("/knowledge/content/\(model.v("content_edit_id"))/submit", ["base_revision":try model.n("content_revision")]) }
              action("查看版本历史") { try await model.load("/knowledge/content/\(model.v("content_edit_id"))/history") }
              if model.canReview && model.v("content_author_id") != String(model.store.scope.split(separator:"|").last ?? "") {
                input("content_review_comment","审核说明")
                ForEach(["approve","request_changes"], id: \.self) { decision in
                  action(decision == "approve" ? "审核通过（不可自审）" : "请求修改") {
                    try await model.write("/knowledge/content/\(model.v("content_edit_id"))/review", ["base_revision":try model.n("content_revision"),"decision":.string(decision),"comment":model.s("content_review_comment")])
                  }
                }
                action("发布（不可发布自己的内容）") { try await model.write("/knowledge/content/\(model.v("content_edit_id"))/publish", ["base_revision":try model.n("content_revision")]) }
                input("content_target_revision","回滚目标版本"); input("content_rollback_reason","回滚原因")
                action("回滚到指定版本") { try await model.write("/knowledge/content/\(model.v("content_edit_id"))/rollback", ["base_revision":try model.n("content_revision"),"target_revision":try model.n("content_target_revision"),"reason":model.s("content_rollback_reason")]) }
              }
              if model.canReview || model.v("content_author_id") == String(model.store.scope.split(separator:"|").last ?? "") {
                input("content_withdraw_reason","撤回公开内容的原因")
                action("撤回公开课程（历史保留，重发须重新审核）") {
                  try await model.write("/knowledge/content/\(model.v("content_edit_id"))/withdraw",
                    ["base_revision":try model.n("content_revision"),"reason":model.s("content_withdraw_reason")])
                }
              }
            }
          }
          Section("覆盖与更正") {
            input("coverage_curriculum","课程 ID（可选）"); input("coverage_stage","学段（可选）")
            action("读取真实覆盖与缺口") { try await model.load("/knowledge/coverage?curriculum_id=\(model.v("coverage_curriculum"))&stage=\(model.v("coverage_stage"))") }
            input("content_issue_reason","内容问题 / 更正原因")
            action("报告更正") {
              var body: [String: JSONValue] = ["id":model.id("content_issue_id"),"reason":model.s("content_issue_reason")]
              if !model.v("content_edit_id").isEmpty { body["content_id"] = model.s("content_edit_id") }
              if model.v("content_edit_id").isEmpty, !model.v("content_kp_id").isEmpty { body["kp_id"] = try model.n("content_kp_id") }
              try await model.write("/knowledge/content/issues",body)
              model.fields.removeValue(forKey:"content_issue_id"); try model.save()
            }
            action("查看内容问题") { try await model.load("/knowledge/content/issues") }
            ForEach(Array(items.enumerated()), id: \.offset) { _, issue in
              if issue["reason"] != nil {
                Text("\(issue.familyText("reason")) · \(issue.familyText("status")) · \(issue.familyText("response"))")
                if model.canReview {
                  action("选择处理此问题（版本 \(issue.familyText("updated_at"))）") {
                    model.fields["issue_id"] = issue.familyText("id"); model.fields["issue_base"] = issue.familyText("updated_at"); try model.save()
                  }
                }
              }
            }
            if model.canReview {
              choice("issue_status","问题处理",["open","resolved","dismissed"],"open")
              input("issue_response","处理答复")
              action("审核员：保存问题处理") {
                try await model.write("/knowledge/content/issues/\(model.v("issue_id"))", ["base_updated_at":model.s("issue_base"),"status":model.s("issue_status","open"),"response":model.s("issue_response")], "PUT")
              }
            }
            ReportFacts(value:model.data)
          }
        }
      }
  var body: some View {
    Form {
      workspaceSections
      if let cursor = model.data["next_cursor"]?.stringValue, !cursor.isEmpty {
        action("读取列表下一页") {
          var components = URLComponents(string: model.lastPath)!
          components.queryItems = (components.queryItems ?? []).filter { $0.name != "cursor" } + [URLQueryItem(name:"cursor",value:cursor)]
          try await model.load(components.string!)
        }
      }
      if let before = model.data["next_before_revision"]?.intValue {
        action("读取更早版本") { try await model.load("/knowledge/content/\(model.v("content_edit_id"))/history?before_revision=\(before)") }
      }
      if model.data != .object([:]), model.b("compact_mode",true) == .bool(false) {
        Section("服务端记录 / 评分来源 / 缺题与证据明细") {
          Text(safeDisplay(model.data).pretty).textSelection(.enabled)
        }
      }
    }
    .navigationTitle("整卷 · 过程 · 检查 · 学习")
    .sheet(isPresented: Binding(get: { focus != nil }, set: { if !$0 { focus = nil } })) {
      if let focus {
        NavigationStack {
          FocusView(session: focus)
            .toolbar { Button("返回学习（会话继续）") { self.focus = nil } }
        }
      }
    }
    .sheet(isPresented: Binding(get: { analytics != nil }, set: {
      if !$0 { analytics?.invalidate(); analytics = nil }
    })) {
      if let analytics {
        NavigationStack {
          AnalyticsView(session: analytics, openSource: { kind, id in
            let path = try AnalyticsSession.sourcePath(kind: kind, id: id)
            if kind == "mistake" {
              analytics.invalidate()
              self.analytics = nil
              analyticsMistakeID = id
              return
            }
            switch kind {
            case "work": model.tab = "works"; model.fields["work_id"] = id
            case "check": model.tab = "checks"; model.fields["check_id"] = id
            case "daily": model.tab = "daily"
            default: model.tab = "materials"; model.fields["mistake_id"] = id
            }
            if kind == "daily" {
              let date = model.v("daily_date", Date().ISO8601Format().prefix(10).description)
              let zone = model.v("daily_zone", "Asia/Shanghai").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
              try await model.load("/learning/daily?date=\(date)&time_zone=\(zone)&minutes=\(model.v("daily_minutes","30"))")
            } else {
              try await model.load(path)
            }
            self.analytics = nil
          })
          .toolbar { Button("关闭") { analytics.invalidate(); self.analytics = nil } }
        }
      }
    }
    .navigationDestination(isPresented: Binding(get: { analyticsMistakeID != nil }, set: {
      if !$0 { analyticsMistakeID = nil }
    })) {
      NotebookWorkspace(mistakeID: analyticsMistakeID, providedStore: model.store)
    }
    .task { model.run { try await model.replay() } }
    .onChange(of: model.tab) { _ in
      model.data = .object([:])
      model.revealed = false
      try? model.save()
    }
    .onChange(of: scenePhase) { phase in
      if phase == .active { model.run { try await model.replay() } }
    }
    .fileImporter(isPresented: $selectingImage, allowedContentTypes: [.image]) { result in
      do {
        let url = try result.get()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let ext = url.pathExtension.lowercased() == "jpeg" ? "jpg" : url.pathExtension.lowercased()
        guard !data.isEmpty, data.count <= 5 * 1024 * 1024,
          ["jpg", "png", "webp", "heic"].contains(ext)
        else {
          throw NotebookInput.InputError.invalid("请选择 ≤5 MB 的 JPG / PNG / WebP / HEIC 图片")
        }
        model.fields["work_upload_base64"] = data.base64EncodedString()
        model.fields["work_upload_ext"] = ext
        try model.save()
      } catch { model.error = "图片选择失败，已有输入保留：\(error.localizedDescription)" }
    }
  }
  private func safeDisplay(_ value: JSONValue) -> JSONValue {
    guard model.tab == "materials", !model.revealed else { return value }
    switch value {
    case .object(let fields):
      return .object(fields.filter { $0.key != "practice_answer" }.mapValues(safeDisplay))
    case .array(let values): return .array(values.map(safeDisplay))
    default: return value
    }
  }
  private var paper: some View {
    Group {
      Section("整卷与作业：正确题、漏答题均保留，不自动生成错题") {
        action("读取整卷列表") { try await model.load("/learning/papers") }
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          action("打开 \(item["name"]?.display ?? "") · \(item["occurred_on"]?.display ?? "")") {
            try await model.openPaper(item["id"]?.stringValue ?? "")
          }
        }
        input("paper_name", "整卷 / 作业名称")
        input("paper_subject_id", "学科 ID", "1")
        choice("paper_kind", "类型", ["homework", "exam"], "homework")
        input(
          "paper_occurred_on", "日期 YYYY-MM-DD",
          String(ISO8601DateFormatter().string(from: Date()).prefix(10)))
        input("paper_source_title", "来源")
        input("paper_materials", "全卷共享材料", lines: true)
        Text(
          "共 \(model.count) 题 · 未录入题干 \((0..<model.count).filter { model.v("q\($0)_stem_text").isEmpty }.count) · 未登记得分 \((0..<model.count).filter { model.v("q\($0)_earned_score").isEmpty }.count)"
        )
      }
      ForEach(0..<model.count, id: \.self) { i in
        Section("第 \(i + 1) 题") {
          input("q\(i)_number", "题号", "\(i + 1)")
          input("q\(i)_stem_text", "题干", lines: true)
          input("q\(i)_material", "本题材料", lines: true)
          input("q\(i)_max_score", "满分", "0")
          input("q\(i)_earned_score", "得分（空白=尚未评分）")
          input("q\(i)_answer", "原作答 / 正确题作答", lines: true)
          input("q\(i)_analysis", "分析", lines: true)
          input("q\(i)_original_location", "原卷位置")
          input("q\(i)_mistake_id", "关联本人错题 UUID（可空）")
          toggle("q\(i)_omitted", "此题漏答")
        }
      }
      Section {
        action("添加一题") {
          model.count += 1
          try model.save()
        }
        action("保存整卷 / 更新当前版本（可离线待发送）") {
          let edit = model.v("paper_edit_id")
          try await model.write(
            "/learning/papers" + (edit.isEmpty ? "" : "/\(edit)"),
            model.paperBody(), edit.isEmpty ? "POST" : "PUT")
        }
        action("新建另一份整卷（保留本页输入）") {
          model.fields.removeValue(forKey: "paper_edit_id")
          model.fields.removeValue(forKey: "paper_new_id")
          for i in 0..<model.count { model.fields.removeValue(forKey: "q\(i)_id") }
          try model.save()
        }
      }
    }
  }
  private var work: some View {
    Group {
      Section("追加不可变作答历史") {
        action("开始下一次作答（保留待发送历史）") {
          model.fields.removeValue(forKey: "work_new_id")
          model.fields = model.fields.filter { !$0.key.hasPrefix("step_") }
          try model.save()
        }
        input("mistake_id", "错题 UUID（详情自动填入）")
        input("work_paper", "或整卷 UUID")
        input("work_question", "整卷题目 UUID")
        input("work_answer", "本次最终作答", lines: true)
        choice(
          "work_status", "猜对也选 guessed；不会选 unable",
          ["answered", "guessed", "uncertain", "unable", "slow"], "uncertain")
        input("work_confidence", "信心 0–100", "0")
        input("work_duration", "耗时秒 0–86400", "0")
        toggle("work_independent", "独立作答", true)
        toggle("work_hints", "使用提示")
        input("work_steps", "过程（每行一步）", lines: true)
        input("work_images", "已上传图片对象引用（每行对应一步，可空；不是 OCR）", lines: true)
        input("work_upload_step", "为第几步添加图片", "1")
        Button("选择步骤图片（复制到本机草稿，≤5 MB）") { selectingImage = true }
          .disabled(model.busy)
        if !model.v("work_upload_base64").isEmpty {
          Text("图片已复制到本机草稿；二进制不会自动进入待发送队列。")
          action("明确上传选择图片 / 在线重试") {
            try await model.checkAccount()
            guard let bytes = Data(base64Encoded: model.v("work_upload_base64")),
              let step = Int(model.v("work_upload_step", "1")), (1...100).contains(step)
            else {
              throw NotebookInput.InputError.invalid("步骤 1–100 / 图片")
            }
            let ext = model.v("work_upload_ext")
            let object = try await env.capture.uploadImage(
              data: bytes, fileExt: ext,
              contentType: ext == "jpg" ? "image/jpeg" : "image/\(ext)")
            try await model.checkAccount()
            var images = model.v("work_images").components(separatedBy: "\n")
            while images.count < step { images.append("") }
            images[step - 1] = object
            model.fields["work_images"] = images.joined(separator: "\n")
            model.fields.removeValue(forKey: "work_upload_base64")
            try model.save()
          }
        }
        action("追加作答") { try await model.write("/learning/works", model.workBody()) }
        action("读取作答历史") {
          try await model.load(
            "/learning/works"
              + (model.v("mistake_id").isEmpty ? "" : "?mistake_id=\(model.v("mistake_id"))"))
        }
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          action("打开 \(item["status"]?.display ?? "") · \(item["created_at"]?.display ?? "") · \(item["independent"] == .bool(false) ? "非独立 / 协助记录" : "本人记录")") {
            model.fields["work_id"] = item["id"]?.stringValue
            try await model.load("/learning/works/\(model.v("work_id"))")
            try model.save()
          }
        }
        input("work_id", "作答 UUID")
        action("打开作答与逐步反馈") { try await model.load("/learning/works/\(model.v("work_id"))") }
        if model.data["independent"] == .bool(false) { Text("此记录非独立作答，不应当作本人自主完成的掌握证据。") }
        if let audit = model.data["restored_coordination_audit"]?.familyRows, !audit.isEmpty {
          Text("备份协作审计 \(audit.count) 条：backup_unverified，未认证；不会恢复教师共享、家长授权或自动接受提议。")
        }
        ForEach(Array((model.data["coordination_history"]?.familyRows ?? []).enumerated()), id: \.offset) { _, item in
          Text("协作来源 \(item.familyText("kind")) · 实际操作者 \(item.familyText("actor_id")) · 协助 \(item.familyText("assistance"))")
          if item.familyText("kind") == "companion" { Text("家长陪伴，independent:false；不是学习者独立作答。") }
        }
        ForEach(Array((model.data["steps"]?.notebookItems ?? []).enumerated()), id: \.offset) {
          _, step in
          Text("步骤：\(step["text"]?.display ?? "")\n图片：\(step["images"]?.pretty ?? "[]")")
          action("为此步骤添加本人反馈") {
            model.fields["step_id"] = step["id"]?.stringValue
            try model.save()
          }
        }
        ForEach(Array((model.data["feedback"]?.notebookItems ?? []).enumerated()), id: \.offset) {
          _, item in
          Text(
            "反馈：\(item["comment"]?.display ?? "") · 来源 \(item["source"]?.display ?? "") · 已认证 \(item["verified"]?.display ?? "否")"
          )
        }
        ForEach(
          Array((model.data["review_requests"]?.notebookItems ?? []).enumerated()), id: \.offset
        ) { _, item in
          Text(
            "复核记录：\(item["reason"]?.display ?? "") · \(item["action"]?.display ?? "") · \(item["resolution"]?.display ?? "")（本人记录）"
          )
          if item["action"] == .string("request")
            && !(model.data["review_requests"]?.notebookItems ?? []).contains(where: {
              $0["request_id"] == item["request_id"] && $0["action"] == .string("resolve")
            })
          {
            action("准备记录此复核的解决说明") {
              model.fields["review_request_id"] = item["request_id"]?.stringValue
              model.fields["review_action"] = "resolve"
              try model.save()
            }
          }
        }
      }
      Section("本人逐步自评；不是教师确认。复核仅请求，不表示已答复") {
        input("step_id", "步骤 UUID（从历史复制）")
        action("开始新的逐步反馈（保留待发送历史）") {
          model.fields.removeValue(forKey: "feedback_id")
          try model.save()
        }
        input("feedback_comment", "自评说明", lines: true)
        choice("feedback_correct", "本步是否正确", ["unknown", "true", "false"], "unknown")
        input("feedback_earned", "得分（可空）")
        input("feedback_max", "满分（可空）")
        action("追加本人逐步反馈") {
          try await model.write(
            "/learning/works/\(model.v("work_id"))/feedback",
            [
              "feedback_id": model.id("feedback_id"), "step_id": model.s("step_id"),
              "comment": model.s("feedback_comment"),
              "is_correct": model.v("feedback_correct", "unknown") == "unknown"
                ? .null : model.b("feedback_correct"),
              "earned_score": try model.optionalNumber("feedback_earned"),
              "max_score": try model.optionalNumber("feedback_max"),
              "source": .string("self_reported"),
            ])
        }
        input("review_reason", "复核原因", lines: true)
        action("开始新的复核请求（保留待发送历史）") {
          model.fields.removeValue(forKey: "request_id")
          model.fields.removeValue(forKey: "review_request_id")
          model.fields["review_action"] = "request"
          try model.save()
        }
        input("review_feedback", "反馈 UUID（可空）")
        choice("review_action", "请求 / 本人解决记录", ["request", "resolve"], "request")
        input("review_request_id", "解决已有请求 UUID（申请新请求时留空）")
        input("review_resolution", "解决说明")
        action("记录复核请求 / 解决") {
          var body: [String: JSONValue] = [
            "request_id": model.v("review_request_id").isEmpty
              ? model.id("request_id") : model.s("review_request_id"),
            "reason": model.s("review_reason"), "action": model.s("review_action", "request"),
            "resolution": model.s("review_resolution"),
          ]
          if !model.v("review_feedback").isEmpty {
            body["feedback_id"] = model.s("review_feedback")
          }
          try await model.write("/learning/works/\(model.v("work_id"))/review-requests", body)
        }
      }
    }
  }
  private var checks: some View {
    Section("迁移 / 延迟检查：客观核对或本人自评，不自动提升掌握度") {
      input("mistake_id", "原错题 UUID")
      choice("check_kind", "类型", ["transfer", "delayed"], "transfer")
      input("check_delay", "延迟天数 1–30", "7")
      Text("仅使用未见过的已审核新变式。题池为空时服务端请求新题；generating 请稍后刷新，failed 会显示失败。延迟检查到期前不展示题目。")
      Text("混合自测：从下列不同原错题的检查中逐题打开；保留 transfer / delayed 区分。")
      action("安排检查") {
        try await model.write(
          "/learning/checks",
          [
            "id": model.id("check_new_id"), "mistake_id": model.s("mistake_id"),
            "kind": model.s("check_kind", "transfer"),
            "delay_days": try model.n("check_delay", "7"),
          ])
      }
      action("读取检查列表") { try await model.load("/learning/checks") }
      ForEach(Array(items.enumerated()), id: \.offset) { _, item in
        action(
          "\(item["kind"]?.display ?? "") · \(item["status"]?.display ?? "") · 原题 \(item["mistake_id"]?.display ?? "") · 到期 \(item["available_at"]?.display ?? "")"
        ) {
          model.fields["check_id"] = item["id"]?.stringValue
          try await model.load("/learning/checks/\(model.v("check_id"))")
          try model.save()
        }
      }
      input("check_id", "检查 UUID")
      action("刷新当前检查的生成状态（同一 UUID，不新建）") {
        try await model.load("/learning/checks/\(model.v("check_id"))")
      }
      if model.data["status"] == .string("generating") { Text("正在生成新检查题，请稍后点击下方刷新。") }
      if model.data["status"] == .string("generation_failed") {
        Text("生成失败：\(model.data["message"]?.display ?? "")")
      }
      if let problem = model.data["problem"] {
        Text(problem["stem_text"]?.display ?? problem["stem_latex"]?.display ?? "")
        Text(problem["options"]?.pretty ?? "")
      }
      action("读取检查题目（不揭晓）") { try await model.load("/learning/checks/\(model.v("check_id"))") }
      input("check_answer", "本次作答", lines: true)
      toggle("check_independent", "独立完成", true)
      toggle("check_hints", "使用提示")
      choice("check_correct", "自由文本自评（非认证）", ["unknown", "true", "false"], "unknown")
      action("提交检查") {
        guard model.data["id"]?.stringValue == model.v("check_id"),
          model.data["status"] == .string("ready")
        else {
          throw NotebookInput.InputError.invalid("请先刷新并打开已就绪检查；生成中或未到期不可开始")
        }
        try await model.write(
          "/learning/checks/\(model.v("check_id"))/submit",
          [
            "submission_id": model.id("submission_id:\(model.v("check_id"))"),
            "answer": model.s("check_answer"),
            "independent": model.b("check_independent", true), "hints_used": model.b("check_hints"),
            "self_correct": model.v("check_correct", "unknown") == "unknown"
              ? .null : model.b("check_correct"),
          ])
      }
      action("明确揭晓答案（失去独立证据资格）") {
        try await model.checkAccount()
        model.data = try await model.service.scopedNotebookRequest(
          path: "/learning/checks/\(model.v("check_id"))/reveal", method: "POST",
          body: .object([:]), scope: model.store.scope)
      }
      action("读取原题学习证据") { try await model.load("/mistakes/\(model.v("mistake_id"))/evidence") }
    }
  }
  private func reviewedLessons(_ kp: JSONValue) -> some View {
    Group {
      Text("已发布补学课程：\(kp.familyText("reviewed_lessons_status"))（配置审核员批准，不代表法定教师资质）")
      ForEach(Array((kp["reviewed_lessons"]?.familyRows ?? []).enumerated()), id: \.offset) { _, lesson in
        Text("\(lesson.familyText("title")) · 发布版本 \(lesson.familyText("revision"))").font(.headline)
        Text("\(lesson.familyText("explanation"))\n\(lesson.familyText("worked_example"))\n练习：\(lesson.familyText("practice_prompt"))")
        MaterialSpeechView(sources:["此课程说明":lesson.familyText("explanation"),"此课程例题":lesson.familyText("worked_example")],
          sameAccount:{await model.service.notebookScope()==model.store.scope})
        Text("来源 \(lesson.familyText("source_title")) · 许可声明 \(lesson.familyText("license")) · \(lesson.familyText("source_url"))").font(.caption)
        if model.revealed { Text("参考答案：\(lesson.familyText("practice_answer"))") }
        else { action("明确查看此课程参考答案") { model.revealed = true } }
      }
      action("查看 / 贡献此知识点内容") {
        model.fields["content_kp_id"] = kp.familyText("kp_id").isEmpty ? kp.familyText("id") : kp.familyText("kp_id")
        model.fields["content_scope"] = "published"
        model.tab = "content"
        try await model.load("/knowledge/content?scope=published&kp_id=\(model.v("content_kp_id"))")
        try model.save()
      }
    }
  }
  private var materials: some View {
    Group {
      Section("补救路径与实际可用解释，不编造缺失课程") {
        input("mistake_id", "原错题 UUID")
        action("读取已确认知识点与已审核前置知识") {
          try await model.load("/mistakes/\(model.v("mistake_id"))/remediation")
        }
        ForEach(
          Array((model.data["knowledge_points"]?.notebookItems ?? []).enumerated()), id: \.offset
        ) { _, kp in
          Text(
            "\(kp["name"]?.display ?? "")\n\(kp["summary"]?.display ?? "")\n\(kp["detail"]?.display ?? "")"
          )
          reviewedLessons(kp)
          ForEach(Array((kp["prerequisites"]?.notebookItems ?? []).enumerated()), id: \.offset) {
            _, pre in
            Text(
              "先修：\(pre["name"]?.display ?? "")\n\(pre["summary"]?.display ?? "")\n\(pre["detail"]?.display ?? "")"
            )
            reviewedLessons(pre)
          }
          ForEach(Array((kp["materials"]?.notebookItems ?? []).enumerated()), id: \.offset) {
            _, item in
            action("学习材料：\(item["title"]?.display ?? "")") {
              try await model.openMaterial(item["id"]?.stringValue ?? "")
            }
          }
        }
        action("读取个人补充材料") { try await model.load("/learning/materials") }
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          action("\(item["title"]?.display ?? "") · 完成 \(item["completed"]?.display ?? "")") {
            try await model.openMaterial(item["id"]?.stringValue ?? "")
          }
        }
      }
      Section("个人材料不是教师审核，完成不代表掌握") {
        input("material_kp_id", "知识点 ID")
        input("material_title", "个人材料标题")
        input("material_explanation", "解释", lines: true)
        input("material_worked_example", "例题讲解", lines: true)
        input("material_practice_prompt", "短练习", lines: true)
        if model.revealed {
          input("material_practice_answer", "练习答案", lines: true)
        } else {
          action("显示 / 编辑练习答案") { model.revealed = true }
        }
        input("material_source_title", "个人材料来源")
        action("保存个人补充材料") {
          let edit = model.v("material_edit_id")
          var body: [String: JSONValue] = [
            "id": edit.isEmpty ? model.id("material_new_id") : .string(edit),
            "kp_id": try model.n("material_kp_id"), "provenance": .string("personal_note"),
            "completed": model.b("material_completed"),
          ]
          for key in [
            "title", "explanation", "worked_example", "practice_prompt", "practice_answer",
            "source_title",
          ] {
            body[key] = model.s("material_\(key)")
          }
          if !edit.isEmpty { body["base_updated_at"] = model.s("material_base") }
          try await model.write(
            "/learning/materials" + (edit.isEmpty ? "" : "/\(edit)"), body,
            edit.isEmpty ? "POST" : "PUT")
        }
        action("标记已完成（不改变掌握度）") {
          try await model.write("/learning/materials/\(model.v("material_edit_id"))/complete", [:])
        }
        action("新建另一份个人材料") {
          model.fields.removeValue(forKey: "material_edit_id")
          model.fields["material_completed"] = "false"
          try model.save()
        }
        action("回到原错题检查") {
          model.tab = "checks"
          try model.save()
        }
      }
    }
  }
}
