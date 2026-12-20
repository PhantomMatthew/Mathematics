import Foundation
import Testing

@testable import ExercitareClientCore

@Suite(.serialized)
struct NotebookAPITests {
  @Test func learnerAuthIsPublicAndReturnsStandardTokenShape() async throws {
    let device = UUID()
    let api = APIClient(configuration: .init(baseURL: URL(string:"https://stub.local")!,deviceID:device),
      session:StubURLProtocolSupport.makeSession(),tokenProvider:{"must-not-be-sent"})
    StubURLProtocol.setHandler(forPath:"/auth/learner/handoff/preview") { request in
      #expect(request.value(forHTTPHeaderField:"Authorization") == nil)
      return StubURLProtocolSupport.jsonResponse(request,json:#"{"child_id":"learner","requested_scopes":["read_summary"]}"#)
    }
    let preview = try await api.previewLearnerHandoff(code:"one-use")
    #expect(preview["child_id"] == .string("learner"))
    StubURLProtocol.setHandler(forPath:"/auth/learner/handoff/accept") { request in
      #expect(request.value(forHTTPHeaderField:"Authorization") == nil)
      let body = try JSONCoding.makeDecoder().decode(JSONValue.self,from:StubURLProtocolSupport.bodyData(request)!)
      #expect(body["device_id"] == .string(device.uuidString.lowercased()))
      #expect(body["granted_scopes"] == .array([.string("read_summary")]))
      return StubURLProtocolSupport.jsonResponse(request,json:#"{"access_token":"access","refresh_token":"refresh","access_token_ttl_s":1800,"refresh_token_ttl_s":3600,"user":{"id":"11f11111-1111-4111-8111-111111111111","created_at":"2026-10-29T00:00:00Z"}}"#)
    }
    let pair = try await api.learnerLogin(credentials:.object([
      "code":.string("one-use"),"username":.string("learner_one"),"password":.string("a-private-password"),
      "confirmed":.bool(true),"granted_scopes":.array([.string("read_summary")]),
    ]))
    #expect(pair.refreshToken == "refresh")
    #expect(pair.user?.createdAt != nil)
  }
  @Test func scopedReplayChecksActualTokenNotStaleIdentity() async throws {
    let alice = "11f11111-1111-4111-8111-111111111111"
    let bob = "22f22222-2222-4222-8222-222222222222"
    func token(_ id: String) -> String {
      "header."
        + Data("{\"sub\":\"\(id)\"}".utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "") + ".signature"
    }
    let aliceToken = token(alice)
    let bobToken = token(bob)
    let api = APIClient(
      configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
      session: StubURLProtocolSupport.makeSession(), tokenProvider: { bobToken },
      notebookIdentityProvider: { aliceToken })
    #expect(await api.notebookScope() == "https://stub.local|\(alice)")
    do {
      _ = try await api.scopedNotebookRequest(
        path: "/learning/works", method: "POST",
        body: .object(["id": .string("stable")]), scope: "https://stub.local|\(alice)")
      Issue.record("Cross-account request must fail before HTTP")
    } catch { #expect(error as? APIClient.APIError == .unauthorized(code: "ACCOUNT_CHANGED")) }
  }
  private func client() -> APIClient {
    APIClient(
      configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
      session: StubURLProtocolSupport.makeSession(), tokenProvider: { "token" })
  }
  @Test func smartFiltersPreserveWireTypes() throws {
    let tag = "d17b86e1-c491-4205-8a1c-c12b0d853fc9"
    let filters = try NotebookInput.filters([
      "subject_id": "2", "kp_id": "12,13", "tag_ids": tag,
      "mastery": "REVIEWING", "archived": "only",
    ])
    #expect(filters["subject_id"] == .int(2))
    #expect(filters["kp_ids"] == .array([.int(12), .int(13)]))
    #expect(filters["tag_ids"] == .array([.string(tag)]))
    #expect(filters["mastery"] == .string("REVIEWING"))
    #expect(filters["archived"] == .string("only"))
    #expect(throws: (any Error).self) { try NotebookInput.filters(["archived": "true"]) }
    #expect(throws: (any Error).self) { try NotebookInput.filters(["mastery": "5"]) }
  }
  @Test func dossierEnvelopeAndExplicitNullCorrectnessSurviveTransport() async throws {
    let route = "/mistakes/notebook-api-case/learning-record"
    StubURLProtocol.setHandler(forPath: route) { request in
      #expect(request.httpMethod == "PUT")
      let body = try JSONCoding.makeDecoder().decode(
        JSONValue.self, from: StubURLProtocolSupport.bodyData(request)!)
      #expect(body["dossier"]?["personal_note"] == .string("draft"))
      #expect(body["original_content"] == nil)
      #expect(body["dossier"]?["original_answer"] == nil)
      return StubURLProtocolSupport.jsonResponse(
        request, json: #"{"updated_at":"2026-10-29T00:00:00Z"}"#)
    }
    _ = try await client().notebookRequest(
      path: route, method: "PUT",
      body: .object([
        "dossier": .object(["personal_note": .string("draft")]),
        "base_updated_at": .string("2026-10-28T00:00:00Z"),
      ]))
    let attemptRoute = "/mistakes/notebook-api-case/attempts"
    StubURLProtocol.setHandler(forPath: attemptRoute) { request in
      let body = try JSONCoding.makeDecoder().decode(
        JSONValue.self, from: StubURLProtocolSupport.bodyData(request)!)
      #expect(body["is_correct"] == .null)
      #expect(body["id"] == .string("stable-id"))
      return StubURLProtocolSupport.jsonResponse(request, json: #"{"id":"stable-id"}"#)
    }
    _ = try await client().notebookRequest(
      path: attemptRoute, method: "POST",
      body: .object(["id": .string("stable-id"), "is_correct": .null]))
  }
  @Test func emptyMembershipAndQueryResponse() async throws {
    let route = "/notebooks/notebook-api-case/mistakes/m1"
    StubURLProtocol.setHandler(forPath: route) { request in
      #expect(request.httpMethod == "DELETE")
      return StubURLProtocolSupport.jsonResponse(request, status: 204, json: "")
    }
    #expect(try await client().notebookRequest(path: route, method: "DELETE") == .object([:]))
    StubURLProtocol.setHandler(forPath: "/study/report") { request in
      #expect(
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
          == "30")
      return StubURLProtocolSupport.jsonResponse(
        request, json: #"{"mastery_evidence":"self_reported"}"#)
    }
    let result = try await client().notebookRequest(path: "/study/report?days=30")
    #expect(result["mastery_evidence"] == .string("self_reported"))
  }
}
