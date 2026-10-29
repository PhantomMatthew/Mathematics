import 'package:math_mistakes/core/models/catalog.dart';

/// Pure-Dart knowledge graph model, scoping and layered layout.
///
/// Performance budget (documented, enforced by the constants below):
/// * Whole-graph layout is only allowed up to [kFullGraphNodeLimit] nodes;
///   larger graphs require a focus KP or a chapter scope.
/// * A rendered scope never exceeds [kMaxRenderedNodes] nodes (the rest is
///   dropped breadth-first and flagged as truncated). Each node is a widget,
///   so this keeps a frame well under 16 ms on mid-range devices.
/// * Layout is O(sweeps * (V + E)) and always runs off the UI thread via
///   `compute` in the page.
const int kFullGraphNodeLimit = 1500;
const int kMaxRenderedNodes = 300;

abstract final class GraphEdgeType {
  static const String prerequisite = 'PREREQUISITE';
  static const String related = 'RELATED';
  static const String extendsType = 'EXTENDS';
}

/// up = prerequisites of the focus, down = dependents, both = either.
enum GraphDirection { up, down, both }

class GraphNode {
  const GraphNode({
    required this.id,
    required this.name,
    this.parentId,
    this.sortOrder = 0,
  });

  final int id;
  final String name;
  final int? parentId;
  final int sortOrder;
}

class GraphEdge {
  const GraphEdge({
    required this.from,
    required this.to,
    required this.type,
    this.weight = 1,
  });

  /// [from] is the prerequisite of [to].
  final int from;
  final int to;
  final String type;
  final double weight;

  bool get symmetric => type == GraphEdgeType.related;
}

class GraphScopeRequired implements Exception {
  const GraphScopeRequired(this.nodeCount);

  final int nodeCount;

  @override
  String toString() =>
      'GraphScopeRequired: $nodeCount nodes need a focus or chapter scope';
}

class GraphSubset {
  const GraphSubset({
    required this.nodes,
    required this.edges,
    this.truncated = false,
  });

  final List<GraphNode> nodes;
  final List<GraphEdge> edges;

  /// True when [kMaxRenderedNodes] cut the scope short.
  final bool truncated;
}

class KnowledgeGraph {
  KnowledgeGraph._(this.nodes, this.edges)
    : _out = _index(edges, (edge) => edge.from),
      _in = _index(edges, (edge) => edge.to);

  /// Builds the graph of [level]-level points of [subjectId] (every point of
  /// the subject when it has none at that level, as older catalogs carry no
  /// levels). Edges with a missing endpoint, self loops and duplicates are
  /// dropped.
  factory KnowledgeGraph.build({
    required Iterable<KnowledgePoint> points,
    required Iterable<KnowledgeEdge> edges,
    int? subjectId,
    int level = 3,
  }) {
    final scoped = [
      for (final point in points)
        if (subjectId == null || point.subjectId == subjectId) point,
    ];
    final atLevel = scoped.where((point) => point.level == level).toList();
    final chosen = atLevel.isEmpty ? scoped : atLevel;
    final nodes = <int, GraphNode>{
      for (final point in chosen)
        point.id: GraphNode(
          id: point.id,
          name: point.name,
          parentId: point.parentId,
          sortOrder: point.sortOrder ?? 0,
        ),
    };
    final seen = <String>{};
    final kept = <GraphEdge>[];
    for (final edge in edges) {
      final from = edge.fromKp;
      final to = edge.toKp;
      if (from == null ||
          to == null ||
          from == to ||
          !nodes.containsKey(from) ||
          !nodes.containsKey(to)) {
        continue;
      }
      final type = edge.type ?? GraphEdgeType.prerequisite;
      if (seen.add('$from>$to:$type')) {
        kept.add(
          GraphEdge(
            from: from,
            to: to,
            type: type,
            weight: (edge.weight ?? 1).toDouble(),
          ),
        );
      }
    }
    return KnowledgeGraph._(nodes, kept);
  }

  final Map<int, GraphNode> nodes;
  final List<GraphEdge> edges;
  final Map<int, List<GraphEdge>> _out;
  final Map<int, List<GraphEdge>> _in;

  bool get requiresScope => nodes.length > kFullGraphNodeLimit;

  /// Level-2 style groupings that actually contain graph nodes.
  List<int> get chapterIds {
    final ids = <int>{
      for (final node in nodes.values)
        if (node.parentId != null) node.parentId!,
    };
    return ids.toList()..sort();
  }

  /// Resolves what to draw. Throws [GraphScopeRequired] for huge graphs
  /// without [focusId] / [chapterId].
  GraphSubset select({
    int? focusId,
    int? chapterId,
    int hops = 2,
    GraphDirection direction = GraphDirection.both,
    int maxNodes = kMaxRenderedNodes,
  }) {
    final cap = maxNodes.clamp(1, kMaxRenderedNodes);
    if (focusId != null && nodes.containsKey(focusId)) {
      return _subset(neighborhood(focusId, hops, direction, cap));
    }
    if (chapterId != null) {
      final ids =
          (nodes.values.where((node) => node.parentId == chapterId).toList()
                ..sort(_byOrder))
              .map((node) => node.id)
              .toList();
      return _subset(ids.take(cap).toList(), truncated: ids.length > cap);
    }
    if (requiresScope) {
      throw GraphScopeRequired(nodes.length);
    }
    final ids = (nodes.values.toList()..sort(_byOrder))
        .map((node) => node.id)
        .toList();
    return _subset(ids.take(cap).toList(), truncated: ids.length > cap);
  }

  /// Breadth-first N-hop neighbourhood, focus first, stopping at [maxNodes].
  /// RELATED edges are symmetric and followed in every direction.
  List<int> neighborhood(
    int focusId,
    int hops,
    GraphDirection direction, [
    int maxNodes = kMaxRenderedNodes,
  ]) {
    if (!nodes.containsKey(focusId)) {
      return const [];
    }
    final order = <int>[focusId];
    final seen = <int>{focusId};
    var frontier = <int>[focusId];
    for (var depth = 0; depth < hops && frontier.isNotEmpty; depth++) {
      final next = <int>[];
      for (final current in frontier) {
        for (final other in _adjacent(current, direction)) {
          if (order.length >= maxNodes) {
            return order;
          }
          if (seen.add(other)) {
            order.add(other);
            next.add(other);
          }
        }
      }
      frontier = next;
    }
    return order;
  }

  /// True when the neighbourhood was cut by [maxNodes].
  bool neighborhoodTruncated(
    int focusId,
    int hops,
    GraphDirection direction, [
    int maxNodes = kMaxRenderedNodes,
  ]) {
    final capped = neighborhood(focusId, hops, direction, maxNodes).length;
    return capped >= maxNodes &&
        neighborhood(focusId, hops, direction, maxNodes + 1).length > maxNodes;
  }

  Iterable<int> _adjacent(int id, GraphDirection direction) sync* {
    final wantUp = direction != GraphDirection.down;
    final wantDown = direction != GraphDirection.up;
    for (final edge in _in[id] ?? const <GraphEdge>[]) {
      if (wantUp || edge.symmetric) {
        yield edge.from;
      }
    }
    for (final edge in _out[id] ?? const <GraphEdge>[]) {
      if (wantDown || edge.symmetric) {
        yield edge.to;
      }
    }
  }

  GraphSubset _subset(List<int> ids, {bool? truncated}) {
    final keep = ids.toSet();
    return GraphSubset(
      nodes: [for (final id in ids) nodes[id]!],
      edges: [
        for (final edge in edges)
          if (keep.contains(edge.from) && keep.contains(edge.to)) edge,
      ],
      truncated: truncated ?? ids.length >= kMaxRenderedNodes,
    );
  }

  static int _byOrder(GraphNode left, GraphNode right) {
    final byOrder = left.sortOrder.compareTo(right.sortOrder);
    return byOrder != 0 ? byOrder : left.id.compareTo(right.id);
  }

  static Map<int, List<GraphEdge>> _index(
    List<GraphEdge> edges,
    int Function(GraphEdge) key,
  ) {
    final result = <int, List<GraphEdge>>{};
    for (final edge in edges) {
      result.putIfAbsent(key(edge), () => []).add(edge);
    }
    return result;
  }
}

/// Isolate-sendable layout input (plain lists only).
class GraphLayoutInput {
  const GraphLayoutInput({
    required this.nodeIds,
    required this.edgePairs,
    this.xGap = 160,
    this.yGap = 96,
    this.sweeps = 4,
  });

  final List<int> nodeIds;

  /// Flattened `[from, to, from, to, ...]` of ordering (non-RELATED) edges.
  final List<int> edgePairs;
  final double xGap;
  final double yGap;
  final int sweeps;

  factory GraphLayoutInput.fromSubset(GraphSubset subset) {
    return GraphLayoutInput(
      nodeIds: [for (final node in subset.nodes) node.id],
      edgePairs: [
        for (final edge in subset.edges)
          if (!edge.symmetric) ...[edge.from, edge.to],
      ],
    );
  }
}

/// Node id -> `[x, y]` centre, x centred on 0. Top-level so it can be passed
/// to `compute`.
Map<int, List<double>> layoutKnowledgeGraph(GraphLayoutInput input) {
  final ids = input.nodeIds;
  final known = ids.toSet();
  final out = <int, List<int>>{for (final id in ids) id: []};
  final inn = <int, List<int>>{for (final id in ids) id: []};
  for (var i = 0; i + 1 < input.edgePairs.length; i += 2) {
    final from = input.edgePairs[i];
    final to = input.edgePairs[i + 1];
    if (from != to && known.contains(from) && known.contains(to)) {
      out[from]!.add(to);
      inn[to]!.add(from);
    }
  }

  // Break cycles: drop DFS back edges so longest-path layering terminates.
  final removed = <int>{};
  final state = <int, int>{};
  for (final root in ids) {
    if (state[root] != null) {
      continue;
    }
    final stack = <(int, int)>[(root, 0)];
    state[root] = 1;
    while (stack.isNotEmpty) {
      final (node, index) = stack.removeLast();
      final children = out[node]!;
      if (index >= children.length) {
        state[node] = 2;
        continue;
      }
      stack.add((node, index + 1));
      final child = children[index];
      final childState = state[child];
      if (childState == 1) {
        removed.add(node * 1000003 + child);
      } else if (childState == null) {
        state[child] = 1;
        stack.add((child, 0));
      }
    }
  }
  bool alive(int from, int to) => !removed.contains(from * 1000003 + to);

  // Longest-path layering (Kahn order).
  final indegree = <int, int>{
    for (final id in ids) id: inn[id]!.where((from) => alive(from, id)).length,
  };
  final layer = <int, int>{for (final id in ids) id: 0};
  final queue = [
    for (final id in ids)
      if (indegree[id] == 0) id,
  ];
  for (var head = 0; head < queue.length; head++) {
    final node = queue[head];
    for (final child in out[node]!) {
      if (!alive(node, child)) {
        continue;
      }
      if (layer[child]! < layer[node]! + 1) {
        layer[child] = layer[node]! + 1;
      }
      indegree[child] = indegree[child]! - 1;
      if (indegree[child] == 0) {
        queue.add(child);
      }
    }
  }

  final layers = <int, List<int>>{};
  for (final id in ids) {
    layers.putIfAbsent(layer[id]!, () => []).add(id);
  }
  final depths = layers.keys.toList()..sort();

  // Barycentre sweeps to reduce crossings.
  final position = <int, double>{};
  for (final depth in depths) {
    final row = layers[depth]!;
    for (var i = 0; i < row.length; i++) {
      position[row[i]] = i.toDouble();
    }
  }
  for (var sweep = 0; sweep < input.sweeps; sweep++) {
    final downward = sweep.isEven;
    final order = downward ? depths : depths.reversed.toList();
    for (final depth in order) {
      final row = layers[depth]!;
      final keyOf = <int, double>{};
      for (final id in row) {
        final neighbours = (downward ? inn[id]! : out[id]!)
            .where((other) => layer[other] != depth)
            .toList();
        keyOf[id] = neighbours.isEmpty
            ? position[id]!
            : neighbours.map((n) => position[n]!).reduce((a, b) => a + b) /
                  neighbours.length;
      }
      row.sort((left, right) {
        final byKey = keyOf[left]!.compareTo(keyOf[right]!);
        return byKey != 0 ? byKey : left.compareTo(right);
      });
      for (var i = 0; i < row.length; i++) {
        position[row[i]] = i.toDouble();
      }
    }
  }

  final result = <int, List<double>>{};
  for (final depth in depths) {
    final row = layers[depth]!;
    final width = (row.length - 1) * input.xGap;
    for (var i = 0; i < row.length; i++) {
      result[row[i]] = [i * input.xGap - width / 2, depth * input.yGap];
    }
  }
  return result;
}
