import ExercitareClientCore
import SwiftUI

struct FamilySafetyView: View {
  let model: FamilyWorkspaceModel
  @Environment(\.scenePhase) private var scenePhase
  @State private var fields: [String: String] = [:]
  @State private var codes: [String] = []
  @State private var status: JSONValue = .null
  @State private var capabilities: JSONValue = .null
  @State private var selected: JSONValue = .null
  @State private var cases: [JSONValue] = []
  @State private var cursor: String?
  @State private var operatorQueue = false
  @State private var busy = false
  @State private var error = ""
  @State private var confirmation = ""
  @State private var generation = 0
  @State private var requestIDs: [String: String] = [:]
  private func stableID(_ key: String) -> String {
    if let id = requestIDs[key] { return id }
    if requestIDs.count >= 100, let first = requestIDs.keys.first {
      requestIDs.removeValue(forKey: first)
    }
    let id = UUID().uuidString.lowercased()
    requestIDs[key] = id
    return id
  }
  private var operatorReady: Bool {
    capabilities["human_review_ready"] == .bool(true) && capabilities["is_operator"] == .bool(true)
  }
  private var root: String { operatorQueue ? "/family/operator/cases" : "/family/cases" }
  private func text(_ key: String) -> String { fields[key] ?? "" }
  private func binding(_ key: String) -> Binding<String> {
    Binding(get: { text(key) }, set: { fields[key] = $0 })
  }
  private func clear() {
    requestIDs = [:]
    operatorQueue = false
    generation += 1
    fields = [:]
    codes = []
    status = .null
    capabilities = .null
    selected = .null
    cases = []
    cursor = nil
  }
  private func request(_ path: String, _ method: String = "GET", _ body: [String: JSONValue]? = nil)
    async throws -> JSONValue
  {
    let token = generation
    let value = try await model.request(path, method, body.map(JSONValue.object))
    guard token == generation, await model.service.notebookScope() == model.scope else {
      clear()
      throw NotebookInput.InputError.invalid("账号或环境已改变")
    }
    return value
  }
  private func run(_ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    error = ""
    Task { @MainActor in
      defer { busy = false }
      do { try await action() } catch { self.error = "请求未完成。请刷新后手动重试；不会自动保存密码、恢复码或争议信息。" }
    }
  }
  private func action(_ label: String, _ body: @escaping @MainActor () async throws -> Void)
    -> some View
  {
    Button(label) { run(body) }.disabled(busy)
  }
  private func input(_ key: String, _ label: String) -> some View {
    TextField(label, text: binding(key), axis: .vertical).disabled(busy)
  }
  private func json(_ value: JSONValue) -> some View { Text(value.pretty).textSelection(.enabled) }
  private func list(next: Bool = false) async throws {
    if next && cursor == nil { return }
    let value = try await request("\(root)?limit=20\(next ? "&cursor=\(cursor ?? "")" : "")")
    cases = (next ? cases : []) + (value["items"]?.familyRows ?? [])
    cursor = value["next_cursor"]?.stringValue
  }
  private func mutate(_ suffix: String, decision: String? = nil) async throws {
    let reason = text("reason").trimmingCharacters(in: .whitespacesAndNewlines)
    let reference = text("external_reference").trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...2000).contains(reason.count),
      reference.range(of: #"^[A-Za-z0-9._:-]{0,200}$"#, options: .regularExpression) != nil
    else {
      throw NotebookInput.InputError.invalid("检查说明和参考编号")
    }
    var body: [String: JSONValue] = [
      "request_id": .string(
        stableID(
          "\(root):\(selected.familyText("id")):\(selected.familyText("revision")):\(suffix):\(reason):\(reference):\(decision ?? "")"
        )),
      "expected_revision": selected["revision"] ?? .null, "reason": .string(reason),
    ]
    if suffix != "request-information" { body["external_reference"] = .string(reference) }
    if let decision { body["decision"] = .string(decision) }
    selected = try await request("\(root)/\(selected.familyText("id"))/\(suffix)", "POST", body)
  }
  private var recoverySection: some View {
    Section("本人可信恢复码") {
      Text("仅独立账号本人管理，以当前密码验证。恢复码只显示一次，不保存、不自动复制、不同步、不写日志。请自行离线保管，家长不能重置。")
      action("读取本人恢复码状态") { status = try await request("/family/recovery") }
      if status != .null {
        Text(
          "剩余 \(status.familyText("remaining")) · 需重新生成 \(status["regenerate_required"]?.display ?? "")"
        )
      }
      SecureField("本人当前密码", text: binding("password")).disabled(busy)
      Button("验证当前密码并生成 / 替换恢复码") { confirmation = "generate" }.disabled(busy)
      if !codes.isEmpty {
        Text("只显示本次；后台、关闭、清除或账号改变后无法再查看。不要发给家长或他人。")
        ForEach(codes, id: \.self) { Text($0).textSelection(.enabled) }
        Button("已自行安全保管，立即隐藏") { codes = [] }
      }
      Button("验证当前密码并撤销全部恢复码", role: .destructive) { confirmation = "revoke" }.disabled(busy)
    }
  }
  private var casesSection: some View {
    Section("有界家庭争议") {
      Text("不核验法律身份、不提交原始证件、不承诺外部调查。决定和申诉永远不恢复共享权限。保留最多365天，仅参与人与实际配置操作员访问。")
      action("读取实际人工处理能力") { capabilities = try await request("/family/cases/capabilities") }
      if capabilities != .null {
        Text(
          "人工处理可用 \(capabilities["human_review_ready"]?.display ?? "") · \(capabilities.familyText("blocked_message"))"
        )
        if operatorReady {
          Toggle("实际配置操作员工作队列", isOn: $operatorQueue)
            .onChange(of: operatorQueue) { _ in
              cases = []
              selected = .null
              cursor = nil
            }
        }
      }
      action(operatorQueue ? "刷新实际操作员队列" : "读取本人争议案件") { try await list() }
      ForEach(Array(cases.enumerated()), id: \.offset) { _, item in
        action(
          "\(item.familyText("id")) · \(item.familyText("status")) · 版本 \(item.familyText("revision"))"
        ) {
          selected = try await request("/family/cases/\(item.familyText("id"))")
        }
      }
      if cursor != nil { action("下一页（每页20条）") { try await list(next: true) } }
      input("dispute_id", "已有家庭争议 UUID（创建案件）")
      input("reason", "事实说明（1–2000字，不含证件或秘密）")
      input("external_reference", "可选外部参考编号（无URL/原始文档，最多200字符）")
      if !operatorQueue {
        action("明确提交本人已有争议案件") {
          let reason = text("reason")
          let reference = text("external_reference")
          guard (1...2000).contains(reason.count),
            reference.range(of: #"^[A-Za-z0-9._:-]{0,200}$"#, options: .regularExpression) != nil
          else {
            throw NotebookInput.InputError.invalid("检查说明和参考编号")
          }
          selected = try await request(
            "/family/cases", "POST",
            [
              "id": .string(stableID("case:\(text("dispute_id")):\(reason):\(reference)")),
              "request_id": .string(
                stableID("create:\(text("dispute_id")):\(reason):\(reference)")),
              "dispute_id": .string(text("dispute_id")), "reason": .string(reason),
              "external_reference": .string(reference),
            ])
        }
      }
      if selected != .null {
        json(selected)
        Text("不代表法律核验；共享权限保持关闭，不自动恢复。每位参与人最多一次申诉。")
        if !operatorQueue {
          action("明确补充事实") { try await mutate("information") }
          Button("明确申诉（一次）") { confirmation = "appeal" }.disabled(busy)
        }
        if operatorQueue && operatorReady {
          action("操作员受理当前版本") {
            selected = try await request(
              "/family/operator/cases/\(selected.familyText("id"))/accept", "POST",
              [
                "request_id": .string(
                  stableID("accept:\(selected.familyText("id")):\(selected.familyText("revision"))")
                ),
                "expected_revision": selected["revision"] ?? .null,
              ])
          }
          action("操作员要求补充信息") { try await mutate("request-information") }
          Button("操作员决定：维持限制") { confirmation = "uphold_restriction" }.disabled(busy)
          Button("操作员决定：未作认定并关闭") { confirmation = "close_no_finding" }.disabled(busy)
        }
      }
    }
  }
  var body: some View {
    Form {
      if busy { ProgressView() }
      if !error.isEmpty { Text(error).foregroundStyle(.red) }
      recoverySection
      casesSection
      Button("清除本机敏感内容") { clear() }
    }
    .navigationTitle("本人恢复码 / 家庭争议")
    .onDisappear { clear() }
    .onChange(of: scenePhase) { phase in if phase != .active { clear() } }
    .task {
      while !Task.isCancelled {
        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
        if await model.service.notebookScope() != model.scope { clear() }
      }
    }
    .alert(
      "本人明确确认",
      isPresented: Binding(get: { !confirmation.isEmpty }, set: { if !$0 { confirmation = "" } })
    ) {
      Button("取消", role: .cancel) { confirmation = "" }
      Button("确认") {
        let command = confirmation
        confirmation = ""
        run {
          if command == "generate" || command == "revoke" {
            codes = []
            defer { fields["password"] = "" }
            let value = try await request(
              command == "generate" ? "/family/recovery-codes" : "/family/recovery-codes/revoke",
              "POST",
              [
                "current_password": .string(text("password"))
              ])
            if command == "generate" {
              codes = value["codes"]?.familyRows.compactMap(\.stringValue) ?? []
            }
            status = .object([
              "remaining": value["remaining"] ?? .null,
              "regenerate_required": value["regenerate_required"] ?? .null,
            ])
          } else if command == "appeal" {
            try await mutate("appeals")
          } else if operatorReady && operatorQueue {
            try await mutate("decision", decision: command)
          }
        }
      }
    } message: {
      Text("生成使旧恢复码失效，新码只显示一次。撤销不生成新码。争议决定不作法律认定，永远不恢复共享权限。")
    }
  }
}
