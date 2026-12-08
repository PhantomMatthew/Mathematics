import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/core/practice/practice_draft.dart';
import 'package:math_mistakes/data/repository/practice_repository.dart';

import 'test_doubles.dart';

void main() {
  test('练习要求真实学科目录，已删学科的知识点不能触发生成', () async {
    final harness = AppWidgetHarness();
    await expectLater(
      harness.repository.practice.createPracticeSet(
        const CreatePracticeSetRequest(source: 'SMART'),
      ),
      throwsA(isA<PracticeException>()),
    );
    await harness.store.applyChanges(SyncScopes.catalog, [
      PullChange(
        syncSeq: 1,
        entityType: 'subject',
        entityId: '42',
        op: SyncOps.upsert,
        payload: {'id': 42, 'name': '英语'},
      ),
      PullChange(
        syncSeq: 2,
        entityType: 'knowledge_point',
        entityId: '77',
        op: SyncOps.upsert,
        payload: {'id': 77, 'subject_id': 42, 'name': '语法'},
      ),
    ], 2);
    await harness.repository.practice.createPracticeSet(
      const CreatePracticeSetRequest(source: 'KP', kpId: 77),
    );
    expect(harness.api.lastCreatePracticeRequest?.kpId, 77);
    await harness.store.applyChanges(SyncScopes.catalog, [
      PullChange(
        syncSeq: 3,
        entityType: 'subject',
        entityId: '42',
        op: SyncOps.delete,
      ),
      PullChange(
        syncSeq: 4,
        entityType: 'subject',
        entityId: '9',
        op: SyncOps.upsert,
        payload: {'id': 9, 'name': '物理'},
      ),
    ], 4);
    await harness.store.applyChanges(SyncScopes.userData, [
      PullChange(
        syncSeq: 1,
        entityType: 'mistake',
        entityId: 'stale',
        op: SyncOps.upsert,
        payload: {'id': 'stale', 'subject_id': 42},
      ),
    ], 1);
    await expectLater(
      harness.repository.practice.createPracticeSet(
        const CreatePracticeSetRequest(source: 'KP', kpId: 77),
      ),
      throwsA(isA<PracticeException>()),
    );
    await expectLater(
      harness.repository.practice.createPracticeSet(
        const CreatePracticeSetRequest(source: 'MANUAL', mistakeIds: ['stale']),
      ),
      throwsA(isA<PracticeException>()),
    );
    expect(harness.api.createPracticeCalls, 1);
  });

  test('历史列表按 next_cursor 续页，即使 has_more 漏设', () async {
    final harness = AppWidgetHarness();
    harness.api.listPracticeSetsHandler = (status, cursor, limit) async {
      if (cursor.isEmpty) {
        return PracticeSetPage(
          items: [PracticeSet(id: 'set-1')],
          nextCursor: 'page-2',
        );
      }
      expect(cursor, 'page-2');
      return PracticeSetPage(items: [PracticeSet(id: 'set-2')]);
    };

    final sets = await harness.repository.practice.listAllPracticeSets();

    expect(sets.map((set) => set.id), ['set-1', 'set-2']);
    expect(harness.api.lastPracticeListCursor, 'page-2');
  });

  test('创建后按 2.5 秒轮询到 READY，超时有界且可取消', () async {
    final sleeps = <Duration>[];
    final harness = AppWidgetHarness(
      sleeper: (delay) async => sleeps.add(delay),
    );
    var calls = 0;
    harness.api.getPracticeSetHandler = (id) async {
      calls += 1;
      return calls == 1 ? _detail(id, status: 'GENERATING') : _detail(id);
    };

    final detail = await harness.repository.practice.waitForPracticeSet(
      'set-1',
    );
    expect(detail.set.status, PracticeSetStatus.ready);
    expect(sleeps, [const Duration(milliseconds: 2500)]);

    harness.api.getPracticeSetHandler = (id) async =>
        _detail(id, status: 'GENERATING');
    await expectLater(
      harness.repository.practice.waitForPracticeSet(
        'set-1',
        timeout: Duration.zero,
      ),
      throwsA(isA<TimeoutException>()),
    );
    harness.api.getPracticeSetHandler = (id) async =>
        _detail(id, status: 'FAILED');
    await expectLater(
      harness.repository.practice.waitForPracticeSet('failed-set'),
      throwsA(isA<PracticeException>()),
    );

    final sleepStarted = Completer<void>();
    final unfinished = Completer<void>();
    final cancellable = AppWidgetHarness(
      sleeper: (_) {
        if (!sleepStarted.isCompleted) {
          sleepStarted.complete();
        }
        return unfinished.future;
      },
    );
    cancellable.api.getPracticeSetHandler = (id) async =>
        _detail(id, status: 'GENERATING');
    final token = CancelToken();
    final waiting = cancellable.repository.practice.waitForPracticeSet(
      'set-1',
      cancelToken: token,
    );
    await sleepStarted.future;
    token.cancel();
    await expectLater(waiting, throwsA(isA<PracticeException>()));
  });

  test('交卷对齐 REST 与 append-only payload，mutationId 和 entityId 一致', () async {
    final harness = AppWidgetHarness(sleeper: (_) async {});
    final detail = PracticeSetDetail(
      set: PracticeSet(id: 'set-1', status: 'READY', totalCount: 2),
      items: const [
        PracticeItemView(
          itemId: 'item-1',
          seq: 1,
          problem: PracticeProblemView(id: 'problem-1'),
        ),
        PracticeItemView(
          itemId: 'item-2',
          seq: 2,
          problem: PracticeProblemView(id: 'problem-2'),
        ),
      ],
    );
    const answers = [
      PracticeAnswer(
        itemId: 'item-1',
        userAnswer: 'A',
        durationMs: 900,
        attemptId: 'attempt-1',
      ),
      PracticeAnswer(itemId: 'item-2'),
    ];

    await harness.repository.practice.submitPracticeAnswers(detail, answers);

    expect(harness.api.submitPracticeCalls, 1);
    expect(harness.api.lastPracticeAnswers, hasLength(2));
    expect(harness.api.lastPracticeAnswers[1].userAnswer, '');
    expect(harness.api.pushedMutations, hasLength(1));
    final mutation = harness.api.pushedMutations.single;
    expect(mutation.mutationId, 'attempt-1');
    expect(mutation.entityId, 'attempt-1');
    expect(mutation.entityType, 'practice_attempt');
    expect(mutation.op, SyncOps.create);
    expect(mutation.payload, {
      'id': 'attempt-1',
      'item_id': 'item-1',
      'problem_id': 'problem-1',
      'user_answer': 'A',
      'duration_ms': 900,
      'attempted_at': '2026-10-16T12:00:00.000Z',
    });
  });

  test('在线交卷失败时，留空的题也进入离线队列以便服务端判断整卷已交', () async {
    final harness = AppWidgetHarness(sleeper: (_) async {});
    harness.api.submitPracticeError = StateError('offline');
    final detail = PracticeSetDetail(
      set: PracticeSet(id: 'set-1', status: 'READY', totalCount: 2),
      items: const [
        PracticeItemView(
          itemId: 'item-1',
          problem: PracticeProblemView(id: 'problem-1'),
        ),
        PracticeItemView(
          itemId: 'item-2',
          problem: PracticeProblemView(id: 'problem-2'),
        ),
      ],
    );
    var nextId = 0;
    final draft = PracticeDraft(
      nowMs: () => 0,
      attemptIdGenerator: () => 'attempt-${nextId++}',
    )..answer('item-1', 'A');

    for (var attempt = 0; attempt < 2; attempt += 1) {
      await expectLater(
        harness.repository.practice.submitPracticeAnswers(
          detail,
          draft.export(['item-1', 'item-2']),
        ),
        throwsA(
          isA<PracticeSubmissionException>().having(
            (error) => error.queued,
            'queued',
            isTrue,
          ),
        ),
      );
    }

    final queued = await harness.store.pendingMutations(
      SyncScopes.practiceData,
    );
    expect(queued.map((mutation) => mutation.payload!['item_id']), [
      'item-1',
      'item-2',
    ]);
    expect(queued.last.payload!['user_answer'], '');
  });

  test('practice_data 离线只读缓存可回退，未 FINISHED 不返回答案成绩', () async {
    final harness = AppWidgetHarness();
    await _seedCache(harness);
    harness.api.getPracticeSetError = StateError('offline');
    harness.api.getPracticeResultError = StateError('offline');
    harness.api.listPracticeSetsHandler = (status, cursor, limit) {
      throw StateError('offline');
    };

    final detail = await harness.repository.practice.getPracticeSet(
      'set-ready',
    );
    expect(detail.fromCache, isTrue);
    expect(detail.items.single.problem.stemText, '缓存题干');
    final result = await harness.repository.practice.getPracticeResult(
      'set-finished',
    );
    expect(result.fromCache, isTrue);
    expect(result.items.single.problem.content.answer, '42');
    expect(result.items.single.gradedBy, 'REVIEW');
    final history = await harness.repository.practice.listPracticeSets();
    expect(history.fromCache, isTrue);
    expect(history.items, hasLength(2));

    await expectLater(
      harness.repository.practice.getPracticeResult('set-ready'),
      throwsA(isA<StateError>()),
    );
  });

  test('补全在线结果 problem.id 时保留题库加权分母', () async {
    final harness = AppWidgetHarness();
    harness.api.getPracticeResultHandler = (id) async => PracticeSetResult(
      set: PracticeSet(id: id, status: 'FINISHED', source: 'BANK'),
      earned: 70,
      total: 2,
      maxTotal: 100,
      items: [
        PracticeResultItem(
          itemId: 'item-1',
          problem: GeneratedProblem(
            content: const MistakeContent(answer: '42'),
          ),
        ),
      ],
    );
    harness.api.getPracticeSetHandler = (id) async => _detail(id);

    final result = await harness.repository.practice.getPracticeResult('set-1');

    expect(result.items.single.problem.id, 'problem-1');
    expect(result.maxTotal, 100);
  });
}

PracticeSetDetail _detail(String id, {String status = 'READY'}) {
  return PracticeSetDetail(
    set: PracticeSet(id: id, status: status, totalCount: 1),
    items: const [
      PracticeItemView(
        itemId: 'item-1',
        seq: 1,
        problem: PracticeProblemView(id: 'problem-1', stemText: '题干'),
      ),
    ],
  );
}

Future<void> _seedCache(AppWidgetHarness harness) async {
  final content = const MistakeContent(
    stemText: '缓存题干',
    answer: '42',
    analysis: '缓存解析',
  ).toJson();
  final encoded = base64Encode(utf8.encode(jsonEncode(content)));
  final changes = <PullChange>[];
  for (final setId in ['set-ready', 'set-finished']) {
    final status = setId == 'set-ready' ? 'READY' : 'FINISHED';
    final itemId = 'item-$setId';
    final problemId = 'problem-$setId';
    changes.addAll([
      PullChange(
        syncSeq: changes.length + 1,
        entityType: 'generated_problem',
        entityId: problemId,
        op: SyncOps.upsert,
        payload: {
          'id': problemId,
          'mistake_id': 'mistake-1',
          'content': encoded,
          'confidence_score': {'Float64': 0.8, 'Valid': true},
          'created_at': '2026-10-16T12:00:00Z',
        },
      ),
      PullChange(
        syncSeq: changes.length + 1,
        entityType: 'practice_set',
        entityId: setId,
        op: SyncOps.upsert,
        payload: {
          'id': setId,
          'status': status,
          'source': 'MANUAL',
          'total_count': 1,
          'sync_seq': '${changes.length + 1}',
        },
      ),
      PullChange(
        syncSeq: changes.length + 1,
        entityType: 'practice_item',
        entityId: itemId,
        op: SyncOps.upsert,
        payload: {
          'id': itemId,
          'set_id': setId,
          'problem_id': problemId,
          'mistake_id': 'mistake-1',
          'seq': '1',
        },
      ),
    ]);
    if (setId == 'set-finished') {
      changes.add(
        PullChange(
          syncSeq: changes.length + 1,
          entityType: 'practice_attempt',
          entityId: 'attempt-1',
          op: SyncOps.upsert,
          payload: {
            'id': 'attempt-1',
            'item_id': itemId,
            'problem_id': problemId,
            'user_answer': {'String': '41', 'Valid': true},
            'is_correct': {'Bool': false, 'Valid': true},
            'graded_by': {'String': 'REVIEW', 'Valid': true},
            'duration_ms': {'Int32': 900, 'Valid': true},
            'attempted_at': '2026-10-16T12:01:00Z',
          },
        ),
      );
    }
  }
  await harness.store.applyChanges(
    SyncScopes.practiceData,
    changes,
    changes.length,
  );
}
