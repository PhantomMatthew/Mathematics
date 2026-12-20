import Foundation
import Testing
@testable import ExercitareClientCore

@Suite @MainActor
struct FocusSessionTests {
  private static let device = "11111111-1111-4111-8111-111111111111"
  private static let id = "22222222-2222-4222-8222-222222222222"
  @MainActor private final class Server {
    var now: Double = 0
    var wall: Double = 0
    var revision = 1
    var account = true
    var conflict = false
    var status = "working"
    var owner = FocusSessionTests.device
    var reminder: JSONValue = .null
    var calls: [(String, String, JSONValue?)] = []
    var blocking = false
    var continuation: CheckedContinuation<Void, Never>?
    lazy var timer = FocusSession(deviceID: FocusSessionTests.device,
      send: { try await self.send($0, $1, $2) }, sameAccount: { self.account },
      clock: { self.now }, wallClock: { self.wall })
    func send(_ path: String, _ method: String, _ body: JSONValue?) async throws -> JSONValue {
      calls.append((path, method, body))
      if path.hasSuffix("/heartbeat"), blocking {
        await withCheckedContinuation { continuation = $0 }
      }
      if conflict && method == "POST" { throw URLError(.badServerResponse) }
      if method == "POST" {
        revision += 1
        switch body?["action"]?.stringValue {
        case "pause", "skip_break": status = "paused"
        case "resume": status = "working"; owner = FocusSessionTests.device
        case "start_break": status = "resting"
        case "end": status = "ended"
        default: break
        }
      }
      return .object([
        "session": method == "DELETE" ? .null : .object([
          "id": .string(FocusSessionTests.id), "device_id": .string(owner), "revision": .int(Int64(revision)),
          "status": .string(status), "goal": .string("练习"), "work_minutes": .int(25),
          "break_minutes": .int(5), "time_zone": .string("Asia/Shanghai"),
          "reminders_enabled": .bool(true), "work_elapsed_seconds": .int(15),
          "work_remaining_seconds": .int(120), "lease_until": .string("2026-10-30T00:00:45Z"),
          "break_until": .string("2026-10-30T00:05:00Z"),
        ]),
        "reminder": reminder, "server_time": .string("2026-10-30T00:00:00Z"),
        "owner_only": .bool(true), "future_extra": .bool(true),
      ])
    }
  }
  @Test func exactContractWithoutAnalyticsConsent() async throws {
    let f = Server(); let s = f.timer
    try await s.reload()
    #expect(f.calls.last?.0 == "/learning/sessions/current" && f.calls.last?.1 == "GET")
    try await s.start(goal: "数学")
    let create = f.calls.last!.2!
    #expect(f.calls.last?.0 == "/learning/sessions")
    #expect(UUID(uuidString: create["id"]?.stringValue ?? "") != nil)
    #expect(create["device_id"] == .string(Self.device))
    #expect(create["work_minutes"] == .int(25) && create["break_minutes"] == .int(5))
    #expect(create["reminders_enabled"] == .bool(false))
    try await s.command("configure", work: 30, rest: 6, reminders: false, zone: "Europe/London")
    let body = f.calls.last!.2!
    #expect(f.calls.last?.0 == "/learning/sessions/\(Self.id)/commands")
    #expect(body["expected_revision"] == .int(2) && body["device_id"] == .string(Self.device))
    #expect(UUID(uuidString: body["request_id"]?.stringValue ?? "") != nil)
    #expect(body["request_id"] != .string(Self.id) && body["id"] == nil)
    #expect(body["work_minutes"] == .int(30) && body["time_zone"] == .string("Europe/London"))
    #expect(f.calls.allSatisfy { $0.0.hasPrefix("/learning/sessions") })
  }
  @Test func foregroundHeartbeatBackgroundPauseAndRestorationNeverAutoResume() async throws {
    let f = Server(); let s = f.timer
    try await s.start(goal: "")
    f.now = 15; try await s.tick()
    #expect(f.calls.last?.0 == "/learning/sessions/\(Self.id)/heartbeat")
    #expect(f.calls.last?.2 == .object(["device_id": .string(Self.device), "expected_revision": .int(2)]))
    s.suspendLocal()
    #expect(!s.active && !s.foreground && s.prompt == nil)
    await s.background()
    #expect(f.calls.last?.2?["reason"] == .string("background") && !s.active)
    try await s.foregrounded()
    f.now = 30; try await s.tick()
    #expect(f.calls.last?.1 == "GET" && !s.active)
    f.status = "working"; try await s.reload()
    try await s.command("configure", work: 30)
    #expect(!s.active)
    try await s.command("resume")
    #expect(s.active)
  }
  @Test func backgroundSerializesWithInFlightHeartbeat() async throws {
    let f = Server(); let s = f.timer
    try await s.start(goal: "")
    f.now = 15; f.blocking = true
    let pulse = Task { try await s.tick() }
    while f.continuation == nil { await Task.yield() }
    let background = Task { await s.background() }
    while s.foreground { await Task.yield() }
    #expect(!s.active)
    f.continuation?.resume()
    try await pulse.value; await background.value
    #expect(f.calls.last?.2?["action"] == .string("pause"))
    #expect(f.calls.last?.2?["expected_revision"] == .int(3))
    #expect(!s.active)
  }
  @Test func remindersDeduplicatedNullIsQuietAndBreakNeverAutoResumes() async throws {
    let f = Server(); let s = f.timer
    f.reminder = .object(["id": .string("due-1"), "kind": .string("break_due"), "title": .string("休息"), "reason": .string("达到目标")])
    try await s.start(goal: "")
    #expect(s.prompt?.contains("休息") == true)
    f.now = 15; try await s.tick()
    #expect(s.prompt == nil)
    f.reminder = .null
    try await s.command("start_break")
    #expect(s.prompt == nil && !s.active && s.breakSeconds == 300)
    f.status = "paused"
    f.reminder = .object(["id": .string("ready"), "kind": .string("resume_ready"), "title": .string("休息结束")])
    f.now = 30; try await s.tick()
    #expect(s.prompt?.contains("休息结束") == true && !s.active)
  }
  @Test func leaseAndSleepBoundInterpolationWithoutFabricatingConfirmedWork() async throws {
    let f = Server(); let s = f.timer
    try await s.start(goal: "")
    f.now = 90
    #expect(s.remainingSeconds == 75 && s.confirmedSeconds == 15)
    try await s.tick()
    #expect(!s.active && f.calls.last?.1 == "GET")
    #expect(!f.calls.contains { $0.0.hasSuffix("/heartbeat") })
  }
  @Test func conflictsRefreshWithoutReplayingTakeoverIsExplicitAndDeletionIsOwnerOnly() async throws {
    let f = Server(); let s = f.timer
    try await s.start(goal: ""); f.conflict = true
    do { try await s.command("pause"); Issue.record("Expected conflict") } catch {}
    #expect(!s.active && f.calls.last?.0 == "/learning/sessions/current")
    #expect(f.calls.filter { $0.2?["action"] == .string("pause") }.count == 1)
    f.conflict = false; f.owner = "other"
    try await s.reload(); f.now = 15; try await s.tick()
    #expect(!s.owner && f.calls.last?.1 == "GET")
    try await s.command("resume")
    #expect(s.owner && s.active)
    try await s.deleteData()
    #expect(f.calls.last?.0 == "/learning/sessions/data" && f.calls.last?.1 == "DELETE")
    #expect(f.calls.last?.2 == .object([:]) && s.session == nil && s.prompt == nil)
  }
  @Test func accountSwitchAndLateResponseCannotResurrectTimer() async throws {
    let f = Server(); let s = f.timer
    try await s.start(goal: ""); f.account = false; f.now = 15
    try await s.tick()
    #expect(!s.active && s.session == nil && s.prompt == nil)
    var late: FocusSession!
    late = FocusSession(deviceID: Self.device, send: { _, _, _ in
      late.invalidate()
      return .object(["session": .object(["status": .string("working"), "device_id": .string(Self.device)])])
    }, sameAccount: { true })
    do { try await late.reload(); Issue.record("Expected invalidated response") } catch {}
    #expect(late.session == nil && !late.active)
  }
  @Test func backgroundFailureAndHeartbeatConflictStopWithoutReplay() async throws {
    let f = Server(); let s = f.timer
    try await s.start(goal: ""); f.conflict = true
    await s.background()
    #expect(!s.active)
    do { try await s.command("resume"); Issue.record("Background manual action must fail") } catch {}
    try await s.foregrounded(); f.now = 15; try await s.tick()
    #expect(!f.calls.contains { $0.0.hasSuffix("/heartbeat") })
    f.conflict = false; try await s.command("resume")
    f.conflict = true; f.now = 30
    do { try await s.tick(); Issue.record("Expected heartbeat conflict") } catch {}
    #expect(!s.active && f.calls.last?.0 == "/learning/sessions/current")
    #expect(f.calls.filter { $0.0.hasSuffix("/heartbeat") }.count == 1)
  }
  @Test func stoppedMonotonicClockAndWallClockJumpRequireRefresh() async throws {
    let f = Server(); let s = f.timer
    try await s.start(goal: ""); f.now = 1; f.wall = 90
    try await s.tick()
    #expect(!s.active && f.calls.last?.1 == "GET")
    try await s.read(Self.id)
    #expect(f.calls.last?.0 == "/learning/sessions/\(Self.id)")
  }
}
