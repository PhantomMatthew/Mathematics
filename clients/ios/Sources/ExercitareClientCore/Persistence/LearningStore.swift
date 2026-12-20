import Foundation

/// Durable JSON-only REST queue, deliberately separate from SyncEngine.
@MainActor
public final class LearningStore {
  public struct Draft: Codable, Sendable {
    public var revision: UUID
    public var fields: JSONValue
  }
  public struct Pending: Codable, Identifiable, Sendable {
    public var id: UUID
    public var key: String
    public var revision: UUID?
    public var path: String
    public var method: String
    public var body: JSONValue
    public var state: String
    public var error: String?
    public var attempts: Int? = 0
  }
  private struct State: Codable {
    var drafts: [String: Draft] = [:]
    var pending: [Pending] = []
  }
  public let scope: String
  public let file: URL
  private var state: State
  private var sending = false
  public var drafts: [String: Draft] { state.drafts }
  public var pending: [Pending] { state.pending }

  public init(scope: String, directory: URL? = nil) throws {
    self.scope = scope
    let root: URL
    if let directory {
      root = directory
    } else {
      let support = try FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask,
        appropriateFor: nil, create: true
      )
      root = support.appendingPathComponent("ExercitareLearning", isDirectory: true)
      let legacy = support.appendingPathComponent(LegacyAppIdentity.learningDirectory, isDirectory: true)
      if !FileManager.default.fileExists(atPath: root.path), FileManager.default.fileExists(atPath: legacy.path) {
        try? FileManager.default.copyItem(at: legacy, to: root)
      }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let name = Data(scope.utf8).base64EncodedString()
      .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
    file = root.appendingPathComponent("\(name).json")
    if FileManager.default.fileExists(atPath: file.path) {
      state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
    } else {
      state = State()
    }
    for i in state.pending.indices where state.pending[i].state == "sending" {
      state.pending[i].state = "queued"
    }
    try persist()
  }
  private func persist() throws {
    try JSONEncoder().encode(state).write(to: file, options: .atomic)
  }
  public func saveDraft(_ key: String, _ fields: JSONValue) throws {
    state.drafts[key] = Draft(revision: UUID(), fields: fields)
    try persist()
  }
  public func discardDraft(_ key: String) throws {
    state.drafts.removeValue(forKey: key)
    try persist()
  }
  @discardableResult
  public func enqueue(_ key: String, path: String, method: String, body: JSONValue) throws -> UUID {
    if let old = state.pending.first(where: {
      $0.path == path && $0.method == method && $0.body == body
    }) {
      return old.id
    }
    let id = UUID()
    state.pending.append(
      Pending(
        id: id, key: key, revision: state.drafts[key]?.revision,
        path: path, method: method, body: body, state: "queued"))
    try persist()
    return id
  }
  public func discard(_ id: UUID) throws {
    state.pending.removeAll { $0.id == id }
    try persist()
  }
  public func retry(_ id: UUID) throws {
    if let i = state.pending.firstIndex(where: { $0.id == id }),
      state.pending[i].state != "conflict"
    {
      state.pending[i].state = "queued"
      state.pending[i].attempts = 0
    }
    try persist()
  }
  public func prepareAutomaticRetry() throws {
    for i in state.pending.indices
    where state.pending[i].state == "failed" && (state.pending[i].attempts ?? 0) < 3 {
      state.pending[i].state = "queued"
    }
    try persist()
  }
  @discardableResult
  public func replay(
    limit: Int = 3,
    sameAccount: () async -> Bool,
    send: (String, String, JSONValue) async throws -> JSONValue
  ) async throws -> JSONValue? {
    guard !sending else { return nil }
    sending = true
    defer { sending = false }
    var result: JSONValue?
    for _ in 0..<limit {
      guard let next = state.pending.first, next.state == "queued", await sameAccount() else {
        break
      }
      state.pending[0].state = "sending"
      state.pending[0].attempts = (state.pending[0].attempts ?? 0) + 1
      try persist()
      do {
        result = try await send(next.path, next.method, next.body)
        if state.drafts[next.key]?.revision == next.revision {
          state.drafts.removeValue(forKey: next.key)
        }
        state.pending.removeFirst()
        try persist()
      } catch {
        let conflict: Bool
        if case APIClient.APIError.conflict = error {
          conflict = true
        } else {
          conflict = String(describing: error).contains("409")
        }
        state.pending[0].state = conflict ? "conflict" : "failed"
        state.pending[0].error = String(describing: error)
        try persist()
        throw error
      }
    }
    return result
  }
}
