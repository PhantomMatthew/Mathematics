import Foundation

extension JSONValue {
    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var displayText: String {
        switch self {
        case .string(let value): return value
        case .int(let value): return String(value)
        case .number(let value): return String(value)
        case .bool(let value): return String(value)
        case .null: return ""
        default: return ""
        }
    }
}

public struct CompetitionLevel: Identifiable, Hashable, Sendable {
    public let code: String
    public let name: String
    public let stages: [String]
    public var id: String { code }

    init(_ json: JSONValue) {
        code = json["code"]?.stringValue ?? ""
        name = json["name"]?.stringValue ?? ""
        stages = json["stages"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }
}

public struct CompetitionTrack: Identifiable, Hashable, Sendable {
    public let id: Int
    public let subjectID: Int
    public let code: String
    public let name: String
    public let levels: [CompetitionLevel]
    public let reviewStatus: String
    public var joined: Bool

    init(_ json: JSONValue) {
        id = Int(json["id"]?.intValue ?? 0)
        subjectID = Int(json["subject_id"]?.intValue ?? 0)
        code = json["code"]?.stringValue ?? ""
        name = json["name"]?.stringValue ?? ""
        levels = json["levels"]?.arrayValue?.map(CompetitionLevel.init) ?? []
        reviewStatus = json["review_status"]?.stringValue ?? ""
        joined = json["joined"]?.boolValue ?? false
    }
}

public struct CompetitionTrackPage: Sendable {
    public let tracks: [CompetitionTrack]
    public let allowed: Bool
    public let reason: String

    init(_ json: JSONValue) {
        tracks = json["tracks"]?.arrayValue?.map(CompetitionTrack.init) ?? []
        allowed = json["access"]?["allowed"]?.boolValue ?? false
        reason = json["access"]?["reason"]?.stringValue ?? ""
    }
}

public struct CompetitionNode: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let parentID: Int64?
    public let name: String
    public let level: Int
    public let competitionLevel: String
    public let summary: String

    init(_ json: JSONValue) {
        id = json["id"]?.intValue ?? 0
        parentID = json["parent_id"]?.intValue
        name = json["name"]?.stringValue ?? ""
        level = Int(json["level"]?.intValue ?? 0)
        competitionLevel = json["competition_level"]?.stringValue ?? ""
        summary = json["summary"]?.stringValue ?? ""
    }
}

public struct CompetitionTree: Sendable {
    public let track: CompetitionTrack
    public let nodes: [CompetitionNode]

    init(_ json: JSONValue) {
        track = CompetitionTrack(json["track"] ?? .object([:]))
        nodes = json["nodes"]?.arrayValue?.map(CompetitionNode.init) ?? []
    }
}

public struct CompetitionTag: Identifiable, Hashable, Sendable {
    public let id: Int
    public let code: String
    public let facet: String
    public let subjectID: Int
    public let trackID: Int
    public let name: String
    public let organizer: String
    public let stages: [String]
    public let whitelistYears: [Int]

    init(_ json: JSONValue) {
        id = Int(json["id"]?.intValue ?? 0)
        code = json["code"]?.stringValue ?? ""
        facet = json["facet"]?.stringValue ?? ""
        subjectID = Int(json["subject_id"]?.intValue ?? 0)
        trackID = Int(json["track_id"]?.intValue ?? 0)
        name = json["name"]?.stringValue ?? ""
        organizer = json["organizer"]?.stringValue ?? ""
        stages = json["stages"]?.arrayValue?.compactMap(\.stringValue) ?? []
        whitelistYears = json["whitelist_years"]?.arrayValue?.compactMap { $0.intValue.map(Int.init) } ?? []
    }
}

public struct ContentProblemPart: Identifiable, Hashable, Sendable {
    public let label: String
    public let prompt: String
    public let promptLatex: String
    public let answerType: String
    public let options: [String]
    public let answer: String
    public let solution: String
    public let maxScore: Double
    public let rubric: [JSONValue]

    public var id: String { label }
    init(_ json: JSONValue) {
        label = json["label"]?.stringValue ?? ""
        prompt = json["prompt"]?["text"]?.stringValue ?? ""
        promptLatex = json["prompt"]?["latex"]?.stringValue ?? ""
        answerType = json["answer_type"]?.stringValue ?? ""
        options = json["options"]?.arrayValue?.compactMap(\.stringValue) ?? []
        answer = json["answer"]?.stringValue ?? ""
        solution = json["solution"]?.stringValue ?? ""
        maxScore = json["max_score"]?.doubleValue ?? 0
        rubric = json["rubric"]?.arrayValue ?? []
    }
}

public struct ContentProblem: Sendable {
    public let title: String
    public let stem: String
    public let stemLatex: String
    public let codeBlocks: [JSONValue]
    public let images: [String]
    public let parts: [ContentProblemPart]
    public let kpIDs: [Int64]
    public let stages: [String]
    public let difficulty: Int
    public let tagIDs: [Int]
    public let proposedTags: [JSONValue]
    public let competitionLevel: String
    public let provenance: [String: JSONValue]
    public let rights: [String: JSONValue]

    init(_ json: JSONValue) {
        title = json["title"]?.stringValue ?? ""
        stem = json["stem"]?["text"]?.stringValue ?? ""
        stemLatex = json["stem"]?["latex"]?.stringValue ?? ""
        codeBlocks = json["code_blocks"]?.arrayValue ?? []
        images = json["images"]?.arrayValue?.compactMap(\.stringValue) ?? []
        parts = json["parts"]?.arrayValue?.map(ContentProblemPart.init) ?? []
        kpIDs = json["kp_ids"]?.arrayValue?.compactMap(\.intValue) ?? []
        stages = json["stages"]?.arrayValue?.compactMap(\.stringValue) ?? []
        difficulty = Int(json["difficulty"]?.intValue ?? 0)
        tagIDs = json["tag_ids"]?.arrayValue?.compactMap { $0.intValue.map(Int.init) } ?? []
        proposedTags = json["proposed_tags"]?.arrayValue ?? []
        competitionLevel = json["competition_level"]?.stringValue ?? ""
        provenance = json["provenance"]?.objectValue ?? [:]
        rights = json["rights"]?.objectValue ?? [:]
    }
}

public struct ContentPaperItem: Identifiable, Hashable, Sendable {
    public let contentID: String
    public let revision: Int
    public var id: String { contentID }
    init(_ json: JSONValue) {
        contentID = json["content_id"]?.stringValue ?? ""
        revision = Int(json["revision"]?.intValue ?? 0)
    }
}

public struct ContentPaperSection: Identifiable, Sendable {
    public let title: String
    public let items: [ContentPaperItem]
    public var id: String { title }
    init(_ json: JSONValue) {
        title = json["title"]?.stringValue ?? ""
        items = json["items"]?.arrayValue?.map(ContentPaperItem.init) ?? []
    }
}

public struct ContentPaper: Sendable {
    public let title: String
    public let contestTagID: Int
    public let year: Int
    public let round: String
    public let durationMinutes: Int
    public let stages: [String]
    public let competitionLevel: String
    public let trackID: Int
    public let sections: [ContentPaperSection]
    public let instructions: String
    public let rights: [String: JSONValue]

    init(_ json: JSONValue) {
        title = json["title"]?.stringValue ?? ""
        contestTagID = Int(json["contest_tag_id"]?.intValue ?? 0)
        year = Int(json["year"]?.intValue ?? 0)
        round = json["round"]?.stringValue ?? ""
        durationMinutes = Int(json["duration_minutes"]?.intValue ?? 0)
        stages = json["stages"]?.arrayValue?.compactMap(\.stringValue) ?? []
        competitionLevel = json["competition_level"]?.stringValue ?? ""
        trackID = Int(json["track_id"]?.intValue ?? 0)
        sections = json["sections"]?.arrayValue?.map(ContentPaperSection.init) ?? []
        instructions = json["instructions"]?.stringValue ?? ""
        rights = json["rights"]?.objectValue ?? [:]
    }
}

public struct ContentDocument: Identifiable, Sendable {
    public let id: String
    public let kind: String
    public let subjectID: Int
    public let revision: Int
    public let publishedRevision: Int?
    public let status: String
    public let reviewNote: String
    public let origin: String
    public let problem: ContentProblem?
    public let paper: ContentPaper?

    public var title: String { problem?.title ?? paper?.title ?? id }

    init(_ json: JSONValue) {
        id = json["id"]?.stringValue ?? ""
        kind = json["kind"]?.stringValue ?? ""
        subjectID = Int(json["subject_id"]?.intValue ?? 0)
        revision = Int(json["revision"]?.intValue ?? 0)
        publishedRevision = json["published_revision"]?.intValue.map(Int.init)
        status = json["status"]?.stringValue ?? ""
        reviewNote = json["review_note"]?.stringValue ?? ""
        origin = json["origin"]?.stringValue ?? ""
        problem = json["problem"].map(ContentProblem.init)
        paper = json["paper"].map(ContentPaper.init)
    }
}

public struct ContentPage: Sendable {
    public let items: [ContentDocument]
    public let canReview: Bool
    public let canManageReviewers: Bool
    public let nextCursor: String

    init(_ json: JSONValue) {
        items = json["items"]?.arrayValue?.map(ContentDocument.init) ?? []
        canReview = json["can_review"]?.boolValue ?? false
        canManageReviewers = json["can_manage_reviewers"]?.boolValue ?? false
        nextCursor = json["next_cursor"]?.stringValue ?? ""
    }
}

public struct CompetitionClient: Sendable {
    private let service: any NotebookService

    public init(service: any NotebookService) { self.service = service }

    private func call(_ path: String, _ method: String = "GET", _ body: JSONValue? = nil) async throws -> JSONValue {
        guard let scope = await service.notebookScope() else {
            throw APIClient.APIError.unauthorized(code: "LOGIN_REQUIRED")
        }
        return try await service.scopedNotebookRequest(path: path, method: method, body: body, scope: scope)
    }

    public func tracks() async throws -> CompetitionTrackPage {
        CompetitionTrackPage(try await call("/competition/tracks"))
    }

    public func setEnrollment(trackID: Int, joined: Bool) async throws {
        _ = try await call("/competition/tracks/\(trackID)/enrollment", "PUT", .object(["joined": .bool(joined)]))
    }

    public func tree(trackID: Int) async throws -> CompetitionTree {
        CompetitionTree(try await call("/competition/tracks/\(trackID)/tree"))
    }

    public func tags(subjectID: Int = 0, facet: String = "") async throws -> [CompetitionTag] {
        var query = "limit=200"
        if subjectID > 0 { query += "&subject_id=\(subjectID)" }
        if !facet.isEmpty { query += "&facet=\(facet)" }
        let json = try await call("/competition/tags?\(query)")
        return json["tags"]?.arrayValue?.map(CompetitionTag.init) ?? []
    }

    public func content(kind: String, scope: String = "published", subjectID: Int = 0, trackID: Int = 0, kpID: Int64 = 0) async throws -> ContentPage {
        var query = "kind=\(kind)&scope=\(scope)&limit=50"
        if subjectID > 0 { query += "&subject_id=\(subjectID)" }
        if trackID > 0 { query += "&track_id=\(trackID)" }
        if kpID > 0 { query += "&kp_id=\(kpID)" }
        return ContentPage(try await call("/knowledge/content?\(query)"))
    }

    public func document(id: String, kind: String, reveal: Bool = false) async throws -> ContentDocument {
        ContentDocument(try await call("/knowledge/content/\(id)?kind=\(kind)&reveal=\(reveal)"))
    }

    public func save(id: String, kind: String, subjectID: Int, revision: Int, body: JSONValue) async throws -> ContentDocument {
        let payload = JSONValue.object([
            "id": .string(id), "kind": .string(kind), "subject_id": .int(Int64(subjectID)),
            "base_revision": .int(Int64(revision)), kind: body,
        ])
        return ContentDocument(try await call(revision == 0 ? "/knowledge/content" : "/knowledge/content/\(id)", revision == 0 ? "POST" : "PUT", payload))
    }

    public func action(_ action: String, document: ContentDocument, extra: [String: JSONValue] = [:]) async throws -> ContentDocument {
        var body = extra
        body["kind"] = .string(document.kind)
        body["base_revision"] = .int(Int64(document.revision))
        return ContentDocument(try await call("/knowledge/content/\(document.id)/\(action)", "POST", .object(body)))
    }

    public func createPractice(paper: ContentDocument? = nil, problems: [ContentDocument] = [], requestID: UUID) async throws -> UUID {
        var body: [String: JSONValue] = ["source": .string("BANK"), "bank_request_id": .string(requestID.uuidString.lowercased())]
        if let paper {
            body["bank_paper_id"] = .string(paper.id)
            body["bank_paper_revision"] = .int(Int64(paper.publishedRevision ?? paper.revision))
        } else {
            body["bank_problems"] = .array(problems.map { .object(["content_id": .string($0.id), "revision": .int(Int64($0.publishedRevision ?? $0.revision))]) })
        }
        let json = try await call("/practice/sets", "POST", .object(body))
        guard let id = json["set_id"]?.stringValue.flatMap(UUID.init(uuidString:)) else {
            throw APIClient.APIError.decoding("missing set_id")
        }
        return id
    }

    public func createAssignment(classID: String, title: String, paper: ContentDocument, review: Bool) async throws {
        _ = try await call("/classes/\(classID)/assignments", "POST", .object([
            "title": .string(title), "kind": .string("bank_paper"), "bank_paper_id": .string(paper.id),
            "bank_paper_revision": .int(Int64(paper.publishedRevision ?? paper.revision)),
            "answer_review_enabled": .bool(review),
            "time_limit_s": .int(Int64(paper.paper?.durationMinutes ?? 60) * 60),
        ]))
    }

    public func shareAnswers(assignmentID: String, shared: Bool) async throws {
        _ = try await call("/me/assignments/\(assignmentID)/answer-share", "PUT", .object(["shared": .bool(shared)]))
    }

    public func answers(assignmentID: String, studentID: String) async throws -> PracticeResult {
        let json = try await call("/assignments/\(assignmentID)/students/\(studentID)/answers")
        return try JSONCoding.makeDecoder().decode(PracticeResult.self, from: JSONCoding.makeEncoder().encode(json))
    }

    public func reviewAnswer(assignmentID: String, studentID: String, attemptID: UUID, ratio: Double, comment: String, version: Int) async throws {
        _ = try await call("/assignments/\(assignmentID)/students/\(studentID)/answers/\(attemptID.uuidString.lowercased())/review", "POST", .object([
            "score_ratio": .number(ratio), "comment": .string(comment), "expected_version": .int(Int64(version)),
        ]))
    }

    public func reviewers() async throws -> [JSONValue] {
        try await call("/knowledge/content/reviewers")["items"]?.arrayValue ?? []
    }

    public func grantReviewer(id: UUID, userID: String, kind: String, subjectID: Int, trackID: Int, stage: String, evidence: String) async throws {
        _ = try await call("/knowledge/content/reviewers", "POST", .object([
            "id": .string(id.uuidString.lowercased()), "user_id": .string(userID), "kind": .string(kind),
            "subject_id": .int(Int64(subjectID)), "track_id": .int(Int64(trackID)), "stage": .string(stage),
            "evidence_note": .string(evidence),
        ]))
    }

    public func revokeReviewer(id: String, reason: String) async throws {
        _ = try await call("/knowledge/content/reviewers/\(id)/revoke", "POST", .object(["reason": .string(reason)]))
    }
}

public enum CompetitionEditorCodec {
    public static func codeBlocks(original: ContentProblem?, originalText: String, editedText: String) -> [JSONValue] {
        if let original, editedText == originalText { return original.codeBlocks }
        if editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        return [.object(["language": .string("text"), "source": .string(editedText)])]
    }

    public static func paperSections(original: ContentPaper?, selectedIDs: Set<String>, available: [ContentDocument]) -> [JSONValue] {
        let originalIDs = Set(original?.sections.flatMap { $0.items.map(\.contentID) } ?? [])
        if let original, originalIDs.count == selectedIDs.count, selectedIDs.isSuperset(of: originalIDs) {
            return original.sections.map { section in
                .object([
                    "title": .string(section.title),
                    "items": .array(section.items.map { .object(["content_id": .string($0.contentID), "revision": .int(Int64($0.revision))]) }),
                ])
            }
        }
        var sections: [(title: String, items: [JSONValue])] = []
        for section in original?.sections ?? [] {
            let items = section.items.filter { selectedIDs.contains($0.contentID) }.map {
                JSONValue.object(["content_id": .string($0.contentID), "revision": .int(Int64($0.revision))])
            }
            if !items.isEmpty { sections.append((section.title, items)) }
        }
        let additions = available.filter { selectedIDs.contains($0.id) && !originalIDs.contains($0.id) }
        if !additions.isEmpty {
            if sections.isEmpty { sections.append(("试题", [])) }
            sections[0].items.append(contentsOf: additions.map {
                .object(["content_id": .string($0.id), "revision": .int(Int64($0.publishedRevision ?? $0.revision))])
            })
        }
        return sections.map { .object(["title": .string($0.title), "items": .array($0.items)]) }
    }
}
