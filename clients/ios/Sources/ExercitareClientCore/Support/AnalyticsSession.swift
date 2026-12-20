import Foundation

/// Owner-only, online-only session. No derived content or consent enters a disk queue.
@MainActor
public final class AnalyticsSession {
  public typealias Send = @MainActor (String, String, JSONValue?) async throws -> JSONValue
  private let send: Send
  private let sameAccount: @MainActor () async -> Bool
  public var materialEvents: MaterialEvents?
  public private(set) var preferences: JSONValue?
  public private(set) var eventHistory: JSONValue?
  public private(set) var subscription: JSONValue?
  public private(set) var result: JSONValue?
  public private(set) var report: JSONValue?
  public private(set) var reports: [JSONValue] = []
  public private(set) var cursor: String?
  private var feedbackBodies: [String: JSONValue] = [:]
  private var generation = 0
  public var enabled: Bool { preferences?["enabled"] == .bool(true) }
  public init(send: @escaping Send, sameAccount: @escaping @MainActor () async -> Bool) {
    self.send = send; self.sameAccount = sameAccount
  }
  public func clearDerived() {
    subscription = nil; result = nil; report = nil; reports = []; cursor = nil
    eventHistory = nil
    feedbackBodies = [:]
  }
  public func invalidate() { materialEvents?.clear(); generation += 1; preferences = nil; clearDerived() }
  public func validateScope() async -> Bool {
    if await sameAccount() { return true }
    invalidate(); return false
  }
  public func request(_ path: String, _ method: String = "GET", _ body: JSONValue? = nil) async throws -> JSONValue {
    let originalGeneration = generation
    guard await sameAccount() else {
      invalidate(); throw NotebookInput.InputError.invalid("账号或环境已改变，请关闭并重新打开")
    }
    let value = try await send(path, method, body)
    guard await sameAccount(), generation == originalGeneration else {
      invalidate(); throw NotebookInput.InputError.invalid("账号或环境已改变，请关闭并重新打开")
    }
    return value
  }
  public func readPreferences() async throws {
    do {
      preferences = try await request("/learning/analytics/preferences")
      materialEvents?.observe(preferences)
      if !enabled { clearDerived() }
    } catch { invalidate(); throw error }
  }
  public func setEnabled(_ value: Bool, eventsPolicy: String? = nil) async throws {
    if !value || eventsPolicy == "" {materialEvents?.clear()}
    guard let revision = preferences?["revision"] else {
      throw NotebookInput.InputError.invalid("先在线读取设置")
    }
    do {
      var body: [String: JSONValue] = ["enabled": .bool(value), "expected_revision": revision]
      if let eventsPolicy { body["events_policy_version"] = .string(eventsPolicy) }
      preferences = try await request("/learning/analytics/preferences", "PUT", .object(body))
      materialEvents?.observe(preferences)
      if !enabled { clearDerived() }
    } catch { invalidate(); throw error }
  }
  public func analyze(_ days: Int) async throws {
    guard enabled, [7, 30, 90].contains(days) else { throw NotebookInput.InputError.invalid("分析默认关闭") }
    result = nil
    let value = try await request("/learning/analytics?days=\(days)")
    if value["enabled"] == .bool(true) { result = value } else { invalidate() }
  }
  public func readSubscription() async throws {
    subscription = try await request("/learning/reports/subscription")
  }
  public func subscribe(weekly: Bool, monthly: Bool, zone: String) async throws {
    guard enabled, let revision = subscription?["revision"] else {
      throw NotebookInput.InputError.invalid("先在线读取订阅")
    }
    do {
      subscription = try await request("/learning/reports/subscription", "PUT", .object([
        "weekly": .bool(weekly), "monthly": .bool(monthly), "time_zone": .string(zone),
        "expected_revision": revision,
      ]))
    } catch { subscription = nil; throw error }
  }
  public func listReports(next: Bool = false) async throws {
    let after = next ? cursor : nil
    if next && after == nil { return }
    if !next { reports = [] }
    report = nil
    let value = try await request("/learning/reports?limit=20\(after.map { "&cursor=\($0)" } ?? "")")
    reports += value["items"]?.analyticsRows ?? []
    cursor = value["next_cursor"]?.stringValue
  }
  public func readReport(_ id: String) async throws {
    guard UUID(uuidString: id) != nil else { throw NotebookInput.InputError.invalid("报告 ID") }
    report = nil
    report = try await request("/learning/reports/\(id)")
  }
  public func feedback(_ recommendation: String, response: String, note: String = "") async throws {
    guard enabled, ["dismiss", "correct"].contains(response), note.count <= 500 else {
      throw NotebookInput.InputError.invalid("反馈说明最多500字")
    }
    let key = "\(recommendation):\(response):\(note)"
    if feedbackBodies[key] == nil {
      var body: [String: JSONValue] = [
        "id": .string(UUID().uuidString.lowercased()), "recommendation_id": .string(recommendation),
        "response": .string(response),
      ]
      if !note.isEmpty { body["note"] = .string(note) }
      feedbackBodies[key] = .object(body)
    }
    _ = try await request("/learning/analytics/recommendations/feedback", "POST", feedbackBodies[key])
    result = nil; report = nil
  }
  public func deleteData() async throws {
    materialEvents?.clear()
    _ = try await request("/learning/analytics/data", "DELETE", .object([:]))
    invalidate()
  }
  public func listEvents(next:Bool = false) async throws {
    let cursor = next ? eventHistory?["next_cursor"]?.stringValue : nil
    if next && cursor == nil {return}
    let value = try await request("/learning/analytics/events?limit=50\(cursor.map{"&cursor=\($0)"} ?? "")")
    var body:[String:JSONValue] = ["items":.array((next ? eventHistory?["items"]?.familyRows ?? [] : []) + (value["items"]?.familyRows ?? []))]
    if let cursor = value["next_cursor"] {body["next_cursor"] = cursor}
    eventHistory = .object(body)
  }
  public static func sourcePath(kind: String, id: String?) throws -> String {
    if kind == "daily" { return "/learning/daily" }
    guard let id, !id.isEmpty,
          id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
      throw NotebookInput.InputError.invalid("来源 ID")
    }
    switch kind {
    case "mistake": return "/mistakes/\(id)"
    case "work": return "/learning/works/\(id)"
    case "check": return "/learning/checks/\(id)"
    case "remediation": return "/mistakes/\(id)/remediation"
    default: throw NotebookInput.InputError.invalid("未知来源，不能自动导航")
    }
  }
}

extension JSONValue {
  public var analyticsRows: [JSONValue] {
    if case .array(let values) = self { return values }
    return []
  }
}
