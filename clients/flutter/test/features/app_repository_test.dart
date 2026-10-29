import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/review.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/core/sync/sync_engine.dart';

import 'test_doubles.dart';

void main() {
  test('非数学目录按实际学科创建，空目录及已删除的学科不产生上传或 mutation', () async {
    final harness = AppWidgetHarness();
    for (final id in [42, 1]) {
      await harness.store.applyChanges(SyncScopes.catalog, [
        PullChange(
          syncSeq: id,
          entityType: 'subject',
          entityId: '$id',
          op: SyncOps.upsert,
          payload: {'id': id, 'name': id == 42 ? '英语' : '数学'},
        ),
      ], id);
      final created = await harness.repository.createMistake(
        subjectId: id,
        stemText: '题干',
        answer: '答案',
      );
      expect(created.subjectId, id);
      final captured = await harness.repository.createImageMistake(
        testCapturedImage(),
        subjectId: id,
      );
      expect(captured.subjectId, id);
    }
    await harness.store.clearScope(SyncScopes.userData);
    await harness.store.clearScope(SyncScopes.catalog);
    for (final id in [42, 1]) {
      await expectLater(
        harness.repository.createImageMistake(
          testCapturedImage(),
          subjectId: id,
        ),
        throwsStateError,
      );
      await expectLater(
        harness.repository.createMistake(
          subjectId: id,
          stemText: '题干',
          answer: '答案',
        ),
        throwsStateError,
      );
    }
    expect(harness.api.requestStsCalls, 2);
    expect(harness.api.uploadCalls, 2);
    expect(await harness.store.pendingMutations(SyncScopes.userData), isEmpty);
  });

  test('恢复会话先同步 catalog，会话失效清空全部本地状态', () async {
    final harness = AppWidgetHarness();
    await harness.store.applyChanges(SyncScopes.userData, [
      PullChange(
        syncSeq: 1,
        entityType: 'mistake',
        entityId: 'local',
        op: SyncOps.upsert,
        payload: {
          'id': 'local',
          'subject_id': 1,
          'content': {'stem_text': '本地错题'},
        },
      ),
    ], 1);

    await harness.repository.restoreSession();
    expect(harness.api.pullScopes, [SyncScopes.catalog]);
    expect(harness.repository.isAuthenticated, isTrue);

    await harness.repository.handleSessionInvalidated();
    expect(harness.repository.isAuthenticated, isFalse);
    expect(harness.repository.currentUser, isNull);
    expect(harness.api.tokens, isNull);
    expect(harness.api.clearCredentialsCalls, greaterThan(0));
    expect(await harness.store.fetchMistakes(), isEmpty);
    expect(await harness.store.cursor(SyncScopes.userData), 0);
    expect(harness.store.snapshots, isEmpty);
  });

  test('评分回写 plan 且只创建 review_log 上行 mutation', () async {
    final harness = AppWidgetHarness();
    final plan = ReviewPlan(
      id: 'plan-1',
      mistakeId: 'mistake-1',
      nextReviewAt: DateTime.utc(2026, 1, 1),
      mastery: Mastery.reviewing,
    );
    await harness.store.applyChanges(SyncScopes.reviewData, [
      PullChange(
        syncSeq: 7,
        entityType: 'review_plan',
        entityId: plan.id,
        op: SyncOps.upsert,
        payload: plan.toJson(),
      ),
    ], 7);

    final log = await harness.repository.submitReview(plan, Grade.remembered);
    final entity = await harness.store.getEntity(
      SyncScopes.reviewData,
      'review_plan',
      plan.id,
    );
    final updated = ReviewPlan.fromJson(entity!.payload);
    expect(updated.reviewCount, 1);
    expect(updated.intervalDays, 2.5);
    expect(
      updated.nextReviewAt,
      testNow.add(const Duration(days: 2, hours: 12)),
    );
    expect(log.grade, Grade.remembered);

    final pending = await harness.store.pendingMutations(SyncScopes.reviewData);
    expect(pending, hasLength(1));
    expect(pending.single.entityType, 'review_log');
    expect(pending.single.entityId, log.id);
    expect(await harness.store.cursor(SyncScopes.reviewData), 7);
  });

  test('登出取消旧同步，迟到响应不能在清库后回写', () async {
    final harness = AppWidgetHarness();
    await harness.repository.restoreSession();
    final pullStarted = Completer<void>();
    final response = Completer<PullResponse>();
    harness.api.pullHandler = (scope, cursor, limit) {
      if (scope != SyncScopes.userData) {
        return Future.value(PullResponse(scope: scope, nextCursor: cursor));
      }
      pullStarted.complete();
      return response.future;
    };

    final syncing = harness.repository.syncNow();
    final cancelled = expectLater(
      syncing,
      throwsA(isA<SyncCancelledException>()),
    );
    await pullStarted.future;
    var logoutFinished = false;
    final logout = harness.repository.logout().then((_) {
      logoutFinished = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(harness.api.cancelSyncCalls, 1);
    expect(logoutFinished, isFalse);

    response.complete(
      PullResponse(
        scope: SyncScopes.userData,
        changes: [
          PullChange(
            syncSeq: 1,
            entityType: 'mistake',
            entityId: 'old-user-mistake',
            op: SyncOps.upsert,
            payload: {
              'id': 'old-user-mistake',
              'subject_id': 1,
              'content': {'stem_text': '不应回写'},
            },
          ),
        ],
        nextCursor: 1,
      ),
    );

    await cancelled;
    await logout;
    expect(harness.repository.isAuthenticated, isFalse);
    expect(await harness.store.fetchMistakes(), isEmpty);
    expect(await harness.store.cursor(SyncScopes.userData), 0);
  });
}
