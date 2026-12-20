import ExercitareClientCore
import SwiftUI

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

@MainActor
private final class AssistedLearningModel: ObservableObject {
  let send: AnalyticsSession.Send
  let sameAccount: @MainActor () async -> Bool
  @Published var fields: [String: String] = [:]
  @Published var sources: [JSONValue] = []
  @Published var rubric: [JSONValue] = []
  @Published var sourceData: JSONValue = .null
  @Published var tutor: JSONValue = .null
  @Published var assessment: JSONValue = .null
  @Published var preview: JSONValue = .null
  @Published var list: JSONValue = .null
  @Published var sourceChoices: [JSONValue] = []
  @Published var busy = false
  @Published var error = ""
  @Published var optIn = false
  @Published var external = false
  @Published var reveal = false
  @Published var confirmed = false
  @Published var kind = "mistake"
  @Published var mode = "handwritten"
  @Published var decision = "accepted"
  var previewKind = ""
  var generation = 0
  private var requestIDs: [String: String] = [:]
  func stableID(_ key: String) -> String {
    if let id = requestIDs[key] { return id }
    if requestIDs.count >= 100, let first = requestIDs.keys.first {
      requestIDs.removeValue(forKey: first)
    }
    let id = UUID().uuidString.lowercased()
    requestIDs[key] = id
    return id
  }
  func finishCreation(_ key: String) { requestIDs.removeValue(forKey: key) }
  init(
    send: @escaping AnalyticsSession.Send, sameAccount: @escaping @MainActor () async -> Bool,
    mistakeID: String?
  ) {
    self.send = send
    self.sameAccount = sameAccount
    fields["source_id"] = mistakeID ?? ""
  }
  func text(_ key: String) -> String { fields[key] ?? "" }
  func binding(_ key: String) -> Binding<String> {
    Binding(
      get: { self.text(key) },
      set: {
        self.fields[key] = $0
        self.resetPreview()
        if key == "transcript" { self.confirmed = false }
      })
  }
  func resetPreview() {
    preview = .null
    external = false
  }
  func clear() {
    requestIDs = [:]
    generation += 1
    fields = [:]
    sources = []
    rubric = []
    sourceData = .null
    tutor = .null
    assessment = .null
    preview = .null
    list = .null
    sourceChoices = []
    optIn = false
    external = false
    reveal = false
    confirmed = false
  }
  func request(_ path: String, _ method: String = "GET", _ body: [String: JSONValue]? = nil)
    async throws -> JSONValue
  {
    let token = generation
    guard await sameAccount() else {
      clear()
      throw NotebookInput.InputError.invalid("账号或环境已改变")
    }
    let value = try await send(path, method, body.map(JSONValue.object))
    guard await sameAccount(), token == generation else {
      clear()
      throw NotebookInput.InputError.invalid("账号或环境已改变")
    }
    return value
  }
  func run(_ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    error = ""
    Task { @MainActor in
      defer { busy = false }
      do { try await action() } catch { self.error = "请求未完成；请刷新后手动重试。不自动保存或外发敏感内容。" }
    }
  }
  func source() -> JSONValue {
    var value: [String: JSONValue] = [
      "kind": .string(kind), "id": .string(text("source_id")), "text": .string(text("excerpt")),
    ]
    if !text("question_id").isEmpty { value["question_id"] = .string(text("question_id")) }
    return .object(value)
  }
  func tutorPath(_ suffix: String = "") -> String {
    "/learning/tutor/sessions/\(tutor.familyText("id"))\(suffix)"
  }
  func assessmentPath(_ suffix: String = "") -> String {
    "/learning/assessments/\(assessment.familyText("id"))\(suffix)"
  }
}

struct AssistedLearningView: View {
  @StateObject private var model: AssistedLearningModel
  @Environment(\.scenePhase) private var scenePhase
  @State private var deletion = ""
  @State private var images: [String: Data] = [:]
  let loadImage: (@MainActor (String) async throws -> Data)?
  let onAssisted: @MainActor (String, String) -> Void
  init(
    send: @escaping AnalyticsSession.Send, sameAccount: @escaping @MainActor () async -> Bool,
    mistakeID: String?,
    loadImage: (@MainActor (String) async throws -> Data)? = nil,
    onAssisted: @escaping @MainActor (String, String) -> Void = { _, _ in }
  ) {
    self.loadImage = loadImage
    self.onAssisted = onAssisted
    _model = StateObject(
      wrappedValue: AssistedLearningModel(
        send: send, sameAccount: sameAccount, mistakeID: mistakeID))
  }
  private func input(_ key: String, _ label: String) -> some View {
    TextField(label, text: model.binding(key), axis: .vertical).disabled(model.busy)
  }
  private func action(_ label: String, _ body: @escaping @MainActor () async throws -> Void)
    -> some View
  {
    Button(label) { model.run(body) }.disabled(model.busy)
  }
  private func json(_ value: JSONValue) -> some View { Text(value.pretty).textSelection(.enabled) }
  private var visibleSource: JSONValue {
    if model.kind == "mistake" { return model.sourceData["content"] ?? model.sourceData }
    if model.kind == "paper", case .object(var value) = model.sourceData,
      let question = (model.sourceData["questions"]?.familyRows ?? []).first(where: {
        $0.familyText("id") == model.text("question_id")
      }),
      case .object(let fields) = question
    {
      value.merge(fields, uniquingKeysWith: { $1 })
      return .object(value)
    }
    return model.sourceData
  }
  private var safeSourceKeys: [String] {
    switch model.kind {
    case "mistake": return ["stem_text", "material", "images"]
    case "work": return ["answer", "steps"]
    case "paper": return ["materials", "stem_text", "material"]
    default: return ["title", "explanation", "practice_prompt"]
    }
  }
  @ViewBuilder private func image(_ data: Data) -> some View {
    #if os(iOS)
      if let image = UIImage(data: data) {
        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 300).accessibilityLabel(
          "本人错题原始证据")
      }
    #else
      if let image = NSImage(data: data) {
        Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 300).accessibilityLabel(
          "本人错题原始证据")
      }
    #endif
  }
  private var sourceSection: some View {
    Section("授权来源选择（不自动包含参考答案或图像）") {
      Picker("来源种类", selection: $model.kind) {
        ForEach(["mistake", "work", "paper", "lesson"], id: \.self) { Text($0).tag($0) }
      }.onChange(of: model.kind) { _ in
        model.sourceData = .null
        model.resetPreview()
      }
      input("source_id", "本人获授权来源 UUID；评估仅本人错题")
      input("question_id", "试卷题目 UUID（仅 paper）")
      action("列出可选择的本人授权来源（最多20条）") {
        let paths = [
          "mistake": "/mistakes", "work": "/learning/works", "paper": "/learning/papers",
          "lesson": "/knowledge/content",
        ]
        let page = try await model.request(
          "\(paths[model.kind]!)?limit=20\(model.kind=="lesson" ? "&scope=published":"")")
        model.sourceChoices = page["items"]?.familyRows ?? []
      }
      ForEach(Array(model.sourceChoices.enumerated()), id: \.offset) { _, item in
        action("选择 \(item.familyText("id"))") {
          model.fields["source_id"] = item.familyText("id")
          model.sourceData = .null
          model.resetPreview()
        }
      }
      action("在线读取所选来源") {
        let paths = [
          "mistake": "/mistakes", "work": "/learning/works", "paper": "/learning/papers",
          "lesson": "/knowledge/content",
        ]
        guard UUID(uuidString: model.text("source_id")) != nil else {
          throw NotebookInput.InputError.invalid("来源 UUID")
        }
        model.sourceData = try await model.request(
          "\(paths[model.kind]!)/\(model.text("source_id"))")
        model.resetPreview()
      }
      ForEach(safeSourceKeys, id: \.self) { key in
        if let value = visibleSource[key] {
          Text(key)
          json(value)
        }
      }
      input("excerpt", "明确选择授权原文（最多4000字）")
      action("加入对话来源（最多4个 / 共8000字）") {
        guard model.sourceData != .null, !model.text("excerpt").isEmpty,
          model.text("excerpt").count <= 4000, model.sources.count < 4,
          model.sources.reduce(0, { $0 + $1.familyText("text").count })
            + model.text("excerpt").count <= 8000
        else { throw NotebookInput.InputError.invalid("来源 / 长度") }
        model.sources.append(model.source())
        model.resetPreview()
      }
      json(.array(model.sources))
      action("清空所选来源") {
        model.sources = []
        model.resetPreview()
      }
    }
  }
  private var tutorSection: some View {
    Section("本人多轮引导") {
      Toggle("本人明确选择使用 AI 引导（外发仍需逐次预览确认）", isOn: $model.optIn)
        .onChange(of: model.optIn) { _ in model.resetPreview() }
      action("创建本人引导对话") {
        guard model.optIn, !model.sources.isEmpty else {
          throw NotebookInput.InputError.invalid("先选择使用并添加来源")
        }
        let key = "create_tutor:\(JSONValue.array(model.sources).pretty)"
        model.tutor = try await model.request(
          "/learning/tutor/sessions", "POST",
          [
            "id": .string(model.stableID(key)), "sources": .array(model.sources),
            "opt_in": .bool(true),
          ])
        model.finishCreation(key)
        model.resetPreview()
      }
      action("读取本人对话历史") { model.list = try await model.request("/learning/tutor/sessions") }
      ForEach(Array((model.list["items"]?.familyRows ?? []).enumerated()), id: \.offset) {
        _, item in
        if item["mode"] == nil {
          action("打开 \(item.familyText("id"))") {
            model.tutor = try await model.request(
              "/learning/tutor/sessions/\(item.familyText("id"))")
            model.resetPreview()
          }
        }
      }
      if model.tutor != .null {
        Text("AI 辅助；最多20轮，90天保留，不计认证掌握")
        json(model.tutor)
        MaterialSpeechView(
          sources: Dictionary(
            uniqueKeysWithValues: (model.tutor["messages"]?.familyRows ?? []).enumerated()
              .compactMap { index, message in
                guard message["role"] == .string("assistant"),
                  let text = message["text"]?.stringValue
                else { return nil }
                return ("对话 \(index)", text)
              }), sameAccount: model.sameAccount)
        input("message", "本轮问题（最多2000字）")
        Toggle("本轮明确请求揭示答案（默认只引导）", isOn: $model.reveal)
          .onChange(of: model.reveal) { _ in model.resetPreview() }
        action("预览本轮完整外发载荷") {
          guard model.optIn else { throw NotebookInput.InputError.invalid("先由本人明确选择使用 AI 引导") }
          model.preview = try await model.request(
            model.tutorPath("/preview"), "POST",
            [
              "message": .string(model.text("message")), "reveal_answer": .bool(model.reveal),
            ])
          model.previewKind = "tutor"
          model.external = false
        }
        input("message_id", "需纠正 / 标记消息的 request UUID")
        input("correction", "纠正说明（最多2000字）")
        action("提交本人纠正") {
          _ = try await model.request(
            model.tutorPath("/feedback"), "POST",
            [
              "message_id": .string(model.text("message_id")), "kind": .string("correction"),
              "text": .string(model.text("correction")),
            ])
        }
        Button("删除当前对话", role: .destructive) { deletion = "tutor" }
      }
    }
  }
  private var assessmentSection: some View {
    Section("当前本人错题：暂定步骤评估 / 人工检查清单") {
      Text("原图只作为证据引用，不自动外发；先逐字核对 OCR。口述、实验、实践仅人工检查清单，不支持 AI 自动评分，不录音。")
      Picker("评估模式", selection: $model.mode) {
        ForEach(["handwritten", "oral", "lab", "practical"], id: \.self) { Text($0).tag($0) }
      }
      .onChange(of: model.mode) { _ in model.resetPreview() }
      action("创建本人错题暂定评估") {
        guard model.kind == "mistake", model.sourceData != .null, !model.text("excerpt").isEmpty
        else {
          throw NotebookInput.InputError.invalid("先读取本人错题并明确选择原文")
        }
        let key = "create_assessment:\(model.source().pretty):\(model.mode)"
        model.assessment = try await model.request(
          "/learning/assessments", "POST",
          [
            "id": .string(model.stableID(key)), "source": model.source(),
            "mode": .string(model.mode),
          ])
        model.finishCreation(key)
        model.fields["transcript"] =
          model.assessment["transcript"]?.stringValue ?? model.assessment["original_transcript"]?
          .stringValue ?? ""
        model.rubric = []
        model.confirmed = false
        model.resetPreview()
      }
      action("读取本人评估列表") { model.list = try await model.request("/learning/assessments") }
      ForEach(Array((model.list["items"]?.familyRows ?? []).enumerated()), id: \.offset) {
        _, item in
        if item["mode"] != nil {
          action("打开评估 \(item.familyText("id"))") {
            model.assessment = try await model.request(
              "/learning/assessments/\(item.familyText("id"))")
            model.fields["transcript"] = model.assessment["transcript"]?.stringValue ?? ""
            model.rubric = model.assessment["rubric"]?.familyRows ?? []
            model.confirmed = false
            model.resetPreview()
          }
        }
      }
      if model.assessment != .null {
        Text("AI 暂定逐步分数、引用、不确定性、未知 / 不支持项与本人手动决定分开显示；不是认证。")
        Text("OCR 可能来自模拟 / 未知供应商，手写能力未经验证；无完成的 OCR 时必须本人录入，人工输入不是识别结果。")
        json(model.assessment)
        ForEach(model.assessment["images"]?.familyRows.compactMap(\.stringValue) ?? [], id: \.self)
        { reference in
          Text("本人原始图像 \(reference)；不会发送给模型")
          if let data = images[reference] {
            image(data)
          } else {
            action("明确读取受保护原始图像") {
              let token = model.generation
              if let data = try await loadImage?(reference), token == model.generation,
                await model.sameAccount()
              {
                images[reference] = data
              }
            }
          }
        }
        input("transcript", "可编辑 OCR / 本人文字（最多12000字）；先对照原始图像")
        Toggle("我已逐字核对原始证据", isOn: $model.confirmed)
        action("提交本人确认文字") {
          guard model.confirmed else { throw NotebookInput.InputError.invalid("需核对文字") }
          model.assessment = try await model.request(
            model.assessmentPath("/transcription"), "POST",
            [
              "text": .string(model.text("transcript")), "confirmed": .bool(true),
            ])
          model.resetPreview()
        }
        input("criterion", "用户声明的步骤标准 / 检查项")
        input("max_points", "此项满分（0–1000）")
        action("加入评分步骤（最多30项）") {
          guard model.rubric.count < 30, let points = Double(model.text("max_points")),
            points.isFinite,
            (0...1000).contains(points), !model.text("criterion").isEmpty
          else { throw NotebookInput.InputError.invalid("评分标准") }
          model.rubric.append(
            .object([
              "id": .string(UUID().uuidString.lowercased()),
              "criterion": .string(model.text("criterion")), "max_points": .number(points),
            ]))
          model.resetPreview()
        }
        json(.array(model.rubric))
        action("保存用户声明量规") {
          model.assessment = try await model.request(
            model.assessmentPath("/rubric"), "POST",
            [
              "steps": .array(model.rubric), "declaration": .string("user_declared"),
            ])
          model.resetPreview()
        }
        if model.assessment["mode"] == .string("handwritten") {
          action("预览 AI 暂定评分完整载荷") {
            guard model.confirmed,
              model.text("transcript") == model.assessment.familyText("transcript")
            else {
              throw NotebookInput.InputError.invalid("先核对并提交当前文字")
            }
            model.preview = try await model.request(model.assessmentPath("/preview"), "POST", [:])
            model.previewKind = "assessment"
            model.external = false
          }
        }
        input("assessment_feedback", "对暂定评估的纠正 / 问题")
        action("提交评估反馈") {
          _ = try await model.request(
            model.assessmentPath("/feedback"), "POST",
            ["text": .string(model.text("assessment_feedback"))])
        }
        Picker("本人手动复核决定", selection: $model.decision) {
          ForEach(["accepted", "rejected", "revised"], id: \.self) { Text($0).tag($0) }
        }
        input("manual_note", "本人手动说明（不是教师 / 专家认证）")
        ForEach(Array(model.rubric.enumerated()), id: \.offset) { index, step in
          Text("\(step.familyText("criterion")) · 满分 \(step.familyText("max_points"))")
          input("points_\(index)", "本人暂定分数（留空表示未知）")
          input("evidence_\(index)", "此步骤原始证据 / 人工检查说明")
        }
        action("明确保存本人手动复核（与 AI 分数分开）") {
          guard model.confirmed,
            model.text("transcript") == model.assessment.familyText("transcript")
          else {
            throw NotebookInput.InputError.invalid("先核对并提交当前文字")
          }
          let steps: [JSONValue] = try model.rubric.enumerated().map { index, step in
            let raw = model.text("points_\(index)")
            var points: JSONValue = .null
            if !raw.isEmpty {
              guard let number = Double(raw), number.isFinite else {
                throw NotebookInput.InputError.invalid("分数")
              }
              points = .number(number)
            }
            return .object([
              "id": step["id"] ?? .null, "points": points,
              "evidence": .string(model.text("evidence_\(index)")),
            ])
          }
          model.assessment = try await model.request(
            model.assessmentPath("/finalize"), "POST",
            [
              "decision": .string(model.decision), "note": .string(model.text("manual_note")),
              "steps": .array(steps),
            ])
          model.resetPreview()
        }
        Button("删除当前评估", role: .destructive) { deletion = "assessment" }
      }
    }
  }
  var body: some View {
    Form {
      Section {
        Text("本人在线 AI 辅助；默认不外发。逐次预览并同意；引用与不确定性可核对。每日共享40次调用。后台 / 关闭页面清本机内容，绝不改变认证掌握。")
        if model.busy { ProgressView() }
        if !model.error.isEmpty { Text(model.error).foregroundStyle(.red) }
      }
      sourceSection
      tutorSection
      assessmentSection
      if model.preview != .null {
        Section("本次完整外发载荷与模型披露") {
          json(model.preview)
          Toggle("已检查本次载荷，明确同意本次外发", isOn: $model.external)
          action("仅发送本次已预览请求") {
            guard model.external, let token = model.preview["preview_token"] else {
              throw NotebookInput.InputError.invalid("先预览确认")
            }
            var body: [String: JSONValue] = [
              "request_id": .string(model.stableID("\(model.previewKind):\(token.pretty)")),
              "preview_token": token,
              "external_consent": .bool(true),
            ]
            if model.previewKind == "tutor" {
              body["message"] = .string(model.text("message"))
              body["reveal_answer"] = .bool(model.reveal)
              model.tutor = try await model.request(model.tutorPath("/messages"), "POST", body)
              for source in model.tutor["sources"]?.familyRows ?? [] {
                onAssisted(source.familyText("kind"), source.familyText("id"))
              }
            } else {
              model.assessment = try await model.request(
                model.assessmentPath("/grade"), "POST", body)
              if let source = model.assessment["source"] {
                onAssisted(source.familyText("kind"), source.familyText("id"))
              }
            }
            model.resetPreview()
          }
        }
      }
      Section {
        Button("删除全部本人对话", role: .destructive) { deletion = "all_tutor" }
        Button("删除全部本人暂定评估", role: .destructive) { deletion = "all_assessment" }
        Button("清除本机敏感内容") { model.clear() }
      }
    }
    .navigationTitle("本人引导与暂定评估")
    .onDisappear {
      model.clear()
      images = [:]
    }
    .onChange(of: model.generation) { _ in images = [:] }
    .onChange(of: scenePhase) { phase in
      if phase != .active {
        model.clear()
        images = [:]
      }
    }
    .task {
      while !Task.isCancelled {
        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
        if !(await model.sameAccount()) {
          model.clear()
          images = [:]
        }
      }
    }
    .alert(
      "明确删除？不删除原错题，不会恢复共享。",
      isPresented: Binding(get: { !deletion.isEmpty }, set: { if !$0 { deletion = "" } })
    ) {
      Button("取消", role: .cancel) { deletion = "" }
      Button("删除", role: .destructive) {
        let target = deletion
        deletion = ""
        model.run {
          let path =
            target == "tutor"
            ? model.tutorPath()
            : target == "assessment"
              ? model.assessmentPath()
              : target == "all_tutor" ? "/learning/tutor/sessions" : "/learning/assessments"
          _ = try await model.request(path, "DELETE")
          model.clear()
        }
      }
    }
  }
}
