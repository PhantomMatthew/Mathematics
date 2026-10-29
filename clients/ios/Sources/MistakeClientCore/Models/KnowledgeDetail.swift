import Foundation

public struct KnowledgePointStats: Codable, Hashable, Sendable {
    public var mistakeCount: Int
    public var unmasteredCount: Int
    public var status: KnowledgeOverlayStatus

    public init(mistakeCount: Int = 0, unmasteredCount: Int = 0, status: KnowledgeOverlayStatus = .untouched) {
        self.mistakeCount = mistakeCount
        self.unmasteredCount = unmasteredCount
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case mistakeCount = "mistake_count"
        case unmasteredCount = "unmastered_count"
        case status
    }
}

public struct KnowledgePointDetail: Codable, Identifiable, Hashable, Sendable {
    public var kp: KnowledgePoint
    public var summary: String
    public var formulas: [String]
    public var examples: [String]
    public var prereqs: [KnowledgePoint]
    public var successors: [KnowledgePoint]
    public var myStats: KnowledgePointStats

    public var id: Int64 { kp.id }

    public init(kp: KnowledgePoint, summary: String = "", formulas: [String] = [], examples: [String] = [],
                prereqs: [KnowledgePoint] = [], successors: [KnowledgePoint] = [],
                myStats: KnowledgePointStats = KnowledgePointStats()) {
        self.kp = kp
        self.summary = summary
        self.formulas = formulas
        self.examples = examples
        self.prereqs = prereqs
        self.successors = successors
        self.myStats = myStats
    }

    enum CodingKeys: String, CodingKey {
        case kp, summary, formulas, examples, prereqs, successors
        case myStats = "my_stats"
    }
}

public enum KnowledgeLineageDirection: String, Codable, CaseIterable, Sendable {
    case prereq
    case successors
    case both
}

public struct LineageNode: Codable, Identifiable, Hashable, Sendable {
    public var kp: KnowledgePoint
    public var depth: Int
    public var edgeType: String
    public var myStatus: KnowledgeOverlayStatus?

    public var id: Int64 { kp.id }

    public init(kp: KnowledgePoint, depth: Int = 0, edgeType: String = "", myStatus: KnowledgeOverlayStatus? = nil) {
        self.kp = kp
        self.depth = depth
        self.edgeType = edgeType
        self.myStatus = myStatus
    }

    enum CodingKeys: String, CodingKey {
        case kp, depth
        case edgeType = "edge_type"
        case myStatus = "my_status"
    }
}

public struct KnowledgeLineage: Codable, Hashable, Sendable {
    public var rootID: Int64
    public var prereqChain: [LineageNode]
    public var successors: [LineageNode]

    public init(rootID: Int64, prereqChain: [LineageNode] = [], successors: [LineageNode] = []) {
        self.rootID = rootID
        self.prereqChain = prereqChain
        self.successors = successors
    }

    enum CodingKeys: String, CodingKey {
        case rootID = "root_id"
        case prereqChain = "prereq_chain"
        case successors
    }
}

public struct WeakPrereq: Codable, Identifiable, Hashable, Sendable {
    public var kp: KnowledgePoint
    public var depth: Int
    public var unmasteredCount: Int
    public var totalLapses: Int

    public var id: Int64 { kp.id }

    public init(kp: KnowledgePoint, depth: Int = 0, unmasteredCount: Int = 0, totalLapses: Int = 0) {
        self.kp = kp
        self.depth = depth
        self.unmasteredCount = unmasteredCount
        self.totalLapses = totalLapses
    }

    enum CodingKeys: String, CodingKey {
        case kp, depth
        case unmasteredCount = "unmastered_count"
        case totalLapses = "total_lapses"
    }
}

public struct KnowledgeDiagnosis: Codable, Hashable, Sendable {
    public var kpID: Int64
    public var weakPrereqs: [WeakPrereq]
    public var advice: String

    public init(kpID: Int64, weakPrereqs: [WeakPrereq] = [], advice: String = "") {
        self.kpID = kpID
        self.weakPrereqs = weakPrereqs
        self.advice = advice
    }

    enum CodingKeys: String, CodingKey {
        case kpID = "kp_id"
        case weakPrereqs = "weak_prereqs"
        case advice
    }
}
