import Foundation
import Testing

@testable import MistakeClientCore

private actor FamilyStub: NotebookService {
  var identity: String? = "env|parent"
  var calls: [(String, String, JSONValue?)] = []
  var fail = false
  var suspended: CheckedContinuation<JSONValue, Never>?
  var suspendSummary = false
  var paginate = false
  func paginateAudit() { paginate = true }
  func notebookScope() -> String? { identity }
  func setIdentity(_ value: String?) { identity = value }
  func setFailure(_ value: Bool) { fail = value }
  func holdSummary() { suspendSummary = true }
  func resumeSummary() {
    suspended?.resume(returning: .object(["overview": .object(["count": .int(99)])]))
    suspended = nil
  }
  func waiting() -> Bool { suspended != nil }
  func notebookRequest(path: String, method: String, body: JSONValue?) async throws -> JSONValue {
    calls.append((path, method, body))
    if path.hasPrefix("/family/audit?"), paginate {
      return .object([
        "items": .array([.object(["id": .string(path.contains("cursor=") ? "second" : "first")])]),
        "next_cursor": .string(path.contains("cursor=") ? "" : "next-page"),
      ])
    }
    if path.hasSuffix("/summary"), suspendSummary {
      return await withCheckedContinuation { suspended = $0 }
    }
    if method == "POST", fail { throw NotebookInput.InputError.invalid("offline") }
    if path == "/family/profile" { return .object(["enabled": .bool(false)]) }
    if path.hasSuffix("/preview") {
      return .object([
        "parent_name": .string("家长"), "requested_scopes": .array([.string("read_summary")]),
      ])
    }
    return .object(["items": .array([])])
  }
}

@MainActor
struct FamilyWorkspaceTests {
  @Test func historyFollowsCursorPagesRatherThanTruncating() async throws {
    let service = FamilyStub()
    let model = FamilyWorkspaceModel(service: service)
    await model.initialize()
    await service.paginateAudit()
    let result = try await model.collection("/family/audit")
    #expect(result["items"]?.familyRows.map { $0.familyText("id") } == ["first", "second"])
  }
  private func child(_ id: String, _ permissions: [String] = []) -> JSONValue {
    .object([
      "child_id": .string(id), "nickname": .string(id),
      "granted_scopes": .array(permissions.map(JSONValue.string)),
    ])
  }
  @Test func recipientNeedsPreviewAndActiveSubsetConsentNotEnrollment() async {
    let service = FamilyStub()
    let model = FamilyWorkspaceModel(service: service)
    await model.initialize()
    #expect(await service.calls.allSatisfy { !$0.0.contains("/children") })
    await model.createChild("孩子", grade: 3, declaration: true)
    #expect(await model.createInvitation(["read_summary"], relationship: "parent") == nil)
    #expect(await service.calls.allSatisfy { $0.1 != "POST" })
    await model.accept(["read_summary"], confirmed: true)
    #expect(await service.calls.allSatisfy { !$0.0.hasSuffix("/accept") })
    await model.previewCode("opaque-secret")
    await model.accept(["manage_plans"], confirmed: true)
    await model.accept(["read_summary"], confirmed: false)
    #expect(await service.calls.allSatisfy { !$0.0.hasSuffix("/accept") })
    await model.accept(["read_summary"], confirmed: true)
    let paths = await service.calls.map(\.0)
    #expect(
      paths.firstIndex(of: "/family/invitations/preview")! < paths.firstIndex(
        of: "/family/invitations/accept")!)
    #expect(model.preview == .null)
    #expect(model.pending.isEmpty)
  }
  @Test func enablingRequiresExplicitDeclaration() async {
    let service = FamilyStub()
    let model = FamilyWorkspaceModel(service: service)
    await model.initialize()
    await model.enable("家长", declaration: false)
    #expect(await service.calls.allSatisfy { $0.1 != "PUT" })
    await model.enable("家长", declaration: true)
    let call = await service.calls.first { $0.1 == "PUT" }
    #expect(call?.2?["guardian_declaration"] == .bool(true))
  }
  @Test(arguments: ["child", "capture", "plan"])
  func failedCreationFreezesPayloadAndUUIDUntilAcknowledged(_ kind: String) async {
    let service = FamilyStub()
    let model = FamilyWorkspaceModel(service: service)
    await model.initialize()
    model.select(child("a", FamilyWorkspaceModel.permissions.map(\.0)))
    await service.setFailure(true)
    await model.run {
      try await model.stableWrite(kind, path: "/family/test", fields: ["name": .string("original")])
    }
    #expect(model.locked(kind))
    await service.setFailure(false)
    await model.run {
      try await model.stableWrite(kind, path: "/family/test", fields: ["name": .string("changed")])
    }
    let posts = await service.calls.filter { $0.1 == "POST" }
    #expect(posts.count == 2)
    #expect(posts[0].2 == posts[1].2)
    #expect(UUID(uuidString: posts[0].2?.familyText("id") ?? "") != nil)
    #expect(!model.locked(kind))
    await service.setFailure(true)
    await model.run {
      try await model.stableWrite(
        kind, path: "/family/test", fields: ["name": .string("second uncertain request")])
    }
    let abandoned = model.pending[model.key(kind)]?["id"]
    model.abandon(model.key(kind))
    await service.setFailure(false)
    await model.run {
      try await model.stableWrite(
        kind, path: "/family/test", fields: ["name": .string("changed after explicit abandonment")])
    }
    let last = await service.calls.last { $0.1 == "POST" }
    #expect(last?.2?["id"] != abandoned)
    #expect(last?.2?["name"] == .string("changed after explicit abandonment"))
  }
  @Test func childSwitchDiscardsLateSummaryAndClearsPriorChild() async {
    let service = FamilyStub()
    let model = FamilyWorkspaceModel(service: service)
    await model.initialize()
    model.profile = .object(["enabled": .bool(true)])
    model.select(child("a", ["read_summary"]))
    await service.holdSummary()
    let request = Task { await model.loadSummary() }
    while !(await service.waiting()) { await Task.yield() }
    model.select(child("b"))
    await service.resumeSummary()
    await request.value
    #expect(model.summary == .null)
    #expect(model.childID == "b")
    #expect(!model.can("read_summary"))
  }
  @Test func changedAccountDiscardsLateSummaryAndDeniedCaptureDoesNotSend() async {
    let service = FamilyStub()
    let model = FamilyWorkspaceModel(service: service)
    await model.initialize()
    model.profile = .object(["enabled": .bool(true)])
    model.select(child("a"))
    await model.capture(["source_mistake_id": .string("own-question")])
    #expect(await service.calls.allSatisfy { !$0.0.hasSuffix("/mistakes") })
    model.select(child("a", ["read_summary"]))
    await service.holdSummary()
    let request = Task { await model.loadSummary() }
    while !(await service.waiting()) { await Task.yield() }
    await service.setIdentity("other-env|parent")
    await service.resumeSummary()
    await request.value
    #expect(model.summary == .null)
  }
  @Test func independentParentCannotExpandSharingButLearnerCan() async {
    let model = FamilyWorkspaceModel(service: FamilyStub())
    await model.initialize()
    let relation: JSONValue = .object([
      "parent_id": .string("parent"), "child_id": .string("learner"), "managed_child": .bool(false),
    ])
    #expect(!model.mayEdit(relation))
    model.scope = "env|learner"
    #expect(model.mayEdit(relation))
  }
  @Test func sourceCopySendsOnlyOwnReferenceAndLabelsProvenance() async {
    let service = FamilyStub()
    let model = FamilyWorkspaceModel(service: service)
    await model.initialize()
    model.profile = .object(["enabled": .bool(true)])
    model.select(child("a", ["assist_capture"]))
    await model.capture(["source_mistake_id": .string("own-question")])
    let post = await service.calls.first { $0.1 == "POST" }
    if case .object(let payload) = post?.2 {
      #expect(Set(payload.keys) == Set(["id", "source_mistake_id"]))
    } else {
      Issue.record("Expected source-copy body")
    }
    #expect(model.notice.contains("PARENT_ASSISTED"))
    #expect(model.acknowledged["capture:a"] == 1)
  }
  @Test func invalidInputsDoNotFreezeUnsendablePayload() async {
    let service = FamilyStub()
    let model = FamilyWorkspaceModel(service: service)
    await model.initialize()
    model.profile = .object(["enabled": .bool(true)])
    model.select(child("a", ["assist_capture", "manage_plans"]))
    await model.capture(["subject_id": .int(0), "content": .object(["stem_text": .string("")])])
    await model.createPlan([
      "name": .string(""), "exam_date": .string("bad"), "minutes_per_day": .int(0),
    ])
    #expect(await service.calls.allSatisfy { $0.1 != "POST" })
    #expect(model.pending.isEmpty)
  }
}
