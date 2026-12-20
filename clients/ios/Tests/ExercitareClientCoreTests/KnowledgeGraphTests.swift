import Foundation
import Testing
@testable import ExercitareClientCore

struct KnowledgeGraphTests {
    private func kp(_ id: Int64, _ level: Int, parent: Int64? = nil, curriculum: Int = 1) -> KnowledgeNode {
        KnowledgeNode(point: KnowledgePoint(id: id, subjectID: 1, parentID: parent, name: "k\(id)",
                                            level: level, curriculumID: curriculum))
    }

    private func edge(_ id: Int64, _ a: Int64, _ b: Int64, _ type: String = "PREREQUISITE") -> KnowledgeEdge {
        KnowledgeEdge(id: id, fromKp: a, toKp: b, type: type, weight: 0.5)
    }

    /// 章 1 → 节 2 → 知识点 11..14；章 3 → 节 4 → 知识点 21（另一教材）；链 11→12→13→14，21 RELATED 12
    private func sample() -> KnowledgeGraph {
        let sec = KnowledgeNode(point: KnowledgePoint(id: 2, subjectID: 1, parentID: 1, name: "s", level: 2),
                                children: [kp(11, 3, parent: 2), kp(12, 3, parent: 2), kp(13, 3, parent: 2), kp(14, 3, parent: 2)])
        let ch1 = KnowledgeNode(point: KnowledgePoint(id: 1, subjectID: 1, name: "c1", level: 1), children: [sec])
        let sec2 = KnowledgeNode(point: KnowledgePoint(id: 4, subjectID: 1, parentID: 3, name: "s2", level: 2),
                                 children: [kp(21, 3, parent: 4, curriculum: 2)])
        let ch2 = KnowledgeNode(point: KnowledgePoint(id: 3, subjectID: 1, name: "c2", level: 1), children: [sec2])
        let forest = [SubjectTree(subject: Subject(id: 1, name: "数学"), roots: [ch1, ch2])]
        let edges = [edge(1, 11, 12), edge(2, 12, 13), edge(3, 13, 14), edge(4, 21, 12, "RELATED"),
                     edge(5, 1, 11), edge(6, 11, 12), edge(7, 99, 11), edge(8, 11, 14, "BOGUS")]
        return KnowledgeGraph.build(forest: forest, edges: edges)
    }

    @Test("只含 level-3 节点；非 level-3 端点/未知类型/重复/悬空边被丢弃；记录章")
    func build() {
        let g = sample()
        #expect(Set(g.nodes.map(\.id)) == [11, 12, 13, 14, 21])
        #expect(g.links.count == 4)
        #expect(g.node(11)?.chapterID == 1)
        #expect(g.node(21)?.chapterName == "c2")
    }

    @Test("邻域方向：前置沿入边、后继沿出边、RELATED 无向")
    func neighborhood() {
        let g = sample()
        #expect(g.neighborhood(of: 13, hops: 1, direction: .prerequisites) == [13: 0, 12: 1])
        #expect(g.neighborhood(of: 13, hops: 2, direction: .prerequisites) == [13: 0, 12: 1, 11: 2, 21: 2])
        #expect(g.neighborhood(of: 12, hops: 5, direction: .dependents) == [12: 0, 13: 1, 14: 2, 21: 1])
        #expect(Set(g.neighborhood(of: 12, hops: 1, direction: .both).keys) == [11, 12, 13, 21])
        #expect(g.neighborhood(of: 12, hops: 5, direction: .both, limit: 3).count == 3)
        #expect(g.neighborhood(of: 404, hops: 1, direction: .both).isEmpty)
    }

    @Test("resolve：教材/章节筛选、聚焦、未命中")
    func resolve() throws {
        let g = sample()
        guard case .ready(let c1) = g.resolve(KnowledgeGraphQuery(curriculumID: 1)) else { Issue.record("ready"); return }
        #expect(Set(c1.nodes.map(\.id)) == [11, 12, 13, 14])
        guard case .ready(let ch) = g.resolve(KnowledgeGraphQuery(chapterID: 3)) else { Issue.record("ready"); return }
        #expect(ch.nodes.map(\.id) == [21])
        guard case .ready(let f) = g.resolve(KnowledgeGraphQuery(focusID: 13, hops: 1, direction: .dependents)) else { Issue.record("ready"); return }
        #expect(Set(f.nodes.map(\.id)) == [13, 14])
        guard case .focusNotFound = g.resolve(KnowledgeGraphQuery(curriculumID: 1, focusID: 21)) else { Issue.record("nf"); return }
    }

    @Test("超过上限且无聚焦时要求缩小范围；聚焦邻域受上限截断")
    func cap() {
        let n = KnowledgeGraph.maxRenderableNodes + 50
        let nodes = (0..<n).map { KnowledgeGraphNode(id: Int64($0), name: "n\($0)", subjectID: 1) }
        let links = (1..<n).map { KnowledgeGraphLink(from: 0, to: Int64($0), kind: .prerequisite) }
        let g = KnowledgeGraph(nodes: nodes, links: links)
        guard case .requiresScope(let total) = g.resolve(KnowledgeGraphQuery()) else { Issue.record("scope"); return }
        #expect(total == n)
        guard case .ready(let f) = g.resolve(KnowledgeGraphQuery(focusID: 0, hops: 1, direction: .dependents)) else { Issue.record("ready"); return }
        #expect(f.nodes.count == KnowledgeGraph.maxRenderableNodes)
    }

    @Test("布局：确定性、范围内、前置在左；满载规模可完成")
    func layout() {
        let g = sample()
        let a = KnowledgeGraphLayout.compute(graph: g)
        let b = KnowledgeGraphLayout.compute(graph: g)
        #expect(a.positions == b.positions)
        #expect(a.positions.count == 5)
        for p in a.positions.values {
            #expect(p.x >= 0 && p.x <= a.size.width && p.y >= 0 && p.y <= a.size.height)
        }
        #expect(a.positions[11]!.x < a.positions[14]!.x)
        #expect(KnowledgeGraphLayout.compute(graph: KnowledgeGraph(nodes: [], links: [])).positions.isEmpty)

        let n = KnowledgeGraph.maxRenderableNodes
        let nodes = (0..<n).map { KnowledgeGraphNode(id: Int64($0), name: "n", subjectID: 1) }
        let ring = (0..<n).map { KnowledgeGraphLink(from: Int64($0), to: Int64(($0 + 1) % n), kind: .prerequisite) }
        let big = KnowledgeGraphLayout.compute(graph: KnowledgeGraph(nodes: nodes, links: ring))
        #expect(big.positions.count == n)
        #expect(big.positions.values.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    @Test("computeAsync 与同步结果一致")
    func asyncLayout() async {
        let g = sample()
        #expect(await KnowledgeGraphLayout.computeAsync(graph: g).positions == KnowledgeGraphLayout.compute(graph: g).positions)
    }
}
