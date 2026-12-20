import Foundation

/// 布局结果：坐标位于 [0, size] 的画布空间
public struct KnowledgeGraphLayout: Sendable {
    public var positions: [Int64: CGPoint]
    public var size: CGSize

    public init(positions: [Int64: CGPoint], size: CGSize) {
        self.positions = positions
        self.size = size
    }

    /// 纯函数、确定性（无随机数）：先按 PREREQUISITE 层次（前置在左）摆放初值，
    /// 再做 Fruchterman–Reingold 力导向迭代。O(iterations · n²)，n 受 maxRenderableNodes 约束。
    public static func compute(graph: KnowledgeGraph, iterations: Int? = nil) -> KnowledgeGraphLayout {
        let n = graph.nodes.count
        guard n > 0 else { return KnowledgeGraphLayout(positions: [:], size: .zero) }
        let side = max(400.0, 90.0 * Double(n).squareRoot() * 2.2)
        let size = CGSize(width: side, height: side)
        if n == 1 {
            return KnowledgeGraphLayout(positions: [graph.nodes[0].id: CGPoint(x: side / 2, y: side / 2)], size: size)
        }
        let ids = graph.nodes.map(\.id)
        let idx = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })

        // 层次初值：最长前置路径（Kahn，环内节点保持层 0 起的松弛上限 n 防死循环）
        var layer = [Int](repeating: 0, count: n)
        let prereqEdges = graph.links.filter { $0.kind == .prerequisite }
        for _ in 0..<min(n, 32) {
            var changed = false
            for link in prereqEdges {
                let f = idx[link.from]!, t = idx[link.to]!
                if layer[t] < layer[f] + 1 && layer[f] + 1 < n { layer[t] = layer[f] + 1; changed = true }
            }
            if !changed { break }
        }
        let maxLayer = max(1, layer.max() ?? 1)
        var perLayer = [Int: Int]()
        var x = [Double](repeating: 0, count: n)
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let slot = perLayer[layer[i], default: 0]
            perLayer[layer[i]] = slot + 1
            x[i] = side * (0.1 + 0.8 * Double(layer[i]) / Double(maxLayer))
            y[i] = side * (0.1 + 0.8 * Double((slot * 7919) % 97) / 96.0)
        }

        let area = side * side
        let k = (area / Double(n)).squareRoot() * 0.6
        var temperature = side / 10
        let rounds = iterations ?? (n > 250 ? 80 : 150)
        let cooling = temperature / Double(rounds + 1)
        let edgeIndex = graph.links.map { (idx[$0.from]!, idx[$0.to]!, $0.weight) }
        var dx = [Double](repeating: 0, count: n)
        var dy = [Double](repeating: 0, count: n)

        for _ in 0..<rounds {
            for i in 0..<n { dx[i] = 0; dy[i] = 0 }
            for i in 0..<n {
                for j in (i + 1)..<n {
                    var ddx = x[i] - x[j], ddy = y[i] - y[j]
                    var dist2 = ddx * ddx + ddy * ddy
                    if dist2 < 0.01 {   // 重合点：按索引确定性推开
                        ddx = Double(i - j) * 0.1; ddy = 0.1; dist2 = ddx * ddx + ddy * ddy
                    }
                    let dist = dist2.squareRoot()
                    let force = k * k / dist
                    let fx = ddx / dist * force, fy = ddy / dist * force
                    dx[i] += fx; dy[i] += fy; dx[j] -= fx; dy[j] -= fy
                }
            }
            for (a, b, w) in edgeIndex {
                let ddx = x[a] - x[b], ddy = y[a] - y[b]
                let dist = max((ddx * ddx + ddy * ddy).squareRoot(), 0.01)
                let force = dist * dist / k * (0.5 + 0.5 * min(max(w, 0), 1))
                let fx = ddx / dist * force, fy = ddy / dist * force
                dx[a] -= fx; dy[a] -= fy; dx[b] += fx; dy[b] += fy
            }
            for i in 0..<n {
                let disp = max((dx[i] * dx[i] + dy[i] * dy[i]).squareRoot(), 0.01)
                let step = min(disp, temperature)
                x[i] = min(max(x[i] + dx[i] / disp * step, 20), side - 20)
                y[i] = min(max(y[i] + dy[i] / disp * step, 20), side - 20)
            }
            temperature = max(temperature - cooling, 0.5)
        }
        var positions: [Int64: CGPoint] = [:]
        for (i, id) in ids.enumerated() { positions[id] = CGPoint(x: x[i], y: y[i]) }
        return KnowledgeGraphLayout(positions: positions, size: size)
    }

    /// 主线程之外计算（Task.detached）
    public static func computeAsync(graph: KnowledgeGraph, iterations: Int? = nil) async -> KnowledgeGraphLayout {
        await Task.detached(priority: .userInitiated) { compute(graph: graph, iterations: iterations) }.value
    }
}
