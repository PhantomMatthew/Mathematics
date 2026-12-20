import Foundation

/// GET /mistakes 的服务端检索参数（在线检索用；常规浏览走本地库）。
public struct MistakeListQuery: Sendable {
    public var q: String?
    public var tagIDs: [UUID]
    public var createdFrom: Date?
    public var createdTo: Date?
    public var archived: ArchivedMode
    public var subjectID: Int?
    public var kpID: Int64?
    public var cursor: String?
    public var limit: Int?

    public init(q: String? = nil, tagIDs: [UUID] = [], createdFrom: Date? = nil, createdTo: Date? = nil,
                archived: ArchivedMode = .exclude, subjectID: Int? = nil, kpID: Int64? = nil,
                cursor: String? = nil, limit: Int? = nil) {
        self.q = q
        self.tagIDs = tagIDs
        self.createdFrom = createdFrom
        self.createdTo = createdTo
        self.archived = archived
        self.subjectID = subjectID
        self.kpID = kpID
        self.cursor = cursor
        self.limit = limit
    }

    /// 校验并转为 query items；非法参数在本地抛 VALIDATION_FAILED，不浪费一次请求。
    func queryItems() throws -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let raw = q {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count > MistakeFilter.maxQueryLength || trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                throw APIClient.APIError.badRequest(code: "VALIDATION_FAILED", message: "搜索词需 ≤50 字符且不含控制字符")
            }
            if !trimmed.isEmpty { items.append(URLQueryItem(name: "q", value: trimmed)) }
        }
        guard tagIDs.count <= MistakeFilter.maxTagFilters else {
            throw APIClient.APIError.badRequest(code: "VALIDATION_FAILED", message: "最多按 10 个标签筛选")
        }
        if !tagIDs.isEmpty {
            items.append(URLQueryItem(name: "tag_ids", value: tagIDs.map { $0.uuidString.lowercased() }.joined(separator: ",")))
        }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        if let createdFrom { items.append(URLQueryItem(name: "created_from", value: formatter.string(from: createdFrom))) }
        if let createdTo { items.append(URLQueryItem(name: "created_to", value: formatter.string(from: createdTo))) }
        if archived != .exclude { items.append(URLQueryItem(name: "archived", value: archived.rawValue)) }
        if let subjectID { items.append(URLQueryItem(name: "subject_id", value: String(subjectID))) }
        if let kpID { items.append(URLQueryItem(name: "kp_id", value: String(kpID))) }
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let limit {
            guard (1...100).contains(limit) else {
                throw APIClient.APIError.badRequest(code: "VALIDATION_FAILED", message: "limit 须在 1...100")
            }
            items.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        return items
    }
}

public struct MistakePage: Decodable, Sendable {
    public var items: [Mistake]
    public var nextCursor: String?
    public var hasMore: Bool?

    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
        case hasMore = "has_more"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([Mistake].self, forKey: .items) ?? []
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore)
    }
}

extension TagRules {
    /// REST 错误 → TagRules.Violation（TAG_NAME_INVALID/DUPLICATE/LIMIT_*/READONLY/NOT_FOUND、413）；其余原样返回。
    static func mapRESTError(_ error: Error) -> Error {
        guard let api = error as? APIClient.APIError else { return error }
        switch api {
        case .tagNotFound: return Violation.notFound
        case .batchTooLarge: return Violation.batchTooLarge
        case .badRequest(let code, _), .conflict(let code):
            return code.flatMap(Violation.init(rawValue:)) ?? error
        default: return error
        }
    }
}

// MARK: - 标签 / 批量 REST（在线直调；UI 仍以本地库 + 同步为主）

extension APIClient {
    private func tagCall<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch { throw TagRules.mapRESTError(error) }
    }

    private func idText(_ id: UUID) -> String { id.uuidString.lowercased() }

    /// GET /tags：自有 + 系统预置（只读），附 mistake_count
    public func listTags() async throws -> [Tag] {
        struct Response: Decodable { let items: [Tag]? }
        let response: Response = try await tagCall {
            try await request(path: "/tags", method: "GET", body: nil as Empty?, authorized: true)
        }
        return response.items ?? []
    }

    /// POST /tags（201）：名称先本地规范化（trim 后 1..20 字符），非法直接抛 .nameInvalid
    public func createTag(id: UUID? = nil, name: String, sortOrder: Int? = nil) async throws -> Tag {
        guard let normalized = TagRules.normalizedName(name) else { throw TagRules.Violation.nameInvalid }
        struct Body: Encodable {
            let id: String?
            let name: String
            let sortOrder: Int?
            enum CodingKeys: String, CodingKey {
                case id, name
                case sortOrder = "sort_order"
            }
        }
        return try await tagCall {
            try await request(path: "/tags", method: "POST",
                              body: Body(id: id.map(idText), name: normalized, sortOrder: sortOrder), authorized: true)
        }
    }

    /// PATCH /tags/{id}：rename 和/或 sort_order（仅传非 nil 字段）
    public func updateTag(id: UUID, name: String? = nil, sortOrder: Int? = nil) async throws -> Tag {
        var normalized: String?
        if let name {
            guard let value = TagRules.normalizedName(name) else { throw TagRules.Violation.nameInvalid }
            normalized = value
        }
        struct Body: Encodable {
            let name: String?
            let sortOrder: Int?
            enum CodingKeys: String, CodingKey {
                case name
                case sortOrder = "sort_order"
            }
        }
        return try await tagCall {
            try await request(path: "/tags/\(idText(id))", method: "PATCH",
                              body: Body(name: normalized, sortOrder: sortOrder), authorized: true)
        }
    }

    /// DELETE /tags/{id}：返回被摘除该标签的错题数
    @discardableResult
    public func deleteTag(id: UUID) async throws -> Int {
        struct Response: Decodable {
            let detachedMistakes: Int?
            enum CodingKeys: String, CodingKey { case detachedMistakes = "detached_mistakes" }
        }
        let response: Response = try await tagCall {
            try await request(path: "/tags/\(idText(id))", method: "DELETE", body: nil as Empty?, authorized: true)
        }
        return response.detachedMistakes ?? 0
    }

    /// PUT /mistakes/{id}/tags/{tag_id}（幂等）：返回最新错题
    public func addTag(mistakeID: UUID, tagID: UUID) async throws -> Mistake {
        try await tagCall {
            try await request(path: "/mistakes/\(idText(mistakeID))/tags/\(idText(tagID))", method: "PUT",
                              body: nil as Empty?, authorized: true)
        }
    }

    /// DELETE /mistakes/{id}/tags/{tag_id}（幂等）：返回最新错题
    public func removeTag(mistakeID: UUID, tagID: UUID) async throws -> Mistake {
        try await tagCall {
            try await request(path: "/mistakes/\(idText(mistakeID))/tags/\(idText(tagID))", method: "DELETE",
                              body: nil as Empty?, authorized: true)
        }
    }

    /// POST /mistakes/batch：逐项结果，部分成功仍为 200（失败项看 results[].status/code）；
    /// ids 去重后 1..100，超限本地抛 .batchTooLarge（与服务端 413 一致）。
    public func batchMistakes(ids: [UUID], action: MistakeBatchAction) async throws -> MistakeBatchResult {
        var seen = Set<UUID>()
        let unique = ids.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else {
            throw APIError.badRequest(code: "VALIDATION_FAILED", message: "ids 不能为空")
        }
        guard unique.count <= TagRules.maxBatchIDs else { throw TagRules.Violation.batchTooLarge }
        struct Body: Encodable {
            let ids: [String]
            let action: String
            let tagID: String?
            enum CodingKeys: String, CodingKey {
                case ids, action
                case tagID = "tag_id"
            }
        }
        let name: String
        var tagID: UUID?
        switch action {
        case .addTag(let id): name = "add_tag"; tagID = id
        case .removeTag(let id): name = "remove_tag"; tagID = id
        case .archive: name = "archive"
        case .unarchive: name = "unarchive"
        case .delete: name = "delete"
        }
        return try await tagCall {
            try await request(path: "/mistakes/batch", method: "POST",
                              body: Body(ids: unique.map(idText), action: name, tagID: tagID.map(idText)),
                              authorized: true)
        }
    }

    /// GET /mistakes：服务端检索（q/tag_ids/created_from/created_to/archived 等）
    public func listMistakes(_ query: MistakeListQuery = MistakeListQuery()) async throws -> MistakePage {
        try await request(path: "/mistakes", method: "GET", query: try query.queryItems(),
                          body: nil as Empty?, authorized: true)
    }
}
