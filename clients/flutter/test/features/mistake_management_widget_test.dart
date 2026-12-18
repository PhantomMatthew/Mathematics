import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/data/db/local_store.dart';
import 'package:math_mistakes/data/db/memory_local_store.dart';

import 'test_doubles.dart';

void main() {
  testWidgets('长知识点名称不会导致筛选下拉框横向溢出', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    const longName = '用于验证狭窄布局中超长知识点名称能够正确省略显示的测试知识点';
    await harness.store.applyChanges(SyncScopes.catalog, [
      _change(1, 'subject', '1', const Subject(id: 1, name: '数学').toJson()),
      _change(
        2,
        'knowledge_point',
        '11',
        const KnowledgePoint(id: 11, subjectId: 1, name: longName).toJson(),
      ),
    ], 2);
    await _pumpApp(tester, harness);

    await tester.tap(find.byKey(const ValueKey('mistakeKnowledgePointFilter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(longName));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('标签管理可新建编辑自定义标签，系统预置只读', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    await harness.store.applyChanges(SyncScopes.userData, [
      _change(
        1,
        'tag',
        'system-tag',
        Tag(id: 'system-tag', name: '系统标签', sortOrder: 1).toJson(),
      ),
    ], 1);
    await _pumpApp(tester, harness);

    await tester.tap(find.byKey(const ValueKey('manageTagsButton')));
    await tester.pumpAndSettle();
    expect(find.text('系统预置 · 只读'), findsOneWidget);
    expect(find.byKey(const ValueKey('editTag_system-tag')), findsNothing);
    expect(find.byKey(const ValueKey('deleteTag_system-tag')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('addTagButton')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('tagNameField')),
      '  新标签  ',
    );
    await tester.tap(find.byKey(const ValueKey('saveTagButton')));
    await tester.pumpAndSettle();

    expect(find.text('新标签'), findsOneWidget);
    final created = (await harness.repository.fetchTags()).singleWhere(
      (tag) => tag.name == '新标签',
    );
    expect(created.userId, '');
    expect(created.isSystem, isFalse);

    await tester.tap(find.byKey(ValueKey('editTag_${created.id}')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('tagNameField')), '修改标签');
    await tester.enterText(
      find.byKey(const ValueKey('tagSortOrderField')),
      '5',
    );
    await tester.tap(find.byKey(const ValueKey('saveTagButton')));
    await tester.pumpAndSettle();

    expect(find.text('修改标签'), findsOneWidget);
    expect(find.text('0 道错题（不含已归档） · 排序 5'), findsOneWidget);
    final pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.last.op, SyncOps.update);
    expect(pending.last.payload?['name'], '修改标签');
    expect(pending.last.payload?['sort_order'], 5);
  });

  testWidgets('错题搜索、完整详情、历史版本和关联编辑形成真实闭环', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    await _seedCatalogAndTags(harness.store);
    final local = Mistake(
      id: 'm1',
      subjectId: 1,
      content: const MistakeContent(
        stemText: '本地旧题干',
        stemLatex: 'x',
        answer: '1',
        myAnswer: '2',
        analysis: '旧解析',
      ),
      difficulty: 2,
      tagIds: ['tag-1'],
      kpIds: [11],
    );
    await harness.store.applyLocalMutation(
      SyncScopes.userData,
      Mutation(
        mutationId: 'mutation-conflict',
        entityType: 'mistake',
        entityId: 'm1',
        op: SyncOps.update,
        clientUpdatedAt: testNow,
        payload: local.toJson(),
      ),
    );
    final server = local.copyWith(
      content: local.content.copyWith(stemText: '服务端题干', analysis: '服务端解析'),
    );
    await harness.store.applyConflict(
      scope: SyncScopes.userData,
      entityType: 'mistake',
      entityId: 'm1',
      serverVersion: server.toJson(),
      syncSeq: 9,
    );
    await _pumpApp(tester, harness);

    await tester.enterText(
      find.byKey(const ValueKey('mistakeSearchField')),
      '没有匹配内容',
    );
    await tester.pumpAndSettle();
    expect(find.text('没有符合搜索和筛选条件的错题'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('clearMistakeFiltersButton')));
    await tester.pumpAndSettle();
    expect(find.text('服务端题干'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mistakeCard_m1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mistakeDetailStem')), findsOneWidget);
    expect(find.text('本地旧题干'), findsOneWidget);
    expect(find.text('旧解析'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('editMistakeDetailButton')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mistakeStemLatexField')),
      'y+2',
    );
    await tester.enterText(
      find.byKey(const ValueKey('mistakeMyAnswerField')),
      '错误答案',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('mistakeKnowledgePoint_12')),
    );
    await tester.tap(find.byKey(const ValueKey('mistakeKnowledgePoint_12')));
    await tester.ensureVisible(find.byKey(const ValueKey('mistakeTag_tag-2')));
    await tester.tap(find.byKey(const ValueKey('mistakeTag_tag-2')));
    await tester.ensureVisible(find.byKey(const ValueKey('saveMistakeButton')));
    await tester.tap(find.byKey(const ValueKey('saveMistakeButton')));
    await tester.pumpAndSettle();

    final pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.single.op, SyncOps.update);
    expect(pending.single.payload?['content']?['stem_latex'], 'y+2');
    expect(pending.single.payload?['content']?['my_answer'], '错误答案');
    expect(pending.single.payload?['tag_ids'], ['tag-1', 'tag-2']);
    expect(pending.single.payload?['kp_ids'], [11, 12]);
    expect(find.bySemanticsLabel('公式：y+2'), findsOneWidget);
    expect(find.text('错误答案'), findsOneWidget);
  });

  testWidgets('设置页展示死信原因并支持重试和丢弃', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    for (final id in ['retry-dead', 'discard-dead']) {
      await harness.store.applyLocalMutation(
        SyncScopes.userData,
        Mutation(
          mutationId: id,
          entityType: 'mistake',
          entityId: 'entity-$id',
          op: id == 'discard-dead' ? SyncOps.update : SyncOps.create,
          clientUpdatedAt: testNow,
          payload: {
            'id': 'entity-$id',
            'subject_id': 1,
            'content': {'stem_text': id},
          },
        ),
      );
      await harness.store.markFailed(
        SyncScopes.userData,
        id,
        code: 'VALIDATION_FAILED',
        message: '$id 失败原因',
      );
    }
    await harness.store.applyLocalMutation(
      SyncScopes.practiceData,
      Mutation(
        mutationId: 'practice-dead',
        entityType: 'practice_attempt',
        entityId: 'attempt-1',
        op: SyncOps.create,
        clientUpdatedAt: testNow,
        payload: const {'id': 'attempt-1'},
      ),
    );
    await harness.store.markFailed(
      SyncScopes.practiceData,
      'practice-dead',
      code: 'GRADING_FAILED',
      message: '判分失败',
    );
    await _pumpApp(tester, harness);

    await openZhiyueSection(tester, 'settings');
    expect(find.text('死信 mutation：2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('manageDeadMutationsButton')));
    await tester.pumpAndSettle();
    expect(find.text('失败码：VALIDATION_FAILED'), findsNWidgets(2));
    expect(find.textContaining('retry-dead 失败原因'), findsOneWidget);
    expect(find.textContaining('practice-dead'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('retryMutation_retry-dead')));
    await tester.pumpAndSettle();
    expect(find.text('没有死信 mutation'), findsNothing);
    expect(
      (await harness.store.pendingMutations(
        SyncScopes.userData,
      )).map((mutation) => mutation.mutationId),
      ['retry-dead'],
    );

    await tester.tap(
      find.byKey(const ValueKey('discardMutation_discard-dead')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirmDiscardMutation')));
    await tester.pumpAndSettle();

    expect(find.text('没有死信 mutation'), findsOneWidget);
    expect(await harness.repository.fetchDeadMutations(), isEmpty);
    expect(
      (await harness.store.getEntity(
        SyncScopes.userData,
        'mistake',
        'entity-discard-dead',
      ))?.syncStatus,
      LocalSyncStatus.synced,
    );
    expect(await harness.store.deadMutationCounts(), {
      SyncScopes.practiceData: 1,
    });
  });
}

Future<void> _pumpApp(WidgetTester tester, AppWidgetHarness harness) async {
  await tester.pumpWidget(MathApp(repository: harness.repository));
  await tester.pumpAndSettle();
  await openZhiyueSection(tester, 'mistakes');
}

Future<void> _seedCatalogAndTags(InMemoryLocalStore store) async {
  await store.applyChanges(SyncScopes.catalog, [
    _change(1, 'subject', '1', const Subject(id: 1, name: '数学').toJson()),
    _change(
      2,
      'knowledge_point',
      '11',
      const KnowledgePoint(id: 11, subjectId: 1, name: '一元一次方程').toJson(),
    ),
    _change(
      3,
      'knowledge_point',
      '12',
      const KnowledgePoint(id: 12, subjectId: 1, name: '二次方程').toJson(),
    ),
  ], 3);
  await store.applyChanges(SyncScopes.userData, [
    _change(
      1,
      'tag',
      'tag-1',
      Tag(id: 'tag-1', userId: 'user-1', name: '粗心', sortOrder: 1).toJson(),
    ),
    _change(
      2,
      'tag',
      'tag-2',
      Tag(id: 'tag-2', userId: 'user-1', name: '概念', sortOrder: 2).toJson(),
    ),
  ], 2);
}

PullChange _change(
  int syncSeq,
  String entityType,
  String entityId,
  Map<String, dynamic> payload,
) {
  return PullChange(
    syncSeq: syncSeq,
    entityType: entityType,
    entityId: entityId,
    op: SyncOps.upsert,
    payload: payload,
  );
}

void _useSurface(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(500, 1100);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}
