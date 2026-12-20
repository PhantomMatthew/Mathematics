import Foundation
import Testing

@testable import ExercitareClientCore

@Suite @MainActor
struct LearningStoreTests {
  private func directory() throws -> URL {
    let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appendingPathComponent(".learning-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
  @Test func reopenStableMutationAndAccountIsolation() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try LearningStore(scope: "api|alice", directory: root)
    try first.saveDraft("paper", .object(["answer": .string("draft")]))
    let id = try first.enqueue(
      "paper", path: "/learning/papers", method: "POST",
      body: .object(["id": .string("stable")]))
    let reopened = try LearningStore(scope: "api|alice", directory: root)
    #expect(reopened.pending.first?.id == id)
    #expect(reopened.drafts["paper"]?.fields["answer"] == .string("draft"))
    #expect(try LearningStore(scope: "api|bob", directory: root).pending.isEmpty)
    #expect(try LearningStore(scope: "other-api|alice", directory: root).drafts.isEmpty)
    _ = try await reopened.replay(
      sameAccount: { false },
      send: { _, _, _ in
        Issue.record("Cross-account replay")
        return .object([:])
      })
    #expect(reopened.pending.count == 1)
  }
  @Test func failureConflictNewDraftAndOrderedDependencies() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LearningStore(scope: "api|alice", directory: root)
    try store.saveDraft("work", .string("old"))
    let id = try store.enqueue(
      "work", path: "/learning/works", method: "POST", body: .string("immutable"))
    try store.enqueue("feedback", path: "/learning/works/one/feedback", method: "POST", body: .null)
    do {
      _ = try await store.replay(
        sameAccount: { true }, send: { _, _, _ in throw URLError(.notConnectedToInternet) })
      Issue.record("Expected failure")
    } catch {}
    #expect(store.pending.first?.state == "failed")
    let reopened = try LearningStore(scope: "api|alice", directory: root)
    try reopened.saveDraft("work", .string("new"))
    try reopened.retry(id)
    var paths: [String] = []
    _ = try await reopened.replay(
      sameAccount: { true },
      send: { path, _, body in
        paths.append(path)
        if paths.count == 1 { #expect(body == .string("immutable")) }
        return .object([:])
      })
    #expect(paths == ["/learning/works", "/learning/works/one/feedback"])
    #expect(reopened.drafts["work"]?.fields == .string("new"))
    let conflict = try reopened.enqueue(
      "work", path: "/learning/papers/one", method: "PUT", body: .string("old-version"))
    do {
      _ = try await reopened.replay(
        sameAccount: { true },
        send: { _, _, _ in throw APIClient.APIError.conflict(code: "OPTIMISTIC_LOCK") })
      Issue.record("Expected conflict")
    } catch {}
    try reopened.retry(conflict)
    #expect(reopened.pending.first?.state == "conflict")
    #expect(reopened.drafts["work"]?.fields == .string("new"))
  }
  @Test func crashDuringSendingRecoversSameMutation() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LearningStore(scope: "api|alice", directory: root)
    let id = try store.enqueue(
      "work", path: "/learning/works", method: "POST", body: .string("stable"))
    var state =
      try JSONSerialization.jsonObject(with: Data(contentsOf: store.file)) as! [String: Any]
    var pending = state["pending"] as! [[String: Any]]
    pending[0]["state"] = "sending"
    state["pending"] = pending
    try JSONSerialization.data(withJSONObject: state).write(to: store.file, options: .atomic)
    let reopened = try LearningStore(scope: "api|alice", directory: root)
    #expect(reopened.pending.first?.state == "queued")
    #expect(reopened.pending.first?.id == id)
    _ = try await reopened.replay(
      sameAccount: { true },
      send: { _, _, body in
        #expect(body == .string("stable"))
        return .null
      })
    #expect(try LearningStore(scope: "api|alice", directory: root).pending.isEmpty)
  }
  @Test func automaticRetryIsBoundedButManualRetryUsesSamePayload() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LearningStore(scope: "api|alice", directory: root)
    let id = try store.enqueue(
      "work", path: "/learning/works", method: "POST", body: .string("stable"))
    var count = 0
    for _ in 0..<5 {
      try store.prepareAutomaticRetry()
      do {
        _ = try await store.replay(
          sameAccount: { true },
          send: { _, _, _ in
            count += 1
            throw URLError(.notConnectedToInternet)
          })
      } catch {}
    }
    #expect(count == 3)
    #expect(store.pending.first?.state == "failed")
    try store.retry(id)
    _ = try await store.replay(
      sameAccount: { true },
      send: { _, _, body in
        #expect(body == .string("stable"))
        return .null
      })
    #expect(store.pending.isEmpty)
  }
}
