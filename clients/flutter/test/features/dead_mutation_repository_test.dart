import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/json_utils.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/data/db/local_store.dart';

import 'test_doubles.dart';

void main() {
  test('死信展示失败原因，重试恢复 PENDING，丢弃按 create/update 收敛', () async {
    final harness = AppWidgetHarness();
    await harness.store.applyLocalMutation(
      SyncScopes.userData,
      _mutation('create-dead', 'm-create'),
    );
    await harness.store.applyLocalMutation(
      SyncScopes.userData,
      _mutation('update-dead', 'm-update', op: SyncOps.update),
    );
    await harness.store.applyLocalMutation(
      SyncScopes.practiceData,
      _mutation('practice-dead', 'attempt-1', entityType: 'practice_attempt'),
    );
    await harness.store.markFailed(
      SyncScopes.userData,
      'create-dead',
      code: 'VALIDATION_FAILED',
      message: '题干不合法',
    );
    await harness.store.markFailed(
      SyncScopes.userData,
      'update-dead',
      code: 'CONFLICT',
      message: '服务端版本更新',
    );
    await harness.store.markFailed(
      SyncScopes.practiceData,
      'practice-dead',
      code: 'GRADING_FAILED',
      message: '判分失败',
    );

    var dead = await harness.repository.fetchDeadMutations();
    expect(dead, hasLength(2));
    expect(dead.map((item) => item.mutation.mutationId), [
      'create-dead',
      'update-dead',
    ]);
    expect(dead[0].failureCode, 'VALIDATION_FAILED');
    expect(dead[0].failureMessage, '题干不合法');
    expect(dead[1].failureCode, 'CONFLICT');
    expect(await harness.repository.deadMutationCount(), 2);
    expect(dead.any((item) => item.scope == SyncScopes.practiceData), isFalse);

    await harness.repository.retryDeadMutation(
      SyncScopes.userData,
      'create-dead',
    );
    var pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.map((item) => item.mutationId), ['create-dead']);
    expect(
      (await harness.store.getEntity(
        SyncScopes.userData,
        'mistake',
        'm-create',
      ))?.syncStatus,
      LocalSyncStatus.pending,
    );
    dead = await harness.repository.fetchDeadMutations();
    expect(dead.map((item) => item.mutation.mutationId), ['update-dead']);

    await harness.repository.discardDeadMutation(
      SyncScopes.userData,
      'update-dead',
    );
    expect(await harness.repository.fetchDeadMutations(), isEmpty);
    expect(
      (await harness.store.getEntity(
        SyncScopes.userData,
        'mistake',
        'm-update',
      ))?.syncStatus,
      LocalSyncStatus.synced,
    );

    await harness.store.markFailed(
      SyncScopes.userData,
      'create-dead',
      code: 'RETRY_FAILED',
      message: '重试仍失败',
    );
    await harness.repository.discardDeadMutation(
      SyncScopes.userData,
      'create-dead',
    );
    expect(
      await harness.store.getEntity(SyncScopes.userData, 'mistake', 'm-create'),
      isNull,
    );
    expect(await harness.store.pendingMutations(SyncScopes.userData), isEmpty);
    expect(await harness.repository.fetchDeadMutations(), isEmpty);
    expect(await harness.store.deadMutationCounts(), {
      SyncScopes.practiceData: 1,
    });
  });

  test('冲突快照可按错题只读查询并保留覆盖前内容', () async {
    final harness = AppWidgetHarness();
    await harness.store.applyLocalMutation(
      SyncScopes.userData,
      _mutation('mutation-conflict', 'm1'),
    );
    await harness.store.applyConflict(
      scope: SyncScopes.userData,
      entityType: 'mistake',
      entityId: 'm1',
      serverVersion: _payload('m1', stem: '服务端题干'),
      syncSeq: 12,
    );

    final snapshots = await harness.repository.fetchMistakeSnapshots('m1');

    expect(snapshots, hasLength(1));
    expect(snapshots.single.replacedBySeq, 12);
    expect(snapshots.single.payload['content']?['stem_text'], 'Question m1');
    expect(await harness.repository.fetchMistakeSnapshots('other'), isEmpty);
  });
}

Mutation _mutation(
  String mutationId,
  String entityId, {
  String entityType = 'mistake',
  String op = SyncOps.create,
}) {
  return Mutation(
    mutationId: mutationId,
    entityType: entityType,
    entityId: entityId,
    op: op,
    clientUpdatedAt: testNow,
    payload: op == SyncOps.delete ? null : _payload(entityId),
  );
}

JsonObject _payload(String id, {String? stem}) {
  return {
    'id': id,
    'subject_id': 1,
    'content': {'stem_text': stem ?? 'Question $id', 'analysis': '本地解析'},
  };
}
