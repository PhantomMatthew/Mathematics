import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/graph/knowledge_graph.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/features/knowledge/knowledge_graph_page.dart';

import '../test_doubles.dart';

PullChange _change(int seq, String type, String id, Map<String, dynamic> p) =>
    PullChange(
      syncSeq: seq,
      entityType: type,
      entityId: id,
      op: SyncOps.upsert,
      payload: p,
    );

Future<AppWidgetHarness> _seed() async {
  final harness = AppWidgetHarness();
  await harness.store.applyChanges(SyncScopes.catalog, [
    _change(1, 'subject', '1', const Subject(id: 1, name: '数学').toJson()),
    for (final id in [10, 11, 12])
      _change(
        id,
        'knowledge_point',
        '$id',
        KnowledgePoint(id: id, subjectId: 1, name: '点$id', level: 3).toJson(),
      ),
    _change(
      20,
      'knowledge_edge',
      '100',
      const KnowledgeEdge(
        id: 100,
        fromKp: 10,
        toKp: 11,
        type: 'PREREQUISITE',
      ).toJson(),
    ),
    _change(
      21,
      'knowledge_edge',
      '101',
      const KnowledgeEdge(
        id: 101,
        fromKp: 11,
        toKp: 12,
        type: 'PREREQUISITE',
      ).toJson(),
    ),
  ], 21);
  await harness.store.applyChanges(SyncScopes.userData, [
    _change(
      1,
      'mistake',
      'm1',
      Mistake(
        id: 'm1',
        subjectId: 1,
        content: const MistakeContent(stemText: '错题'),
        kpIds: [11],
      ).toJson(),
    ),
  ], 1);
  return harness;
}

Future<Map<int, List<double>>> _inlineLayout(GraphLayoutInput input) async =>
    layoutKnowledgeGraph(input);

void main() {
  testWidgets('图谱显示节点、染色语义、聚焦与点击进入详情', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final harness = await _seed();
    knowledgeGraphLayoutRunner = _inlineLayout;
    await tester.pumpWidget(MathApp(repository: harness.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('知识'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('knowledgeGraphButton')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('graphNode_10')), findsOneWidget);
    expect(find.byKey(const ValueKey('graphNode_12')), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('知识点 点11，已有错题|知识点 点11，有错题')),
      findsOneWidget,
    );

    await tester.longPress(find.byKey(const ValueKey('graphNode_11')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('graphFocusChip')), findsOneWidget);
    await tester.tap(find.text('前置'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('graphNode_10')), findsOneWidget);
    expect(find.byKey(const ValueKey('graphNode_12')), findsNothing);

    final before = tester.getCenter(find.byKey(const ValueKey('graphNode_10')));
    await tester.drag(
      find.byKey(const ValueKey('graphNode_10')),
      const Offset(30, 20),
    );
    await tester.pump();
    final after = tester.getCenter(find.byKey(const ValueKey('graphNode_10')));
    expect(after.dx, greaterThan(before.dx));

    await tester.tap(find.byKey(const ValueKey('graphNode_10')));
    await tester.pumpAndSettle();
    expect(find.text('知识点详情'), findsWidgets);
  });
}
