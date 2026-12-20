import Foundation
import Testing
@testable import ExercitareClientCore

@Suite @MainActor
struct AnalyticsSessionTests {
  @MainActor private final class Server {
    var calls: [(String, String, JSONValue?)] = []
    var fail = false
    var account = true
    func send(_ path: String, _ method: String, _ body: JSONValue?) async throws -> JSONValue {
      calls.append((path, method, body))
      if fail { throw URLError(.notConnectedToInternet) }
      if path == "/learning/analytics/preferences" {
        return .object(["enabled": body?["enabled"] ?? .bool(false), "revision": .int(4)])
      }
      if path == "/learning/reports/subscription" { return .object(["revision": .int(8)]) }
      if path.hasPrefix("/learning/reports?") {
        return .object(["items": .array([.object(["id": .string("one")])]), "next_cursor": .string("page-2")])
      }
      return .object(["enabled": .bool(true), "status": .string("ready")])
    }
    func session() -> AnalyticsSession {
      AnalyticsSession(send: { try await self.send($0, $1, $2) }, sameAccount: { self.account })
    }
  }
  @Test func defaultOffExplicitRevisionAndFailureClears() async throws {
    let server = Server()
    let s = server.session()
    #expect(!s.enabled)
    try await s.readPreferences()
    #expect(server.calls.count == 1 && server.calls[0].1 == "GET")
    try await s.setEnabled(true)
    #expect(server.calls.last?.2 == .object(["enabled": .bool(true), "expected_revision": .int(4)]))
    try await s.analyze(30)
    server.fail = true
    do { try await s.setEnabled(false); Issue.record("Expected failure") } catch {}
    #expect(!s.enabled && s.result == nil && s.preferences == nil)
  }
  @Test func feedbackStableIDOnManualRetry() async throws {
    let server = Server()
    let session = server.session()
    try await session.readPreferences(); try await session.setEnabled(true)
    server.fail = true
    do { try await session.feedback("r1", response: "correct", note: "协助"); Issue.record("Expected failure") } catch {}
    let first = server.calls.last?.2
    server.fail = false
    try await session.feedback("r1", response: "correct", note: "协助")
    #expect(server.calls.last?.0 == "/learning/analytics/recommendations/feedback")
    #expect(server.calls.last?.2 == first)
    #expect(UUID(uuidString: first?["id"]?.stringValue ?? "") != nil)
  }
  @Test func subscriptionAndReportCursorAreServerFacts() async throws {
    let server = Server()
    let s = server.session()
    try await s.readPreferences(); try await s.setEnabled(true)
    try await s.readSubscription(); try await s.subscribe(weekly: true, monthly: false, zone: "Europe/London")
    #expect(server.calls.last?.2 == .object(["weekly": .bool(true), "monthly": .bool(false), "time_zone": .string("Europe/London"), "expected_revision": .int(8)]))
    try await s.listReports(); try await s.listReports(next: true)
    #expect(server.calls.last?.0 == "/learning/reports?limit=20&cursor=page-2")
    #expect(s.reports.count == 2)
    try await s.setEnabled(false)
    #expect(s.reports.isEmpty && s.result == nil && s.subscription == nil)
    try await s.deleteData()
    #expect(server.calls.last?.0 == "/learning/analytics/data" && server.calls.last?.1 == "DELETE")
    #expect(server.calls.last?.2 == .object([:]))
    #expect(!server.calls.contains { $0.0.hasPrefix("/mistakes") || $0.0.hasPrefix("/learning/daily") })
  }
  @Test func scopeSwitchAndActualSourcePaths() async throws {
    let server = Server()
    let session = server.session()
    try await session.readPreferences(); try await session.setEnabled(true)
    try await session.analyze(7)
    server.account = false
    do { try await session.readPreferences(); Issue.record("Expected scope failure") } catch {}
    #expect(session.result == nil && session.preferences == nil)
    #expect(try AnalyticsSession.sourcePath(kind: "work", id: "w1") == "/learning/works/w1")
    #expect(try AnalyticsSession.sourcePath(kind: "check", id: "c1") == "/learning/checks/c1")
    #expect(try AnalyticsSession.sourcePath(kind: "remediation", id: "m1") == "/mistakes/m1/remediation")
  }
  @Test func invalidationDuringRequestRejectsLateResponse() async throws {
    var session: AnalyticsSession!
    session = AnalyticsSession(send: { path, _, _ in
      if path.contains("?days") {
        session.invalidate()
        return .object(["enabled": .bool(true)])
      }
      return .object(["enabled": .bool(true), "revision": .int(1)])
    }, sameAccount: { true })
    try await session.readPreferences()
    do { try await session.analyze(30); Issue.record("Late response should fail") } catch {}
    #expect(session.result == nil && session.preferences == nil)
  }
}
