import Foundation

/// Manual, online-only session. No consent, commands or derived history is persisted.
@MainActor
public final class FocusSession {
  public typealias Send = AnalyticsSession.Send
  private let send: Send
  private let sameAccount: @MainActor () async -> Bool
  private let clock: () -> TimeInterval
  private let wallClock: () -> TimeInterval
  public let deviceID: String
  public private(set) var session: JSONValue?
  public private(set) var reminder: JSONValue?
  public private(set) var prompt: String?
  public private(set) var active = false
  public private(set) var foreground = true
  public private(set) var busy = false
  private var generation = 0
  private var received: TimeInterval = 0
  private var lastTick: TimeInterval = 0
  private var lastWallTick: TimeInterval = 0
  private var lease: TimeInterval = 0
  private var serverTime: Date?
  private var seen = Set<String>()
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []
  public var status: String { session?["status"]?.stringValue ?? "none" }
  public var owner: Bool { session?["device_id"]?.stringValue == deviceID }
  private func number(_ key: String) -> Double {
    session?[key]?.doubleValue ?? 0
  }
  public var confirmedSeconds: Int { Int(number("work_elapsed_seconds")) }
  public var remainingSeconds: Int {
    let elapsed = active && status == "working" ? min(max(0, clock() - received), lease) : 0
    return max(0, Int(number("work_remaining_seconds") - elapsed))
  }
  public var breakSeconds: Int {
    guard let until = date(session?["break_until"]?.stringValue), let serverTime else { return 0 }
    return max(0, Int(until.timeIntervalSince(serverTime) - (clock() - received)))
  }
  public init(deviceID: String, send: @escaping Send,
              sameAccount: @escaping @MainActor () async -> Bool,
              clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
              wallClock: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }) {
    self.deviceID = deviceID; self.send = send; self.sameAccount = sameAccount; self.clock = clock
    self.wallClock = wallClock
  }
  private func date(_ raw: String?) -> Date? {
    guard let raw else { return nil }
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return parser.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
  }
  private func invalid(_ message: String) -> Error { NotebookInput.InputError.invalid(message) }
  public func invalidate() {
    generation += 1; active = false; session = nil; reminder = nil; prompt = nil; seen = []
  }
  public func suspendLocal() {
    foreground = false; active = false; prompt = nil
  }
  public func validateScope() async -> Bool {
    if await sameAccount() { return true }
    invalidate(); return false
  }
  private func request(_ path: String, _ method: String = "GET", _ body: JSONValue? = nil) async throws {
    let original = generation
    let began = clock()
    guard await validateScope() else { throw invalid("账号或环境已改变") }
    let value = try await send(path, method, body)
    guard await validateScope(), generation == original else { throw invalid("会话已关闭或账号已改变") }
    session = value["session"] == .null ? nil : value["session"]
    reminder = value["reminder"] == .null ? nil : value["reminder"]
    received = clock()
    lastTick = received; lastWallTick = wallClock()
    serverTime = date(value["server_time"]?.stringValue)
    lease = max(0, date(session?["lease_until"]?.stringValue).flatMap { end in
      serverTime.map { end.timeIntervalSince($0) - (received - began) }
    } ?? 0)
    if !owner || status != "working" || !foreground { active = false }
    prompt = nil
    if foreground, let id = reminder?["id"]?.stringValue, seen.insert(id).inserted {
      prompt = "\(reminder?["title"]?.stringValue ?? "")\n\(reminder?["reason"]?.stringValue ?? "")"
      if seen.count > 64 { seen = [id] }
    }
    if status == "ended" || session == nil { active = false; prompt = nil }
  }
  private func exclusive(_ action: () async throws -> Void) async throws {
    guard !busy else { throw invalid("正在发送，请稍后操作") }
    busy = true
    defer {
      busy = false
      let waiters = idleWaiters; idleWaiters = []
      for waiter in waiters { waiter.resume() }
    }
    try await action()
  }
  public func reload() async throws {
    try await exclusive { active = false; try await request("/learning/sessions/current") }
  }
  public func read(_ id: String) async throws {
    guard UUID(uuidString: id) != nil else { throw invalid("会话 ID") }
    try await exclusive { active = false; try await request("/learning/sessions/\(id)") }
  }
  public func start(goal: String, work: Int = 25, rest: Int = 5,
                    reminders: Bool = false, zone: String = "Asia/Shanghai") async throws {
    try await exclusive {
      let original = generation
      guard foreground, goal.count <= 200, (5...120).contains(work), (1...30).contains(rest),
            zone != "Local", TimeZone(identifier: zone) != nil else {
        throw invalid("目标最多200字；学习5–120分钟，休息1–30分钟，IANA时区；请在前台开始")
      }
      do {
        try await request("/learning/sessions", "POST", .object([
        "id": .string(UUID().uuidString.lowercased()), "device_id": .string(deviceID),
        "goal": .string(goal), "work_minutes": .int(Int64(work)),
        "break_minutes": .int(Int64(rest)), "reminders_enabled": .bool(reminders),
        "time_zone": .string(zone),
        ]))
      } catch {
        active = false
        if generation == original { try? await request("/learning/sessions/current") }
        throw error
      }
      active = foreground && owner && status == "working"
      lastTick = clock()
      lastWallTick = wallClock()
    }
  }
  public func command(_ action: String, reason: String = "manual", minutes: Int? = nil,
                      work: Int? = nil, rest: Int? = nil, reminders: Bool? = nil, zone: String? = nil,
                      goal: String? = nil) async throws {
    try await exclusive {
      let original = generation
      if action == "switch_task" {
        guard owner,let goal,!goal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
          goal.unicodeScalars.count<=200 else {throw invalid("仅当前控制设备可切换，目标须为1–200字")}
      }
      guard foreground || (action == "pause" && reason == "background") else {
        throw invalid("请在前台明确操作")
      }
      guard let id = session?["id"]?.stringValue, let revision = session?["revision"] else {
        throw invalid("请先在线读取会话")
      }
      let wasActive = active
      active = false; prompt = nil
      var body: [String: JSONValue] = [
        "request_id": .string(UUID().uuidString.lowercased()), "action": .string(action),
        "device_id": .string(deviceID), "expected_revision": revision,
      ]
      if action == "pause" { body["reason"] = .string(reason) }
      if let minutes { body["minutes"] = .int(Int64(minutes)) }
      if let work { body["work_minutes"] = .int(Int64(work)) }
      if let rest { body["break_minutes"] = .int(Int64(rest)) }
      if let reminders { body["reminders_enabled"] = .bool(reminders) }
      if let zone { body["time_zone"] = .string(zone) }
      if let goal {body["goal"] = .string(goal.trimmingCharacters(in:.whitespacesAndNewlines))}
      do {
        try await request("/learning/sessions/\(id)/commands", "POST", .object(body))
        active = foreground && owner && status == "working" &&
          (action == "resume" || (wasActive && ["snooze", "configure"].contains(action)))
        lastTick = clock()
        lastWallTick = wallClock()
      } catch {
        if generation == original { try? await request("/learning/sessions/current") }
        active = false
        throw error
      }
    }
  }
  public func tick() async throws {
    guard !busy, foreground, await validateScope() else { return }
    let now = clock()
    if session != nil && status != "ended" &&
        (now - lastTick > 20 || abs(wallClock() - lastWallTick) > 20 || (active && now - received >= lease)) {
      active = false; try await reload(); return
    }
    lastTick = now
    lastWallTick = wallClock()
    if active && now - received >= 15 {
      try await exclusive {
        let original = generation
        guard let id = session?["id"]?.stringValue, let revision = session?["revision"] else { return }
        do {
          try await request("/learning/sessions/\(id)/heartbeat", "POST",
                            .object(["device_id": .string(deviceID), "expected_revision": revision]))
        } catch {
          active = false; prompt = nil
          if generation == original { try? await request("/learning/sessions/current") }
          throw error
        }
      }
    } else if session != nil && status != "ended" && now - received >= 15 {
      try await exclusive { try await request("/learning/sessions/current") }
    }
  }
  public func background() async {
    suspendLocal()
    let original = generation
    if busy { await withCheckedContinuation { idleWaiters.append($0) } }
    guard generation == original, await validateScope() else { return }
    if owner && status == "working" { try? await command("pause", reason: "background") }
    prompt = nil
  }
  public func foregrounded() async throws {
    foreground = true; active = false
    if busy { await withCheckedContinuation { idleWaiters.append($0) } }
    try await reload()
  }
  public func deleteData() async throws {
    try await exclusive {
      active = false; prompt = nil
      try await request("/learning/sessions/data", "DELETE", .object([:]))
      invalidate()
    }
  }
}
