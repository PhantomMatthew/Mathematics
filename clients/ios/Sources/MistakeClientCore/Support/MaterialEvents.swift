import Foundation

@MainActor
public final class MaterialEvents {
  private let send: AnalyticsSession.Send
  private let sameAccount: @MainActor () async -> Bool
  private let deviceID: String
  private var pending: [(Date, JSONValue)] = []
  private var revision: JSONValue?
  private var generation = 0
  private var sending = false
  public init(
    deviceID: String, send: @escaping AnalyticsSession.Send,
    sameAccount: @escaping @MainActor () async -> Bool
  ) {
    self.deviceID = deviceID
    self.send = send
    self.sameAccount = sameAccount
  }
  public func clear() {
    generation += 1
    pending = []
    revision = nil
  }
  public func observe(_ preferences: JSONValue?) {
    let next =
      preferences?["enabled"] == .bool(true)
        && preferences?["semantic_events_enabled"] == .bool(true)
        && preferences?["events_policy_version"] == .string("material-open-v1")
      ? preferences?["revision"] : nil
    if next != revision {
      clear()
      revision = next
    }
  }
  public func opened(_ materialID: String) async {
    let token = generation
    guard await sameAccount() else {
      clear()
      return
    }
    guard token == generation else { return }
    guard let preferences = try? await send("/learning/analytics/preferences", "GET", nil) else {
      return
    }
    guard await sameAccount(), token == generation else {
      clear()
      return
    }
    observe(preferences)
    guard revision != nil else { return }
    let now = Date()
    pending.removeAll { now.timeIntervalSince($0.0) >= 86400 }
    if pending.count >= 100 { pending.removeFirst() }
    pending.append(
      (
        now,
        .object([
          "id": .string(UUID().uuidString.lowercased()), "kind": .string("material.opened"),
          "source_id": .string(materialID),
          "occurred_at": .string(ISO8601DateFormatter().string(from: now)),
        ])
      ))
    await flush()
  }
  public func flush() async {
    pending.removeAll { Date().timeIntervalSince($0.0) >= 86400 }
    guard !sending, let revision, !pending.isEmpty else { return }
    sending = true
    defer { sending = false }
    let token = generation
    let batch = Array(pending.prefix(20))
    do {
      guard await sameAccount() else {
        clear()
        return
      }
      let result = try await send(
        "/learning/analytics/events", "POST",
        .object([
          "device_id": .string(deviceID), "consent_revision": revision,
          "events": .array(batch.map { $0.1 }),
        ]))
      guard await sameAccount(), token == generation,
        result["consent_revision"] == revision
      else {
        clear()
        return
      }
      let ids = Set(batch.compactMap { $0.1["id"]?.stringValue })
      pending.removeAll { ids.contains($0.1["id"]?.stringValue ?? "") }
    } catch let error as APIClient.APIError {
      switch error {
      case .transport, .serverError, .rateLimited: break
      default: clear()
      }
      if !(await sameAccount()) { clear() }
    } catch {
      if !(await sameAccount()) { clear() }
    }
  }
}
