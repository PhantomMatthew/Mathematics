import Combine
import Foundation

extension JSONValue {
  public var familyRows: [JSONValue] {
    if case .array(let rows) = self { return rows }
    return []
  }
  public func familyText(_ key: String) -> String {
    let value = self[key]
    return value?.stringValue ?? value?.intValue.map(String.init) ?? ""
  }
}

/// Family writes are explicit online operations, never learning-outbox mutations.
@MainActor
public final class FamilyWorkspaceModel: ObservableObject {
  public static let permissions = [
    ("read_summary", "学习摘要（不含私密笔记）"),
    ("assist_capture", "协助录入（不计独立练习）"),
    ("manage_plans", "安排计划（不能代完成）"),
    ("read_progress", "学习进展与诊断（聚合）"),
    ("read_feedback", "反馈摘要"),
    ("companion_work", "陪伴作答（非独立）"),
  ]
  public let service: any NotebookService
  @Published public var scope = ""
  @Published public var profile: JSONValue = .null
  @Published public var children: [JSONValue] = []
  @Published public var relationships: [JSONValue] = []
  @Published public var invitations: [JSONValue] = []
  @Published public var audit: [JSONValue] = []
  @Published public var child: JSONValue?
  @Published public var summary: JSONValue = .null
  @Published public var plans: [JSONValue] = []
  @Published public var sources: [JSONValue] = []
  @Published public var preview: JSONValue = .null
  @Published public var busy = false
  @Published public var error: String?
  @Published public var notice = ""
  public private(set) var pending: [String: JSONValue] = [:]
  @Published public private(set) var acknowledged: [String: Int] = [:]
  private var code = ""
  private var epoch = 0
  private var activeEpoch: Int?
  private var storage: LearningStore?
  private let storageDirectory: URL?
  @Published public private(set) var draftFields: [String: String] = [:]
  public func durable(_ key: String) -> Bool {
    ["capture:", "plan:", "companion:", "proposal:"].contains { key.hasPrefix($0) }
  }
  public func saveField(_ key: String, _ value: String) {
    guard durable(key) else { return }
    draftFields[key] = value
    do { try persistFields() } catch { self.error = error.localizedDescription }
  }
  private func persistFields() throws {
    try storage?.saveDraft("fields", .object(draftFields.mapValues(JSONValue.string)))
  }
  public func purgeDrafts() {
    do {
      for key in storage?.drafts.keys.map({ $0 }) ?? [] { try storage?.discardDraft(key) }
      draftFields = [:]
      pending = pending.filter { !durable($0.key) }
    } catch { self.error = error.localizedDescription }
  }
  public var childID: String { child?.familyText("child_id") ?? "" }
  public var accountID: String { String(scope.split(separator: "|").last ?? "") }
  public init(service: any NotebookService, directory: URL? = nil) {
    self.service = service
    self.storageDirectory = directory
  }
  public func can(_ permission: String) -> Bool {
    profile["enabled"] == .bool(true)
      && child?["granted_scopes"]?.familyRows.contains(.string(permission)) == true
  }
  public func key(_ kind: String) -> String { "\(kind):\(kind == "child" ? "" : childID)" }
  public func locked(_ kind: String) -> Bool { pending[key(kind)] != nil }
  public func abandon(_ target: String) {
    do { try storage?.discardDraft(target) } catch {
      self.error = error.localizedDescription
      return
    }
    pending.removeValue(forKey: target)
    notice = "已放弃本机重试；服务端可能已保存，请先刷新检查，放弃不会删除服务端数据。"
  }
  public func mayEdit(_ relation: JSONValue) -> Bool {
    relation.familyText("child_id") == accountID
      || (relation["managed_child"] == .bool(true) && relation.familyText("parent_id") == accountID)
  }
  public func initialize() async {
    guard let identity = await service.notebookScope() else {
      error = "请先登录"
      return
    }
    if scope != identity || storage == nil {
      epoch += 1
      scope = identity
      child = nil
      summary = .null
      plans = []
      sources = []
      profile = .null
      children = []
      relationships = []
      invitations = []
      audit = []
      pending = [:]
      acknowledged = [:]
      preview = .null
      code = ""
      do {
        storage = try LearningStore(scope: "family|\(identity)", directory: storageDirectory)
        draftFields = [:]
        for (key, draft) in storage?.drafts ?? [:] {
          if key == "fields", case .object(let values) = draft.fields {
            draftFields = values.filter { durable($0.key) }.compactMapValues(\.stringValue)
          } else if durable(key), let payload = draft.fields["payload"] {
            pending[key] = payload
          }
        }
      } catch {
        self.error = error.localizedDescription
        return
      }
    }
    await run { try await self.refresh() }
  }
  public func select(_ value: JSONValue?) {
    epoch += 1
    child = value
    summary = .null
    plans = []
    sources = []
    error = nil
    notice = ""
  }
  public func request(_ path: String, _ method: String = "GET", _ body: JSONValue? = nil)
    async throws -> JSONValue
  {
    let generation = activeEpoch ?? epoch
    guard !scope.isEmpty, await service.notebookScope() == scope, generation == epoch else {
      throw NotebookInput.InputError.invalid("账号已改变，请重新打开家庭工作区")
    }
    let result = try await service.scopedNotebookRequest(
      path: path, method: method, body: body, scope: scope)
    guard generation == epoch, await service.notebookScope() == scope else {
      throw NotebookInput.InputError.invalid("家庭上下文已改变")
    }
    return result
  }
  public func run(_ action: () async throws -> Void) async {
    guard !busy else { return }
    let generation = epoch
    activeEpoch = generation
    busy = true
    error = nil
    notice = ""
    do { try await action() } catch {
      if generation == epoch, await service.notebookScope() == scope {
        self.error = "在线操作失败，输入保留：\(error.localizedDescription)"
      }
    }
    activeEpoch = nil
    busy = false
  }
  public func collection(_ path: String) async throws -> JSONValue {
    var items: [JSONValue] = []
    var seen: Set<String> = []
    var cursor = ""
    repeat {
      guard seen.insert(cursor).inserted else {
        throw NotebookInput.InputError.invalid("分页游标重复，请刷新")
      }
      var components = URLComponents()
      components.path = path
      components.queryItems = [URLQueryItem(name: "limit", value: "100")]
      if !cursor.isEmpty {
        components.queryItems?.append(URLQueryItem(name: "cursor", value: cursor))
      }
      let page = try await request(components.string ?? path)
      items += page["items"]?.familyRows ?? []
      cursor = page.familyText("next_cursor")
    } while !cursor.isEmpty
    return .object(["items": .array(items)])
  }
  public func changeCredentials(currentPassword: String, newPassword: String) async throws {
    guard !currentPassword.isEmpty, (12...128).contains(newPassword.utf8.count) else {
      throw NotebookInput.InputError.invalid("当前密码及新密码（12–128 UTF-8 字节）")
    }
    let result = try await request("/family/credentials/change", "POST", .object([
      "current_password":.string(currentPassword), "new_password":.string(newPassword),
    ]))
    guard result["status"] == .string("changed") else {
      throw NotebookInput.InputError.invalid("未确认密码修改，请重新登录检查")
    }
  }
  public func refresh() async throws {
    let p = try await request("/family/profile")
    let r = try await collection("/family/relationships")
    let a = try await collection("/family/audit")
    let c = p["enabled"] == .bool(true) ? try await collection("/family/children") : .null
    let i = p["enabled"] == .bool(true) ? try await collection("/family/invitations") : .null
    profile = p
    relationships = r["items"]?.familyRows ?? []
    audit = a["items"]?.familyRows ?? []
    children = c["items"]?.familyRows ?? []
    invitations = i["items"]?.familyRows ?? []
    child = children.first { $0.familyText("child_id") == childID }
    if child == nil {
      summary = .null
      plans = []
      sources = []
    }
  }
  public func enable(_ name: String, declaration: Bool) async {
    await run {
      guard declaration, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw NotebookInput.InputError.invalid("称呼及主动监护声明")
      }
      _ = try await self.request(
        "/family/profile", "PUT",
        .object([
          "display_name": .string(name), "guardian_declaration": .bool(true),
        ]))
      try await self.refresh()
    }
  }
  public func stableWrite(_ kind: String, path: String, fields: [String: JSONValue]) async throws {
    let target = key(kind)
    let payload: JSONValue
    if let previous = pending[target] {
      payload = previous
    } else {
      var values = fields
      values["id"] = .string(UUID().uuidString.lowercased())
      payload = .object(values)
      pending[target] = payload
    }
    if durable(target) {
      try storage?.saveDraft(target, .object(["payload": payload]))
    }
    _ = try await request(path, "POST", payload)
    try storage?.discardDraft(target)
    pending.removeValue(forKey: target)
    draftFields = draftFields.filter { !$0.key.hasPrefix("\(target):") }
    try persistFields()
    acknowledged[target, default: 0] += 1
    notice = "服务端已确认保存"
  }
  public func createChild(_ name: String, grade: Int, declaration: Bool) async {
    await run {
      guard self.profile["enabled"] == .bool(true) else {
        throw NotebookInput.InputError.invalid("请先主动开启家长档案")
      }
      if !self.locked("child") {
        guard !name.isEmpty, (1...12).contains(grade), declaration else {
          throw NotebookInput.InputError.invalid("昵称、1–12 年级、监护声明")
        }
      }
      try await self.stableWrite(
        "child", path: "/family/children",
        fields: [
          "nickname": .string(name), "grade": .int(Int64(grade)),
          "guardian_declaration": .bool(true),
        ])
      try await self.refresh()
    }
  }
  public func createInvitation(_ permissions: Set<String>, relationship: String) async -> JSONValue?
  {
    var result: JSONValue?
    await run {
      guard self.profile["enabled"] == .bool(true) else {
        throw NotebookInput.InputError.invalid("请先主动开启家长档案")
      }
      result = try await self.request(
        "/family/invitations", "POST",
        .object([
          "requested_scopes": .array(permissions.sorted().map(JSONValue.string)),
          "relationship": .string(relationship),
        ]))
      try await self.refresh()
    }
    return result
  }
  public func clearPreview() {
    preview = .null
    code = ""
  }
  public func previewCode(_ value: String) async {
    await run {
      self.clearPreview()
      self.preview = try await self.request(
        "/family/invitations/preview", "POST",
        .object(["code": .string(value.trimmingCharacters(in: .whitespacesAndNewlines))]))
      self.code = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }
  public func accept(_ permissions: Set<String>, confirmed: Bool) async {
    await run {
      let requested = self.preview["requested_scopes"]?.familyRows ?? []
      guard !self.code.isEmpty, confirmed,
        permissions.allSatisfy({ requested.contains(.string($0)) })
      else {
        throw NotebookInput.InputError.invalid("先预览，再主动选择权限及确认")
      }
      _ = try await self.request(
        "/family/invitations/accept", "POST",
        .object([
          "code": .string(self.code),
          "granted_scopes": .array(permissions.sorted().map(JSONValue.string)),
          "confirmed": .bool(true),
        ]))
      self.clearPreview()
      try await self.refresh()
    }
  }
  public func changeSharing(_ relation: JSONValue, permissions: Set<String>) async {
    await run {
      _ = try await self.request(
        "/family/relationships/\(relation.familyText("id"))", "PUT",
        .object([
          "granted_scopes": .array(permissions.sorted().map(JSONValue.string)),
          "base_updated_at": relation["updated_at"] ?? .null,
        ]))
      self.summary = .null
      self.plans = []
      self.sources = []
      try await self.refresh()
    }
  }
  public func revoke(_ path: String) async {
    await run {
      _ = try await self.request(path, "DELETE")
      self.summary = .null
      self.plans = []
      self.sources = []
      try await self.refresh()
    }
  }
  public func loadSummary() async {
    await run {
      guard self.can("read_summary") else { throw NotebookInput.InputError.invalid("未授权摘要") }
      self.summary = try await self.request("/family/children/\(self.childID)/summary")
    }
  }
  public func loadPlans() async {
    await run {
      guard self.can("manage_plans") else { throw NotebookInput.InputError.invalid("未授权计划") }
      self.plans =
        try await self.request("/family/children/\(self.childID)/plans")["items"]?.familyRows ?? []
    }
  }
  public func loadSources(_ query: String) async {
    await run {
      guard self.can("assist_capture") else { throw NotebookInput.InputError.invalid("未授权录入") }
      var components = URLComponents()
      components.path = "/mistakes"
      components.queryItems = [
        URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "q", value: query),
      ]
      self.sources =
        try await self.request(components.string ?? "/mistakes?limit=50")["items"]?.familyRows ?? []
    }
  }
  public func capture(_ fields: [String: JSONValue]) async {
    await run {
      guard self.can("assist_capture") else { throw NotebookInput.InputError.invalid("未授权录入") }
      if !self.locked("capture"), fields["source_mistake_id"] == nil {
        guard (fields["subject_id"]?.intValue ?? 0) > 0,
          !(fields["content"]?.familyText("stem_text") ?? "").trimmingCharacters(
            in: .whitespacesAndNewlines
          ).isEmpty
        else {
          throw NotebookInput.InputError.invalid("学科及题干")
        }
      }
      try await self.stableWrite(
        "capture", path: "/family/children/\(self.childID)/mistakes", fields: fields)
      self.notice = "已复制到孩子错题本 · 家长协助 PARENT_ASSISTED，不计独立练习或掌握度"
    }
  }
  public func createPlan(_ fields: [String: JSONValue]) async {
    await run {
      guard self.can("manage_plans") else { throw NotebookInput.InputError.invalid("未授权计划") }
      if !self.locked("plan") {
        let name = fields["name"]?.stringValue ?? ""
        let date = fields["exam_date"]?.stringValue ?? ""
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        let parsed = formatter.date(from: date)
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 100,
          date.count == 10, let parsed, formatter.string(from: parsed) == date,
          (5...240).contains(fields["minutes_per_day"]?.intValue ?? 0),
          TimeZone(identifier: fields["time_zone"]?.stringValue ?? "") != nil
        else {
          throw NotebookInput.InputError.invalid("1–100字名称、有效日期、IANA时区及每天5–240分钟")
        }
      }
      try await self.stableWrite(
        "plan", path: "/family/children/\(self.childID)/plans", fields: fields)
      self.plans =
        try await self.request("/family/children/\(self.childID)/plans")["items"]?.familyRows ?? []
    }
  }
}
