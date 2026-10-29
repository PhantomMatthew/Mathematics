import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/graph/knowledge_graph.dart';
import 'package:math_mistakes/core/models/catalog.dart';

KnowledgePoint _kp(int id, {int? level = 3, int? parent, int? subject = 1}) =>
    KnowledgePoint(
      id: id,
      subjectId: subject,
      name: 'kp$id',
      level: level,
      parentId: parent,
      sortOrder: id,
    );

KnowledgeEdge _edge(int id, int from, int to, [String type = 'PREREQUISITE']) =>
    KnowledgeEdge(id: id, fromKp: from, toKp: to, type: type);

void main() {
  group('KnowledgeGraph.build', () {
    test('keeps level-3 nodes of the subject and drops bad edges', () {
      final graph = KnowledgeGraph.build(
        points: [_kp(1), _kp(2), _kp(3, level: 2), _kp(4, subject: 2)],
        edges: [
          _edge(1, 1, 2),
          _edge(2, 1, 2),
          _edge(3, 2, 2),
          _edge(4, 1, 3),
          _edge(5, 1, 4),
        ],
        subjectId: 1,
      );
      expect(graph.nodes.keys, unorderedEquals([1, 2]));
      expect(graph.edges, hasLength(1));
    });

    test('falls back to all points when the subject has no level-3', () {
      final graph = KnowledgeGraph.build(
        points: [_kp(1, level: null), _kp(2, level: null)],
        edges: [_edge(1, 1, 2)],
      );
      expect(graph.nodes, hasLength(2));
    });
  });

  group('neighborhood', () {
    // 1 -> 2 -> 3 -> 4, 5 related to 3
    final graph = KnowledgeGraph.build(
      points: [for (var i = 1; i <= 5; i++) _kp(i)],
      edges: [
        _edge(1, 1, 2),
        _edge(2, 2, 3),
        _edge(3, 3, 4),
        _edge(4, 5, 3, 'RELATED'),
      ],
    );

    test('up walks prerequisites only, within hop limit', () {
      expect(graph.neighborhood(3, 1, GraphDirection.up), [3, 2, 5]);
      expect(graph.neighborhood(3, 2, GraphDirection.up), [3, 2, 5, 1]);
    });

    test('down walks dependents', () {
      expect(graph.neighborhood(3, 3, GraphDirection.down), [3, 5, 4]);
    });

    test('both walks everything and stops at the cap', () {
      expect(
        graph.neighborhood(3, 3, GraphDirection.both),
        unorderedEquals([1, 2, 3, 4, 5]),
      );
      expect(graph.neighborhood(3, 3, GraphDirection.both, 2), hasLength(2));
    });

    test('unknown focus yields nothing', () {
      expect(graph.neighborhood(99, 2, GraphDirection.both), isEmpty);
    });
  });

  group('scope caps', () {
    final big = KnowledgeGraph.build(
      points: [
        for (var i = 1; i <= kFullGraphNodeLimit + 1; i++)
          _kp(i, parent: i <= 400 ? 9000 : 9001),
      ],
      edges: [for (var i = 1; i < 50; i++) _edge(i, i, i + 1)],
    );

    test('huge graph requires focus or chapter', () {
      expect(big.requiresScope, isTrue);
      expect(() => big.select(), throwsA(isA<GraphScopeRequired>()));
    });

    test('chapter scope is capped and flagged truncated', () {
      final subset = big.select(chapterId: 9000);
      expect(subset.nodes, hasLength(kMaxRenderedNodes));
      expect(subset.truncated, isTrue);
    });

    test('focus scope only returns the neighbourhood', () {
      final subset = big.select(focusId: 10, hops: 1);
      expect(subset.nodes.map((n) => n.id), unorderedEquals([10, 9, 11]));
      expect(subset.edges, hasLength(2));
      expect(subset.truncated, isFalse);
    });
  });

  group('layoutKnowledgeGraph', () {
    test('layers follow prerequisite order', () {
      final layout = layoutKnowledgeGraph(
        const GraphLayoutInput(
          nodeIds: [1, 2, 3, 4],
          edgePairs: [1, 2, 2, 3, 1, 3, 1, 4],
        ),
      );
      expect(layout[1]![1], 0);
      expect(layout[2]![1], 96);
      expect(layout[3]![1], 192);
      expect(layout[4]![1], 96);
      expect(layout[2]![0], isNot(layout[4]![0]));
    });

    test('cycles terminate and every node gets a position', () {
      final layout = layoutKnowledgeGraph(
        const GraphLayoutInput(
          nodeIds: [1, 2, 3],
          edgePairs: [1, 2, 2, 3, 3, 1],
        ),
      );
      expect(layout.keys, unorderedEquals([1, 2, 3]));
    });

    test('nodes in one layer never overlap and layout is deterministic', () {
      final input = GraphLayoutInput(
        nodeIds: [for (var i = 0; i < 200; i++) i],
        edgePairs: [
          for (var i = 1; i < 200; i++) ...[i % 7, i],
        ],
      );
      final first = layoutKnowledgeGraph(input);
      final second = layoutKnowledgeGraph(input);
      expect(first, second);
      final seen = <String>{};
      for (final p in first.values) {
        expect(seen.add('${p[0]},${p[1]}'), isTrue);
      }
    });
  });
}
