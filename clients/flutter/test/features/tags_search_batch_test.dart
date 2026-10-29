import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/review.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/shared/error_message.dart';

import 'test_doubles.dart';

PullChange _change(String type, String id, Map<String, dynamic> payload) {
  return PullChange(
    syncSeq: 1,
    entityType: type,
    entityId: id,
    op: SyncOps.upsert,
    payload: payload,
  );
}

Mistake _mistake(
  String id,
  String stem, {
  String analysis = '',
  String myAnswer = '',
  List<String> tagIds = const [],
  List<int> kpIds = const [],
  DateTime? createdAt,
  DateTime? archivedAt,
}) {
  return Mistake(
    id: id,
    subjectId: 1,
    difficulty: 3,
    content: MistakeContent(
      stemText: stem,
      answer: '1',
      analysis: analysis,
      myAnswer: myAnswer,
    ),
    tagIds: tagIds,
    kpIds: kpIds,
    createdAt: createdAt,
    archivedAt: archivedAt,
  );
}

Future<AppWidgetHarness> _seed(List<Mistake> mistakes) async {
  final harness = AppWidgetHarness();
  await harness.store.applyChanges(SyncScopes.catalog, [
    _change('subject', '1', const Subject(id: 1, name: '数学').toJson()),
    _change(
      'knowledge_point',
      '11',
      const KnowledgePoint(id: 11, subjectId: 1, name: '一元一次方程').toJson(),
    ),
  ], 1);
  await harness.store.applyChanges(SyncScopes.userData, [
    _change(
      'tag',
      'tag-1',
      Tag(id: 'tag-1', userId: 'u', name: '粗心', sortOrder: 1).toJson(),
    ),
    _change(
      'tag',
      'tag-2',
      Tag(id: 'tag-2', userId: 'u', name: '概念', sortOrder: 2).toJson(),
    ),
    _change(
      'tag',
      'sys',
      Tag(id: 'sys', name: '系统', type: 'CAUSE', sortOrder: 3).toJson(),
    ),
    for (final item in mistakes) _change('mistake', item.id, item.toJson()),
  ], 2);
  return harness;
}

Future<List<String>> _ids(AppWidgetHarness harness, MistakeFilter f) async {
  final result = await harness.repository.searchMistakes(f);
  return result.items.map((item) => item.mistake.id).toList()..sort();
}

void main() {
  test('标签错题数只统计未归档错题', () async {
    final harness = await _seed([
      _mistake('a', 'a', tagIds: ['tag-1']),
      _mistake('b', 'b', tagIds: ['tag-1'], archivedAt: DateTime.utc(2025)),
    ]);
    final tags = await harness.repository.fetchTags();
    expect(tags.firstWhere((tag) => tag.id == 'tag-1').mistakeCount, 1);
    await harness.repository.batchMistakes(['b'], BatchAction.unarchive);
    final after = await harness.repository.fetchTags();
    expect(after.firstWhere((tag) => tag.id == 'tag-1').mistakeCount, 2);
  });

  testWidgets('错题列表创建时间范围筛选可清除并与归档组合', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final now = DateTime.now();
    final mid = DateTime(now.year, now.month, 15, 12);
    final harness = await _seed([
      _mistake('a', '题目甲', createdAt: mid),
      _mistake('b', '题目乙', createdAt: DateTime(2021, 1, 5)),
    ]);
    await tester.pumpWidget(MathApp(repository: harness.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('错题').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mistakeCard_b')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('createdRangeButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('14').first);
    await tester.pump();
    await tester.tap(find.text('16').first);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mistakeCard_a')), findsOneWidget);
    expect(find.byKey(const ValueKey('mistakeCard_b')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('createdRangeClear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mistakeCard_b')), findsOneWidget);
    expect(find.byKey(const ValueKey('mistakeCard_a')), findsOneWidget);
  });

  testWidgets('练习手动选题默认隐藏归档错题，开关后可见', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final harness = await _seed([
      _mistake('a', '题目甲'),
      _mistake('b', '题目乙', archivedAt: DateTime.utc(2025, 3, 1)),
    ]);
    await tester.pumpWidget(MathApp(repository: harness.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('练习'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('createPracticeButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('practiceMistake_a')), findsOneWidget);
    expect(find.byKey(const ValueKey('practiceMistake_b')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('showArchivedSwitch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('practiceMistake_b')), findsOneWidget);
  });

  test('归档错题不进入复习队列与知识点统计，取消归档后按原计划恢复，仍可提交复习', () async {
    final harness = await _seed([
      _mistake('a', 'a', kpIds: [11]),
      _mistake('b', 'b', kpIds: [11], archivedAt: DateTime.utc(2025, 3, 1)),
    ]);
    final due = testNow.subtract(const Duration(days: 1));
    final plans = {
      'a': ReviewPlan(id: 'pa', mistakeId: 'a', nextReviewAt: due),
      'b': ReviewPlan(id: 'pb', mistakeId: 'b', nextReviewAt: due),
    };
    await harness.store.applyChanges(SyncScopes.reviewData, [
      for (final plan in plans.values)
        _change('review_plan', plan.id, plan.toJson()),
    ], 3);

    var queue = await harness.repository.fetchDueReviewQueue();
    expect(queue.map((item) => item.mistake.id), ['a']);
    final overlays = await harness.repository.knowledge.localOverlays();
    expect(overlays[11]?.mistakeCount, 1);

    await harness.repository.submitReview(plans['b']!, Grade.remembered);
    expect(
      await harness.store.pendingMutations(SyncScopes.reviewData),
      isNotEmpty,
    );

    await harness.repository.batchMistakes(['b'], BatchAction.unarchive);
    queue = await harness.repository.fetchDueReviewQueue();
    expect(queue.map((item) => item.mistake.id), contains('a'));
    await harness.repository.batchMistakes(['a'], BatchAction.archive);
    queue = await harness.repository.fetchDueReviewQueue(limit: 1);
    expect(queue.map((item) => item.mistake.id), isNot(contains('a')));
  });

  test('本地搜索：大小写不敏感、通配符按字面、覆盖我的答案/知识点名称', () async {
    final harness = await _seed([
      _mistake('a', 'Solve X for 100%', analysis: 'use a_b'),
      _mistake('b', '其他题', myAnswer: '我写了 FooBar', kpIds: [11]),
      _mistake('c', 'plain'),
    ]);
    expect(await _ids(harness, const MistakeFilter(query: 'solve x')), ['a']);
    expect(await _ids(harness, const MistakeFilter(query: '%')), ['a']);
    expect(await _ids(harness, const MistakeFilter(query: '_')), ['a']);
    expect(await _ids(harness, const MistakeFilter(query: 'foobar')), ['b']);
    expect(await _ids(harness, const MistakeFilter(query: '一元一次')), ['b']);
    expect(await _ids(harness, MistakeFilter(query: 'x' * 80)), isEmpty);
  });

  test('标签 AND 过滤、创建时间 [from,to) 与归档过滤', () async {
    final t1 = DateTime.utc(2025, 1, 1);
    final t2 = DateTime.utc(2025, 2, 1);
    final harness = await _seed([
      _mistake('a', 'a', tagIds: ['tag-1', 'tag-2'], createdAt: t1),
      _mistake('b', 'b', tagIds: ['tag-1'], createdAt: t2),
      _mistake('c', 'c', archivedAt: DateTime.utc(2025, 3, 1), createdAt: t2),
    ]);
    expect(await _ids(harness, const MistakeFilter()), ['a', 'b']);
    expect(
      await _ids(harness, const MistakeFilter(tagIds: ['tag-1', 'tag-2'])),
      ['a'],
    );
    expect(await _ids(harness, MistakeFilter(createdFrom: t1, createdTo: t2)), [
      'a',
    ]);
    expect(
      await _ids(harness, const MistakeFilter(archived: ArchivedFilter.only)),
      ['c'],
    );
    expect(
      await _ids(
        harness,
        const MistakeFilter(archived: ArchivedFilter.include),
      ),
      ['a', 'b', 'c'],
    );
  });

  test('标签规则：重名不分大小写、控制字符、50 上限、每题 10 个', () async {
    final harness = await _seed([_mistake('a', 'a')]);
    await harness.repository.createTag('Abc');
    Future<void> expectCode(Future<Object?> run, String code) => expectLater(
      run,
      throwsA(isA<TagException>().having((e) => e.code, 'code', code)),
    );
    await expectCode(harness.repository.createTag('aBC'), 'TAG_NAME_DUPLICATE');
    await expectCode(
      harness.repository.createTag('a\u0007b'),
      'TAG_NAME_INVALID',
    );
    await expectCode(
      harness.repository.createTag('长' * 21),
      'TAG_NAME_INVALID',
    );
    final sys = (await harness.repository.fetchTags()).firstWhere(
      (tag) => tag.id == 'sys',
    );
    await expectCode(harness.repository.deleteTag(sys), 'TAG_READONLY');
    for (var i = 0; i < 47; i += 1) {
      await harness.repository.createTag('标签$i');
    }
    await expectCode(harness.repository.createTag('多余'), 'TAG_LIMIT_EXCEEDED');

    final mistake = (await harness.repository.fetchMistakes()).first.mistake;
    await expectCode(
      harness.repository.updateMistake(
        mistake,
        tagIds: [for (var i = 0; i < 11; i += 1) 't$i'],
      ),
      'TAG_LIMIT_PER_MISTAKE',
    );
  });

  test('批量：打/去标签、归档带 archived 标志、删除墓碑、部分成功', () async {
    final harness = await _seed([
      _mistake('a', 'a'),
      _mistake('b', 'b', tagIds: ['tag-1']),
    ]);
    var outcome = await harness.repository.batchMistakes(
      ['a', 'b', 'ghost'],
      BatchAction.addTag,
      tagId: 'tag-2',
    );
    expect(outcome.succeeded, 2);
    expect(outcome.failed, 1);
    expect(outcome.failedIds, ['ghost']);
    expect(outcome.results.last.status, BatchStatus.notFound);
    expect(await _ids(harness, const MistakeFilter(tagIds: ['tag-2'])), [
      'a',
      'b',
    ]);

    outcome = await harness.repository.batchMistakes(
      ['b'],
      BatchAction.removeTag,
      tagId: 'tag-1',
    );
    expect(outcome.succeeded, 1);

    await harness.repository.batchMistakes(['a'], BatchAction.archive);
    var pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.last.payload?['archived'], isTrue);
    expect(await _ids(harness, const MistakeFilter()), ['b']);
    await harness.repository.batchMistakes(['a'], BatchAction.unarchive);
    pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.last.payload?['archived'], isFalse);

    await harness.repository.batchMistakes(['b'], BatchAction.delete);
    pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.last.op, SyncOps.delete);
    expect(await _ids(harness, const MistakeFilter()), ['a']);
  });

  test('批量请求级错误：超 100、无标签、未知标签', () async {
    final harness = await _seed([_mistake('a', 'a')]);
    Future<void> expectCode(Future<Object?> run, String code) => expectLater(
      run,
      throwsA(isA<TagException>().having((e) => e.code, 'code', code)),
    );
    await expectCode(
      harness.repository.batchMistakes([
        for (var i = 0; i < 101; i += 1) 'm$i',
      ], BatchAction.archive),
      'BATCH_TOO_LARGE',
    );
    await expectCode(
      harness.repository.batchMistakes(['a'], BatchAction.addTag),
      'VALIDATION_FAILED',
    );
    await expectCode(
      harness.repository.batchMistakes(
        ['a'],
        BatchAction.addTag,
        tagId: 'nope',
      ),
      'TAG_NOT_FOUND',
    );
  });

  test('Mistake archived_at JSON 往返，缺省为未归档', () {
    final archived = _mistake('a', 'a', archivedAt: DateTime.utc(2025, 3, 1));
    final parsed = Mistake.fromJson(archived.toJson());
    expect(parsed.isArchived, isTrue);
    expect(parsed.archivedAt, DateTime.utc(2025, 3, 1));
    expect(Mistake.fromJson(_mistake('b', 'b').toJson()).isArchived, isFalse);
  });

  test('新错误码与 NUDGE 文案', () {
    expect(
      friendlyErrorMessage(const TagException('TAG_LIMIT_EXCEEDED', '')),
      isNot(contains('TAG_LIMIT_EXCEEDED')),
    );
    expect(backendErrorMessage('BATCH_TOO_LARGE'), isNotNull);
    expect(backendErrorMessage('TAG_NAME_DUPLICATE'), isNotNull);
    expect(nudgeTooSoonMessage(7200), contains('2小时'));
  });

  testWidgets('错题列表：多选批量归档、删除需二次确认、标签筛选与归档切换', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final harness = await _seed([
      _mistake('a', '题目甲', tagIds: ['tag-1']),
      _mistake('b', '题目乙'),
      _mistake('c', '题目丙', archivedAt: DateTime.utc(2025, 3, 1)),
    ]);
    await tester.pumpWidget(MathApp(repository: harness.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('错题').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('mistakeCard_c')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('tagFilterChip_tag-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mistakeCard_a')), findsOneWidget);
    expect(find.byKey(const ValueKey('mistakeCard_b')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('tagFilterChip_tag-1')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('archiveFilter_only')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mistakeCard_c')), findsOneWidget);
    expect(find.byKey(const ValueKey('mistakeCard_a')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('archiveFilter_exclude')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('selectModeButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('selectMistake_a')));
    await tester.pumpAndSettle();
    expect(find.text('已选 1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('batchArchive')));
    await tester.pumpAndSettle();
    expect(find.textContaining('成功 1，失败 0'), findsOneWidget);
    expect(find.byKey(const ValueKey('mistakeCard_a')), findsNothing);
    await tester.pump(const Duration(seconds: 5));

    await tester.tap(find.byKey(const ValueKey('selectModeButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('selectMistake_b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('batchDelete')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('confirmBatchDelete')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('confirmBatchDelete')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mistakeCard_b')), findsNothing);
    final pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.last.op, SyncOps.delete);
  });

  testWidgets('标签管理显示数量与上限提示；详情页可编辑标签', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final harness = await _seed([
      _mistake('a', '题目甲', tagIds: ['tag-1']),
    ]);
    await tester.pumpWidget(MathApp(repository: harness.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('错题').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mistakeCard_a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('editMistakeTagsButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('detailTag_tag-2')));
    await tester.pumpAndSettle();
    expect(find.text('已选 2/10'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('detailTagsSave')));
    await tester.pumpAndSettle();
    final saved = (await harness.repository.fetchMistakes()).first.mistake;
    expect(saved.tagIds.toSet(), {'tag-1', 'tag-2'});

    await tester.tap(find.byKey(const ValueKey('archiveMistakeButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mistakeArchivedChip')), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('manageTagsButton')));
    await tester.pumpAndSettle();
    expect(find.textContaining('自定义标签 2/50'), findsOneWidget);
    expect(find.byKey(const ValueKey('tagCount_tag-1')), findsOneWidget);
    expect(find.text('0 道错题（不含已归档） · 排序 2'), findsOneWidget);
  });

  testWidgets('死信页展示新错误码的友好说明', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final harness = AppWidgetHarness();
    await harness.store.applyLocalMutation(
      SyncScopes.userData,
      Mutation(
        mutationId: 'dead-tag',
        entityType: 'tag',
        entityId: 'tag-x',
        op: SyncOps.create,
        clientUpdatedAt: testNow,
        payload: const {'id': 'tag-x', 'name': 'dup'},
      ),
    );
    await harness.store.markFailed(
      SyncScopes.userData,
      'dead-tag',
      code: 'TAG_NAME_DUPLICATE',
      message: 'dup',
    );
    await tester.pumpWidget(MathApp(repository: harness.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('manageDeadMutationsButton')));
    await tester.pumpAndSettle();
    expect(find.text('失败码：TAG_NAME_DUPLICATE'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('deadFailureHint_dead-tag')),
      findsOneWidget,
    );
  });
}
