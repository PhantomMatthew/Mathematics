import Foundation

/// 图谱边类型（knowledge_edges.type）。PREREQUISITE 有向：from 是 to 的前置；
/// RELATED / EXTENDS 在邻域遍历中按无向处理。
public enum KnowledgeEdgeKind: String, Sendable, CaseIterable {
    case prerequisite = "PREREQUISITE"
    case related = "RELATED"
    case extends = "EXTENDS"
}

/// 聚焦方向：前置（上游）/ 后继（下游）/ 双向。仅约束 PREREQUISITE 边。
public enum KnowledgeFocusDirection: String, Sendable, CaseIterable {
    case prerequisites
    case dependents
    case both
}

public struct KnowledgeGraphNode: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var subjectID: Int?
    public var curriculumID: Int?
    /// 所属章（level-1 祖先）；无则 nil
    public var chapterID: Int64?
    public var chapterName: String?

    public init(id: Int64, name: String, subjectID: Int? = nil, curriculumID: Int? = nil,
                chapterID: Int64? = nil, chapterName: String? = nil) {
        self.id = id
        self.name = name
        self.subjectID = subjectID
        self.curriculumID = curriculumID
        self.chapterID = chapterID
        self.chapterName = chapterName
    }
}

public struct KnowledgeGraphLink: Identifiable, Hashable, Sendable {
    public var from: Int64
    public var to: Int64
    public var kind: KnowledgeEdgeKind
    public var weight: Double

    public var id: String { "\(from)>\(to)#\(kind.rawValue)" }

    public init(from: Int64, to: Int64, kind: KnowledgeEdgeKind, weight: Double = 1) {
        self.from = from
        self.to = to
        self.kind = kind
        self.weight = weight
    }
}

/// 图谱筛选条件
public struct KnowledgeGraphQuery: Hashable, Sendable {
    public var subjectID: Int?
    /// 教材版本；nil 或 0 = 不限
    public var curriculumID: Int?
    public var chapterID: Int64?
    public var focusID: Int64?
    public var hops: Int
    public var direction: KnowledgeFocusDirection

    public init(subjectID: Int? = nil, curriculumID: Int? = nil, chapterID: Int64? = nil,
                focusID: Int64? = nil, hops: Int = 2, direction: KnowledgeFocusDirection = .both) {
        self.subjectID = subjectID
        self.curriculumID = curriculumID
        self.chapterID = chapterID
        self.focusID = focusID
        self.hops = hops
        self.direction = direction
    }
}

public enum KnowledgeGraphResolution: Sendable {
    case ready(KnowledgeGraph)
    /// 节点数超过上限且未限定章节/聚焦：要求用户缩小范围
    case requiresScope(totalNodes: Int)
    /// 聚焦点不存在于当前筛选范围
    case focusNotFound
}

/// 三级知识点（level 3）依赖图。纯值类型，可在任意线程构建。
public struct KnowledgeGraph: Sendable {
    /// 渲染上限：O(n²) 力导向布局在此规模内可在后台线程亚秒完成
    public static let maxRenderableNodes = 400

    public let nodes: [KnowledgeGraphNode]
    public let links: [KnowledgeGraphLink]
    private let index: [Int64: Int]

    public init(nodes: [KnowledgeGraphNode], links: [KnowledgeGraphLink]) {
        var seen = Set<Int64>()
        let unique = nodes.filter { seen.insert($0.id).inserted }
        self.nodes = unique
        let lookup = Dictionary(uniqueKeysWithValues: unique.enumerated().map { ($1.id, $0) })
        self.index = lookup
        var linkSeen = Set<String>()
        self.links = links.filter {
            $0.from != $0.to && lookup[$0.from] != nil && lookup[$0.to] != nil && linkSeen.insert($0.id).inserted
        }
    }

    public func node(_ id: Int64) -> KnowledgeGraphNode? { index[id].map { nodes[$0] } }
    public func contains(_ id: Int64) -> Bool { index[id] != nil }

    /// 从森林 + 边构建全量 level-3 图（只保留两端都是 level-3 的边）。
    /// level 缺失的叶子也视作知识点（旧数据兜底）。
    public static func build(forest: [SubjectTree], edges: [KnowledgeEdge]) -> KnowledgeGraph {
        var nodes: [KnowledgeGraphNode] = []
        for tree in forest {
            func walk(_ node: KnowledgeNode, chapter: KnowledgePoint?) {
                let chapter = chapter ?? (node.point.level == 1 ? node.point : nil)
                let isLeafKP = node.point.level == 3 || (node.point.level == nil && node.children.isEmpty)
                if isLeafKP {
                    nodes.append(KnowledgeGraphNode(
                        id: node.point.id, name: node.point.name,
                        subjectID: node.point.subjectID ?? tree.subject.id,
                        curriculumID: node.point.curriculumID,
                        chapterID: chapter?.id, chapterName: chapter?.name))
                }
                node.children.forEach { walk($0, chapter: chapter) }
            }
            tree.roots.forEach { walk($0, chapter: nil) }
        }
        let links = edges.compactMap { edge -> KnowledgeGraphLink? in
            guard let from = edge.fromKp, let to = edge.toKp,
                  let kind = edge.type.flatMap(KnowledgeEdgeKind.init(rawValue:)) else { return nil }
            return KnowledgeGraphLink(from: from, to: to, kind: kind, weight: edge.weight ?? 1)
        }
        return KnowledgeGraph(nodes: nodes, links: links)
    }

    /// 章列表（用于章节筛选器），按首次出现顺序
    public func chapters(subjectID: Int? = nil, curriculumID: Int? = nil) -> [(id: Int64, name: String)] {
        var seen = Set<Int64>()
        var result: [(Int64, String)] = []
        for node in nodes where Self.matches(node, subjectID: subjectID, curriculumID: curriculumID) {
            if let id = node.chapterID, seen.insert(id).inserted { result.append((id, node.chapterName ?? "")) }
        }
        return result
    }

    private static func matches(_ node: KnowledgeGraphNode, subjectID: Int?, curriculumID: Int?) -> Bool {
        if let subjectID, node.subjectID != subjectID { return false }
        if let curriculumID, curriculumID > 0, node.curriculumID != curriculumID { return false }
        return true
    }

    public func subgraph(ids: Set<Int64>) -> KnowledgeGraph {
        KnowledgeGraph(nodes: nodes.filter { ids.contains($0.id) },
                       links: links.filter { ids.contains($0.from) && ids.contains($0.to) })
    }

    /// N 跳邻域（BFS）。返回 id → 距离（焦点为 0）。
    /// PREREQUISITE：prerequisites 沿入边（from→to 中 to 的前置是 from）、dependents 沿出边；
    /// 其他类型无向遍历。`limit` 按距离优先截断。
    public func neighborhood(of focus: Int64, hops: Int, direction: KnowledgeFocusDirection,
                             limit: Int = KnowledgeGraph.maxRenderableNodes) -> [Int64: Int] {
        guard contains(focus), hops >= 0 else { return [:] }
        var adjacency: [Int64: [Int64]] = [:]
        for link in links {
            let forward = link.kind != .prerequisite || direction != .prerequisites   // from → to：from 的后继
            let backward = link.kind != .prerequisite || direction != .dependents     // to → from：to 的前置
            if forward { adjacency[link.from, default: []].append(link.to) }
            if backward { adjacency[link.to, default: []].append(link.from) }
        }
        var distance: [Int64: Int] = [focus: 0]
        var frontier = [focus]
        var depth = 0
        while !frontier.isEmpty, depth < hops, distance.count < limit {
            depth += 1
            var next: [Int64] = []
            for id in frontier {
                for neighbor in (adjacency[id] ?? []).sorted() where distance[neighbor] == nil {
                    guard distance.count < limit else { break }
                    distance[neighbor] = depth
                    next.append(neighbor)
                }
            }
            frontier = next
        }
        return distance
    }

    /// 按筛选条件得出待渲染子图；超限且无章节/聚焦时要求缩小范围
    public func resolve(_ query: KnowledgeGraphQuery) -> KnowledgeGraphResolution {
        let scoped = nodes.filter {
            Self.matches($0, subjectID: query.subjectID, curriculumID: query.curriculumID)
                && (query.chapterID == nil || $0.chapterID == query.chapterID)
        }
        let scopedGraph = subgraph(ids: Set(scoped.map(\.id)))
        if let focus = query.focusID {
            guard scopedGraph.contains(focus) else { return .focusNotFound }
            let ids = scopedGraph.neighborhood(of: focus, hops: query.hops, direction: query.direction)
            return .ready(scopedGraph.subgraph(ids: Set(ids.keys)))
        }
        if scopedGraph.nodes.count > Self.maxRenderableNodes {
            return .requiresScope(totalNodes: scopedGraph.nodes.count)
        }
        return .ready(scopedGraph)
    }
}
