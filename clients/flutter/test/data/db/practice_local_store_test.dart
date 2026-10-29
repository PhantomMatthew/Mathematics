import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/data/db/app_database.dart';
import 'package:math_mistakes/data/db/drift_local_store.dart';

void main() {
  test('Drift practice_data 四类实体 typed 只读读取', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(() => database.close());
    final store = DriftLocalStore(database);
    final content = base64Encode(
      utf8.encode(
        jsonEncode(const MistakeContent(stemText: '题干', answer: '42').toJson()),
      ),
    );
    await store.applyChanges(SyncScopes.practiceData, [
      PullChange(
        syncSeq: 1,
        entityType: 'generated_problem',
        entityId: 'problem-1',
        op: SyncOps.upsert,
        payload: {'id': 'problem-1', 'content': content},
      ),
      PullChange(
        syncSeq: 2,
        entityType: 'practice_set',
        entityId: 'set-1',
        op: SyncOps.upsert,
        payload: {'id': 'set-1', 'status': 'FINISHED', 'sync_seq': '2'},
      ),
      PullChange(
        syncSeq: 3,
        entityType: 'practice_item',
        entityId: 'item-1',
        op: SyncOps.upsert,
        payload: {
          'id': 'item-1',
          'set_id': 'set-1',
          'problem_id': 'problem-1',
          'seq': '1',
        },
      ),
      PullChange(
        syncSeq: 4,
        entityType: 'practice_attempt',
        entityId: 'attempt-1',
        op: SyncOps.upsert,
        payload: {
          'id': 'attempt-1',
          'item_id': 'item-1',
          'problem_id': 'problem-1',
          'user_answer': {'String': '42', 'Valid': true},
          'graded_by': {'String': 'MANUAL', 'Valid': true},
          'attempted_at': '2026-10-16T12:00:00Z',
        },
      ),
    ], 4);

    expect((await store.fetchPracticeSets()).single.status, 'FINISHED');
    expect(
      (await store.fetchPracticeItems('set-1')).single.problemId,
      'problem-1',
    );
    expect(await store.fetchPracticeItems('other'), isEmpty);
    expect(
      (await store.generatedProblemsByIds(['problem-1'])).single.content.answer,
      '42',
    );
    final attempt = (await store.fetchPracticeAttempts()).single;
    expect(attempt.userAnswer, '42');
    expect(attempt.gradedBy, 'MANUAL');
  });
}
