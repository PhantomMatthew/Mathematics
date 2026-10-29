import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/knowledge.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/sync.dart';

import '../test_doubles.dart';

void main() {
  testWidgets('权威知识树、详情、脉络、诊断、关联错题和 KP 组卷闭环', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    await _seedKnowledge(harness);
    harness.api.knowledgeTreeHandler = (subjectId) async => KnowledgeTree(
      subjectId: subjectId,
      version: 9,
      nodes: [
        KnowledgeNode(
          kp: const KnowledgePoint(id: 11, subjectId: 1, name: '方程'),
          overlay: const KnowledgeStats(
            mistakeCount: 5,
            unmasteredCount: 2,
            status: 'WEAK',
          ),
        ),
      ],
    );
    harness.api.knowledgePointHandler = (id) async => KnowledgePointDetail(
      kp: const KnowledgePoint(id: 11, subjectId: 1, name: '方程'),
      summary: '权威方程摘要',
      formulas: const ['ax+b=0'],
      examples: const ['2x+2=4'],
      prereqs: const [KnowledgePoint(id: 10, subjectId: 1, name: '等式')],
      myStats: const KnowledgeStats(
        mistakeCount: 5,
        unmasteredCount: 2,
        status: 'WEAK',
      ),
    );
    harness.api.knowledgeLineageHandler = (id) async => KnowledgeLineage(
      rootId: id,
      prereqChain: const [
        LineageNode(
          kp: KnowledgePoint(id: 10, subjectId: 1, name: '等式'),
          depth: 1,
          edgeType: 'PREREQUISITE',
          myStatus: 'HAS_MISTAKES',
        ),
      ],
    );
    harness.api.knowledgeDiagnosisHandler = (id) async => KnowledgeDiagnosis(
      kpId: id,
      weakPrereqs: const [
        WeakPrereq(
          kp: KnowledgePoint(id: 10, subjectId: 1, name: '等式'),
          depth: 1,
          unmasteredCount: 2,
          totalLapses: 3,
        ),
      ],
      advice: '权威建议：先补等式',
    );
    await _pumpApp(tester, harness);

    await tester.tap(find.text('知识'));
    await tester.pumpAndSettle();
    expect(find.text('服务端权威掌握数据'), findsOneWidget);
    expect(find.textContaining('错题 5 · 未掌握 2 · WEAK'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('knowledgePoint_11')));
    await tester.pumpAndSettle();
    expect(find.text('权威方程摘要'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('knowledgeFormula_ax+b=0')),
      findsOneWidget,
    );
    expect(find.textContaining('错题 5 · 未掌握 2 · WEAK'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('knowledgeLineageButton')));
    await tester.pumpAndSettle();
    expect(find.text('层级 1 · 等式'), findsOneWidget);
    expect(find.textContaining('PREREQUISITE'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('knowledgeDiagnosisButton')));
    await tester.pumpAndSettle();
    expect(find.text('权威建议：先补等式'), findsOneWidget);
    expect(find.text('层级 1 · 等式'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('knowledgeMistakesButton')));
    await tester.pumpAndSettle();
    expect(find.text('方程错题'), findsOneWidget);
    expect(find.text('其他错题'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('knowledgePracticeButton')));
    await tester.pumpAndSettle();
    expect(find.text('按知识点'), findsOneWidget);
    expect(find.text('方程（学科 1）'), findsOneWidget);
  });

  testWidgets('在线失败时知识树和诊断明确显示本地近似降级', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    await _seedKnowledge(harness);
    harness.api.knowledgeTreeError = StateError('offline');
    harness.api.knowledgePointError = StateError('offline');
    harness.api.knowledgeDiagnosisError = StateError('offline');
    await _pumpApp(tester, harness);

    await tester.tap(find.text('知识'));
    await tester.pumpAndSettle();
    expect(find.text('本地近似染色（非服务端诊断）'), findsOneWidget);
    expect(
      find.textContaining('错题 1 · 未掌握 1 · HAS_MISTAKES'),
      findsNWidgets(2),
    );

    await tester.tap(find.byKey(const ValueKey('knowledgePoint_11')));
    await tester.pumpAndSettle();
    expect(find.text('本地目录与近似统计（非服务端诊断）'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('knowledgeDiagnosisButton')));
    await tester.pumpAndSettle();
    expect(find.textContaining('这不是服务端诊断'), findsOneWidget);
    expect(find.text('层级 1 · 等式'), findsOneWidget);
  });
}

Future<void> _seedKnowledge(AppWidgetHarness harness) async {
  await harness.store.applyChanges(SyncScopes.catalog, [
    PullChange(
      syncSeq: 1,
      entityType: 'subject',
      entityId: '1',
      op: SyncOps.upsert,
      payload: const Subject(id: 1, name: '数学').toJson(),
    ),
    PullChange(
      syncSeq: 2,
      entityType: 'knowledge_point',
      entityId: '10',
      op: SyncOps.upsert,
      payload: const KnowledgePoint(id: 10, subjectId: 1, name: '等式').toJson(),
    ),
    PullChange(
      syncSeq: 3,
      entityType: 'knowledge_point',
      entityId: '11',
      op: SyncOps.upsert,
      payload: const KnowledgePoint(
        id: 11,
        subjectId: 1,
        parentId: 10,
        name: '方程',
      ).toJson(),
    ),
    PullChange(
      syncSeq: 4,
      entityType: 'knowledge_edge',
      entityId: '100',
      op: SyncOps.upsert,
      payload: const KnowledgeEdge(
        id: 100,
        fromKp: 10,
        toKp: 11,
        type: 'PREREQUISITE',
      ).toJson(),
    ),
  ], 4);
  await harness.store.applyChanges(SyncScopes.userData, [
    PullChange(
      syncSeq: 1,
      entityType: 'mistake',
      entityId: 'm1',
      op: SyncOps.upsert,
      payload: Mistake(
        id: 'm1',
        subjectId: 1,
        content: const MistakeContent(stemText: '方程错题'),
        kpIds: [10, 11],
      ).toJson(),
    ),
    PullChange(
      syncSeq: 2,
      entityType: 'mistake',
      entityId: 'm2',
      op: SyncOps.upsert,
      payload: Mistake(
        id: 'm2',
        subjectId: 1,
        content: const MistakeContent(stemText: '其他错题'),
        kpIds: [99],
      ).toJson(),
    ),
  ], 2);
}

Future<void> _pumpApp(WidgetTester tester, AppWidgetHarness harness) async {
  await tester.pumpWidget(MathApp(repository: harness.repository));
  await tester.pumpAndSettle();
}

void _useSurface(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(500, 1100);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}
