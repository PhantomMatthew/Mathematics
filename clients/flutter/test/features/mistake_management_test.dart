import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/json_utils.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/data/db/memory_local_store.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';

import 'test_doubles.dart';

void main() {
  test('自定义标签 CRUD 会 trim、稳定排序并生成正确 sync payload', () async {
    final harness = AppWidgetHarness();
    final system = Tag(
      id: 'system-tag',
      name: '系统标签',
      type: 'CAUSE',
      sortOrder: 2,
    );
    final existing = Tag(
      id: 'existing-tag',
      userId: 'user-1',
      name: '已有标签',
      sortOrder: 7,
    );
    await harness.store.applyChanges(SyncScopes.userData, [
      _change(1, 'tag', system.id, system.toJson()),
      _change(2, 'tag', existing.id, existing.toJson()),
    ], 2);

    final created = await harness.repository.createTag('  粗心  ');

    expect(created.name, '粗心');
    expect(created.userId, '');
    expect(created.isSystem, isFalse);
    expect(created.sortOrder, 8);
    var pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.single.entityType, 'tag');
    expect(pending.single.op, SyncOps.create);
    expect(pending.single.payload?['name'], '粗心');
    expect(pending.single.payload?['user_id'], '');
    expect(pending.single.payload?['type'], 'CUSTOM');
    expect(pending.single.payload?['sort_order'], 8);

    final updated = await harness.repository.updateTag(
      created,
      name: '  订正  ',
      sortOrder: 3,
    );
    expect(updated.name, '订正');
    expect(updated.sortOrder, 3);
    expect(updated.userId, '');
    pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending, hasLength(2));
    expect(pending.last.op, SyncOps.update);
    expect(pending.last.payload?['name'], '订正');
    expect(pending.last.payload?['sort_order'], 3);

    await harness.repository.deleteTag(updated);
    pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending, hasLength(3));
    expect(pending.last.op, SyncOps.delete);
    expect(pending.last.payload, isNull);
    expect((await harness.repository.fetchTags()).map((tag) => tag.id), [
      'system-tag',
      'existing-tag',
    ]);

    await expectLater(
      harness.repository.updateTag(system, name: '不应成功'),
      throwsA(isA<TagException>()),
    );
    await expectLater(
      harness.repository.deleteTag(system),
      throwsA(isA<TagException>()),
    );
    expect(
      await harness.store.pendingMutations(SyncScopes.userData),
      hasLength(3),
    );
  });

  test('标签名称限 1–20 字且排序值不能为负数', () async {
    final harness = AppWidgetHarness();

    await expectLater(
      harness.repository.createTag('   '),
      throwsA(isA<TagException>()),
    );
    await expectLater(
      harness.repository.createTag('长' * 21),
      throwsA(isA<TagException>()),
    );
    await expectLater(
      harness.repository.createTag('合法', sortOrder: -1),
      throwsArgumentError,
    );
    final created = await harness.repository.createTag('长' * 20);
    expect(created.name.runes.length, 20);
    expect(
      await harness.store.pendingMutations(SyncScopes.userData),
      hasLength(1),
    );
  });

  test('错题编辑全量替换并去重 tag_ids 和 kp_ids，保留扩展内容', () async {
    final harness = AppWidgetHarness();
    await harness.store.applyChanges(SyncScopes.catalog, [
      _change(1, 'subject', '1', const Subject(id: 1, name: '数学').toJson()),
      for (final id in [9, 11, 22])
        _change(
          id,
          'knowledge_point',
          '$id',
          KnowledgePoint(id: id, subjectId: 1, name: '知识点 $id').toJson(),
        ),
    ], 22);

    final created = await harness.repository.createMistake(
      subjectId: 1,
      stemText: '题干',
      stemLatex: 'x+1',
      answer: '2',
      myAnswer: '3',
      analysis: '解析',
      tagIds: ['tag-b', 'tag-a', 'tag-b'],
      kpIds: [22, 11, 22],
    );

    expect(created.tagIds, ['tag-b', 'tag-a']);
    expect(created.kpIds, [22, 11]);
    expect(created.content.stemLatex, 'x+1');
    expect(created.content.myAnswer, '3');
    var pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.single.payload?['tag_ids'], ['tag-b', 'tag-a']);
    expect(pending.single.payload?['kp_ids'], [22, 11]);
    expect(pending.single.payload?['content']?['stem_latex'], 'x+1');
    expect(pending.single.payload?['content']?['my_answer'], '3');

    final updated = await harness.repository.updateMistake(
      created,
      stemLatex: 'y-1',
      myAnswer: '0',
      tagIds: const [],
      kpIds: [9, 9],
    );
    expect(updated.tagIds, isEmpty);
    expect(updated.kpIds, [9]);
    expect(updated.content.stemLatex, 'y-1');
    expect(updated.content.myAnswer, '0');
    pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.last.op, SyncOps.update);
    expect(pending.last.payload?['tag_ids'], isEmpty);
    expect(pending.last.payload?['kp_ids'], [9]);
    expect(pending.last.payload?['content']?['stem_latex'], 'y-1');
    expect(pending.last.payload?['content']?['my_answer'], '0');
  });

  test('题干解析搜索与学科知识点标签掌握度可组合，失效筛选安全回退', () async {
    final harness = AppWidgetHarness();
    await _seedCatalogAndTags(harness.store);
    await _seedMistakes(harness.store);

    final combined = await harness.repository.searchMistakes(
      const MistakeFilter(
        query: '代数',
        subjectId: 1,
        knowledgePointId: 11,
        tagId: 'tag-1',
        mastery: 'UNMASTERED',
      ),
    );
    expect(combined.items.map((item) => item.mistake.id), ['m1']);

    final analysisOnly = await harness.repository.searchMistakes(
      const MistakeFilter(query: '几何证明'),
    );
    expect(analysisOnly.items.map((item) => item.mistake.id), ['m2']);
    final answerOnly = await harness.repository.searchMistakes(
      const MistakeFilter(query: '只出现在答案'),
    );
    expect(answerOnly.items, isEmpty);

    final deletedFilters = await harness.repository.searchMistakes(
      const MistakeFilter(
        subjectId: 99,
        knowledgePointId: 99,
        tagId: 'deleted-tag',
        mastery: 'UNKNOWN',
      ),
    );
    expect(deletedFilters.filter.subjectId, isNull);
    expect(deletedFilters.filter.knowledgePointId, isNull);
    expect(deletedFilters.filter.tagId, isNull);
    expect(deletedFilters.filter.mastery, isNull);
    expect(deletedFilters.items, hasLength(3));

    final mismatchedPoint = await harness.repository.searchMistakes(
      const MistakeFilter(subjectId: 1, knowledgePointId: 22),
    );
    expect(mismatchedPoint.filter.knowledgePointId, isNull);
    expect(mismatchedPoint.items.map((item) => item.mistake.id).toSet(), {
      'm1',
      'm2',
    });
  });
}

PullChange _change(
  int syncSeq,
  String entityType,
  String entityId,
  JsonObject payload,
) {
  return PullChange(
    syncSeq: syncSeq,
    entityType: entityType,
    entityId: entityId,
    op: SyncOps.upsert,
    payload: payload,
  );
}

Future<void> _seedCatalogAndTags(InMemoryLocalStore store) async {
  await store.applyChanges(SyncScopes.catalog, [
    _change(1, 'subject', '1', const Subject(id: 1, name: '数学').toJson()),
    _change(2, 'subject', '2', const Subject(id: 2, name: '物理').toJson()),
    _change(
      3,
      'knowledge_point',
      '11',
      const KnowledgePoint(id: 11, subjectId: 1, name: '方程').toJson(),
    ),
    _change(
      4,
      'knowledge_point',
      '22',
      const KnowledgePoint(id: 22, subjectId: 2, name: '力学').toJson(),
    ),
  ], 4);
  await store.applyChanges(SyncScopes.userData, [
    _change(
      1,
      'tag',
      'tag-1',
      Tag(id: 'tag-1', userId: 'user-1', name: '粗心').toJson(),
    ),
    _change(
      2,
      'tag',
      'tag-2',
      Tag(id: 'tag-2', userId: 'user-1', name: '概念').toJson(),
    ),
  ], 2);
}

Future<void> _seedMistakes(InMemoryLocalStore store) async {
  final mistakes = [
    Mistake(
      id: 'm1',
      subjectId: 1,
      content: const MistakeContent(
        stemText: '代数方程',
        answer: '1',
        analysis: '移项求解',
      ),
      tagIds: ['tag-1'],
      kpIds: [11],
    ),
    Mistake(
      id: 'm2',
      subjectId: 1,
      content: const MistakeContent(
        stemText: '函数图像',
        answer: '只出现在答案',
        analysis: '代数与几何证明',
      ),
      mastery: 'REVIEWING',
      tagIds: ['tag-2'],
      kpIds: [11],
    ),
    Mistake(
      id: 'm3',
      subjectId: 2,
      content: const MistakeContent(
        stemText: '代数与物理',
        answer: '3',
        analysis: '力学',
      ),
      mastery: 'MASTERED',
      tagIds: ['tag-1'],
      kpIds: [22],
    ),
  ];
  await store.applyChanges(SyncScopes.userData, [
    for (var index = 0; index < mistakes.length; index += 1)
      _change(
        index + 3,
        'mistake',
        mistakes[index].id,
        mistakes[index].toJson(),
      ),
  ], 5);
}
