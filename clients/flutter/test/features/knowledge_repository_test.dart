import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/knowledge.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/sync.dart';

import 'test_doubles.dart';

void main() {
  test('在线 tree、详情、lineage、diagnosis 使用服务端权威数据', () async {
    final harness = AppWidgetHarness();
    harness.api.knowledgeTreeHandler = (subjectId) async => KnowledgeTree(
      subjectId: subjectId,
      version: 9,
      nodes: [
        KnowledgeNode(
          kp: const KnowledgePoint(id: 11, subjectId: 1, name: '服务端方程'),
          overlay: const KnowledgeStats(
            mistakeCount: 5,
            unmasteredCount: 2,
            status: 'WEAK',
          ),
        ),
      ],
    );
    harness.api.knowledgePointHandler = (id) async => KnowledgePointDetail(
      kp: const KnowledgePoint(id: 11, subjectId: 1, name: '服务端方程'),
      summary: '服务端摘要',
      myStats: const KnowledgeStats(mistakeCount: 5, unmasteredCount: 2),
    );
    harness.api.knowledgeLineageHandler = (id) async => KnowledgeLineage(
      rootId: id,
      prereqChain: const [
        LineageNode(
          kp: KnowledgePoint(id: 10, subjectId: 1, name: '服务端等式'),
          depth: 1,
          edgeType: 'PREREQUISITE',
          myStatus: 'UNTOUCHED',
        ),
      ],
    );
    harness.api.knowledgeDiagnosisHandler = (id) async => KnowledgeDiagnosis(
      kpId: id,
      weakPrereqs: const [
        WeakPrereq(
          kp: KnowledgePoint(id: 10, subjectId: 1, name: '服务端等式'),
          depth: 1,
          unmasteredCount: 2,
          totalLapses: 3,
        ),
      ],
      advice: '服务端建议',
    );

    final tree = await harness.repository.knowledge.getKnowledgeTree(1);
    final detail = await harness.repository.knowledge.getKnowledgePointDetail(
      11,
    );
    final lineage = await harness.repository.knowledge.getKnowledgeLineage(11);
    final diagnosis = await harness.repository.knowledge.getKnowledgeDiagnosis(
      11,
    );

    expect(tree.authoritative, isTrue);
    expect(tree.data.nodes.single.overlay.unmasteredCount, 2);
    expect(detail.authoritative, isTrue);
    expect(detail.data.summary, '服务端摘要');
    expect(lineage.authoritative, isTrue);
    expect(lineage.data.prereqChain.single.myStatus, 'UNTOUCHED');
    expect(diagnosis.authoritative, isTrue);
    expect(diagnosis.data.weakPrereqs.single.totalLapses, 3);
  });

  test('离线使用明确标注的本地近似统计、脉络和诊断', () async {
    final harness = AppWidgetHarness();
    await _seedLocalKnowledge(harness);
    _makeOffline(harness);

    final tree = await harness.repository.knowledge.getKnowledgeTree(1);
    expect(tree.authoritative, isFalse);
    expect(tree.data.nodes, isNotEmpty);
    final equation = _findNode(tree.data.nodes, 10);
    expect(equation.overlay.mistakeCount, 1);
    expect(equation.overlay.unmasteredCount, 1);
    expect(equation.overlay.status, 'HAS_MISTAKES');

    final detail = await harness.repository.knowledge.getKnowledgePointDetail(
      11,
    );
    expect(detail.authoritative, isFalse);
    expect(detail.data.summary, isEmpty);
    expect(detail.data.myStats.status, 'MASTERED');
    expect(detail.data.prereqs.map((point) => point.name), ['等式']);

    final lineage = await harness.repository.knowledge.getKnowledgeLineage(11);
    expect(lineage.authoritative, isFalse);
    expect(lineage.data.prereqChain.single.kp.name, '等式');
    expect(lineage.data.prereqChain.single.depth, 1);

    final diagnosis = await harness.repository.knowledge.getKnowledgeDiagnosis(
      11,
    );
    expect(diagnosis.authoritative, isFalse);
    expect(diagnosis.data.weakPrereqs.single.kp.name, '等式');
    expect(diagnosis.data.weakPrereqs.single.unmasteredCount, 1);
    expect(diagnosis.data.advice, contains('不是服务端诊断'));
  });

  test('在线失败且没有本地知识时保留错误而不是伪装空数据', () async {
    final harness = AppWidgetHarness();
    _makeOffline(harness);

    await expectLater(
      harness.repository.knowledge.getKnowledgeTree(1),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      harness.repository.knowledge.getKnowledgePointDetail(11),
      throwsA(isA<StateError>()),
    );
  });
}

KnowledgeNode _findNode(List<KnowledgeNode> nodes, int id) {
  for (final node in nodes) {
    if (node.kp.id == id) {
      return node;
    }
    final nested = _findNode(node.children, id);
    if (nested.kp.id == id) {
      return nested;
    }
  }
  throw StateError('missing $id');
}

Future<void> _seedLocalKnowledge(AppWidgetHarness harness) async {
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
        content: const MistakeContent(stemText: '等式错题'),
        kpIds: [10],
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
        content: const MistakeContent(stemText: '方程错题'),
        mastery: 'MASTERED',
        kpIds: [11],
      ).toJson(),
    ),
  ], 2);
}

void _makeOffline(AppWidgetHarness harness) {
  harness.api.knowledgeTreeError = StateError('offline');
  harness.api.knowledgePointError = StateError('offline');
  harness.api.knowledgeLineageError = StateError('offline');
  harness.api.knowledgeDiagnosisError = StateError('offline');
}
