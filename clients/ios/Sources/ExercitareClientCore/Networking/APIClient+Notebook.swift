import Foundation

public protocol NotebookService: Sendable {
  func notebookImage(reference:String,scope:String) async throws -> Data
  func notebookScope() async -> String?
  func scopedNotebookRequest(path: String, method: String, body: JSONValue?, scope: String)
    async throws -> JSONValue
  func notebookRequest(path: String, method: String, body: JSONValue?) async throws -> JSONValue
}
extension NotebookService {
  public func notebookImage(reference:String,scope:String) async throws -> Data {
    throw NotebookInput.InputError.invalid("当前环境不支持受保护原图读取")
  }
  public func notebookScope() async -> String? { nil }
  public func scopedNotebookRequest(path: String, method: String, body: JSONValue?, scope: String)
    async throws -> JSONValue
  {
    guard await notebookScope() == scope else {
      throw APIClient.APIError.unauthorized(code: "ACCOUNT_CHANGED")
    }
    return try await notebookRequest(path: path, method: method, body: body)
  }
}

extension APIClient: NotebookService {
  public func scopedNotebookRequest(path: String, method: String, body: JSONValue?, scope: String)
    async throws -> JSONValue
  {
    let components = URLComponents(string: path)
    if method == "DELETE" {
      let _: Empty = try await request(
        path: components?.path ?? path, method: method,
        query: components?.queryItems ?? [], body: body, authorized: true,
        retryTransientFailures: false, expectedNotebookScope: scope)
      return .object([:])
    }
    return try await request(
      path: components?.path ?? path, method: method,
      query: components?.queryItems ?? [], body: body, authorized: true,
      retryTransientFailures: false, expectedNotebookScope: scope)
  }
  public func notebookRequest(path: String, method: String = "GET", body: JSONValue? = nil)
    async throws -> JSONValue
  {
    let components = URLComponents(string: path)
    let route = components?.path ?? path
    let query = components?.queryItems ?? []
    if method == "DELETE"
      || (method == "PUT" && route.contains("/mistakes/") && route.hasPrefix("/notebooks/"))
    {
      let _: Empty = try await request(
        path: route, method: method, query: query,
        body: body, authorized: true, retryTransientFailures: false)
      return .object([:])
    }
    return try await request(
      path: route, method: method, query: query,
      body: body, authorized: true, retryTransientFailures: false)
  }
}

public enum NotebookInput {
  public static let dossierKeys = [
    "term", "chapter", "source_title", "question_number",
    "correct_answer", "correction_note", "personal_note",
  ]

  public static func filters(_ fields: [String: String]) throws -> JSONValue {
    var result: [String: JSONValue] = [:]
    let subject = fields["subject_id", default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
    if !subject.isEmpty {
      guard let number = Int64(subject) else { throw InputError.invalid("subject_id") }
      result["subject_id"] = .int(number)
    }
    if let kp = fields["kp_id"], !kp.isEmpty {
      result["kp_ids"] = .array(
        try kp.split(separator: ",").map {
          guard let id = Int64($0.trimmingCharacters(in: .whitespaces)) else {
            throw InputError.invalid("知识点 ID")
          }
          return .int(id)
        })
    }
    if let mastery = fields["mastery"], !mastery.isEmpty {
      guard ["UNMASTERED", "REVIEWING", "MASTERED"].contains(mastery) else {
        throw InputError.invalid("掌握度 UNMASTERED / REVIEWING / MASTERED")
      }
      result["mastery"] = .string(mastery)
    }
    if let q = fields["q"], !q.isEmpty { result["q"] = .string(q) }
    if let tags = fields["tag_ids"], !tags.isEmpty {
      result["tag_ids"] = .array(
        try tags.split(separator: ",").map {
          let id = $0.trimmingCharacters(in: .whitespaces)
          guard UUID(uuidString: id) != nil else {
            throw InputError.invalid("tag_ids")
          }
          return .string(id)
        })
    }
    if let archived = fields["archived"], !archived.isEmpty {
      guard ["exclude", "include", "only"].contains(archived) else {
        throw InputError.invalid("归档 exclude / include / only")
      }
      result["archived"] = .string(archived)
    }
    if let causes = fields["causes"], !causes.isEmpty {
      result["causes"] = .array(
        causes.split(separator: ",").map {
          .string($0.trimmingCharacters(in: .whitespaces))
        })
    }
    return .object(result)
  }

  public enum InputError: Error, LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
      switch self {
      case .invalid(let field): return "请检查输入：\(field)"
      }
    }
  }
}
