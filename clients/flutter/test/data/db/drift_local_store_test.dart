import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/json_utils.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/core/upload/pending_upload.dart';
import 'package:math_mistakes/data/db/app_database.dart';
import 'package:math_mistakes/data/db/database_factory.dart';
import 'package:math_mistakes/data/db/drift_local_store.dart';
import 'package:math_mistakes/data/db/local_store.dart';
import 'package:math_mistakes/data/db/memory_local_store.dart';

void main() {
  group('DriftLocalStore', () {
    late AppDatabase database;
    late DriftLocalStore store;

    setUp(() {
      database = AppDatabase(NativeDatabase.memory());
      store = DriftLocalStore(database, clock: () => DateTime.utc(2026, 1, 2));
    });

    tearDown(() => database.close());

    for (final memory in [false, true]) {
      test(
        '${memory ? 'memory' : 'SQLite'} curriculum metadata survives snapshot rebuild and incremental upsert',
        () async {
          final LocalStore target = memory ? InMemoryLocalStore() : store;
          const metadata = <String, dynamic>{
            'version': '1.0.0-draft',
            'grade_min': 1,
            'grade_max': 6,
            'course_scope': 'core',
            'review_status': 'draft',
            'based_on': '课程标准',
            'reviewed_by': 'pending-teacher-review',
            'reviewed_at': '2026-10-29T00:00:00Z',
          };
          final payload = <String, dynamic>{
            'id': 99,
            'subject_id': 99,
            'code': 'primary-framework',
            'name': '音乐框架（待审核）',
            'stage': 'primary',
            'metadata': metadata,
          };
          await target.applyChanges(SyncScopes.catalog, [
            _change(1, 'curriculum', '99', payload),
          ], 1);
          expect(
            (await target.fetchCurricula()).single.metadata!.basedOn,
            '课程标准',
          );
          await target.rebuildScope(SyncScopes.catalog);
          await target.applyChanges(SyncScopes.catalog, [
            _change(2, 'curriculum', '99', payload),
          ], 2);
          expect(
            (await target.getEntity(
              SyncScopes.catalog,
              'curriculum',
              '99',
            ))!.payload['metadata'],
            metadata,
          );
          final restored = (await target.fetchCurricula()).single;
          expect(restored.metadata!.gradeMin, 1);
          expect(restored.metadata!.reviewedBy, 'pending-teacher-review');
          expect(restored.metadata!.reviewedAt, '2026-10-29T00:00:00Z');
          expect(restored.reviewLabel, '草案（待审核）');
          final updated = {
            ...metadata,
            'version': '1.1.0-draft',
            'grade_max': 5,
          };
          await target.applyChanges(SyncScopes.catalog, [
            _change(3, 'curriculum', '99', {...payload, 'metadata': updated}),
          ], 3);
          expect(
            (await target.fetchCurricula()).single.metadata!.version,
            '1.1.0-draft',
          );
          expect((await target.fetchCurricula()).single.gradeSpan, (1, 5));
        },
      );
    }

    for (final memory in [false, true]) {
      final implementation = memory ? 'memory' : 'SQLite';
      for (final delete in [false, true]) {
        test(
          '$implementation conflict preserves later ${delete ? 'delete' : 'edit'} and exact identity',
          () async {
            final LocalStore target = memory ? InMemoryLocalStore() : store;
            const scope = SyncScopes.userData;
            final sent = _mutation('sent', 'mistake', 'same', {
              'source': 'sent',
            });
            final later = _mutation('later', 'mistake', 'same', {
              'source': 'later',
            }, op: delete ? SyncOps.delete : SyncOps.update);
            await target.applyLocalMutation(scope, sent);
            await target.applyLocalMutation(scope, later);
            await target.applyLocalMutation(
              scope,
              _mutation('tag', 'tag', 'same', {'name': 'tag'}),
            );
            await target.applyLocalMutation(SyncScopes.reviewData, sent);
            await target.applyConflict(
              scope: scope,
              entityType: 'mistake',
              entityId: 'same',
              serverVersion: {'source': 'server'},
              syncSeq: 20,
              mutationId: delete ? null : 'sent',
            );

            final pending = await target.pendingMutations(scope);
            expect(pending.map((m) => m.mutationId), ['later', 'tag']);
            expect(pending.first.baseSeq, 20);
            expect(pending.last.baseSeq, 0);
            expect(
              (await target.pendingMutations(
                SyncScopes.reviewData,
              )).single.mutationId,
              'sent',
            );
            final entity = await target.getEntity(scope, 'mistake', 'same');
            if (delete) {
              expect(entity, isNull);
            } else {
              expect(entity!.payload['source'], 'later');
              expect(entity.syncStatus, LocalSyncStatus.pending);
              expect(entity.syncSeq, 20);
            }
            expect(
              (await target.fetchConflictSnapshots(
                scope,
                'mistake',
                'same',
              )).single.payload['source'],
              'sent',
            );
            await target.rebuildScope(scope);
            expect(
              (await target.fetchConflictSnapshots(
                scope,
                'mistake',
                'same',
              )).single.payload['source'],
              'sent',
            );
            await target.applyChanges(scope, [
              _change(21, 'mistake', 'same', {'source': 'server'}),
            ], 21);
            expect((await target.pendingMutations(scope)).first.baseSeq, 21);
            expect(
              (await target.getEntity(
                scope,
                'mistake',
                'same',
              ))?.payload['source'],
              delete ? null : 'later',
            );
          },
        );
      }

      test(
        '$implementation older ack retains pending and failed overlays through rebuild',
        () async {
          final LocalStore target = memory ? InMemoryLocalStore() : store;
          const scope = SyncScopes.userData;
          await target.applyLocalMutation(
            scope,
            _mutation('old', 'mistake', 'm1', {'source': 'old'}),
          );
          await target.applyLocalMutation(
            scope,
            _mutation('new', 'mistake', 'm1', {'source': 'new'}),
          );
          await target.markSynced(scope, 'old', 30);
          expect(
            (await target.getEntity(scope, 'mistake', 'm1'))!.syncStatus,
            LocalSyncStatus.pending,
          );
          await target.markFailed(scope, 'new');
          await target.applyLocalMutation(
            scope,
            _mutation('dead-delete', 'mistake', 'gone', {}, op: SyncOps.delete),
          );
          await target.markFailed(scope, 'dead-delete');
          await target.applyLocalMutation(
            scope,
            _mutation('pending', 'tag', 'tag', {'name': 'local'}),
          );
          await target.applyChanges(scope, [
            _change(31, 'mistake', 'clean', {'source': 'remote'}),
          ], 31);
          await target.rebuildScope(scope);
          expect(await target.cursor(scope), 0);
          expect(await target.getEntity(scope, 'mistake', 'clean'), isNull);
          expect(
            (await target.fetchDeadMutations()).map(
              (d) => d.mutation.mutationId,
            ),
            ['new', 'dead-delete'],
          );
          await target.applyChanges(scope, [
            _change(40, 'mistake', 'm1', {'source': 'server'}),
            _change(41, 'mistake', 'gone', {'source': 'server'}),
            PullChange(
              syncSeq: 42,
              entityType: 'tag',
              entityId: 'tag',
              op: SyncOps.delete,
            ),
          ], 42);
          expect(
            (await target.getEntity(scope, 'mistake', 'm1'))!.payload['source'],
            'new',
          );
          expect(
            (await target.getEntity(scope, 'mistake', 'm1'))!.syncStatus,
            LocalSyncStatus.failed,
          );
          expect(await target.getEntity(scope, 'mistake', 'gone'), isNull);
          expect(
            (await target.getEntity(scope, 'tag', 'tag'))!.payload['name'],
            'local',
          );
          expect(
            (await target.fetchDeadMutations()).first.mutation.baseSeq,
            40,
          );
          await target.clearScope(scope);
          expect(await target.fetchDeadMutations(), isEmpty);
          expect(await target.pendingMutations(scope), isEmpty);
        },
      );

      test(
        '$implementation conflicts honor server tombstones and monotonic sequence',
        () async {
          final LocalStore target = memory ? InMemoryLocalStore() : store;
          const scope = SyncScopes.userData;
          await target.applyLocalMutation(
            scope,
            _mutation('sent', 'mistake', 'm1', {'source': 'local'}),
          );
          await target.applyConflict(
            scope: scope,
            entityType: 'mistake',
            entityId: 'm1',
            serverVersion: {'deleted_at': '2026-10-28T00:00:00Z'},
            syncSeq: 20,
            mutationId: 'sent',
          );
          expect(await target.getEntity(scope, 'mistake', 'm1'), isNull);
          await target.applyChanges(scope, [
            _change(30, 'mistake', 'm2', {'source': 'new'}),
          ], 30);
          await target.applyChanges(scope, [
            _change(10, 'mistake', 'm2', {'source': 'old'}),
            PullChange(
              syncSeq: 11,
              entityType: 'mistake',
              entityId: 'm2',
              op: SyncOps.delete,
            ),
          ], 30);
          expect(
            (await target.getEntity(scope, 'mistake', 'm2'))!.payload['source'],
            'new',
          );
          await target.applyLocalMutation(
            scope,
            _mutation('old', 'mistake', 'm3', {'source': 'old'}),
          );
          await target.applyLocalMutation(
            scope,
            _mutation('new', 'mistake', 'm3', {'source': 'new'}),
          );
          await target.applyChanges(scope, [
            _change(40, 'mistake', 'm3', {'source': 'remote'}),
          ], 40);
          await target.markSynced(scope, 'old', 20);
          expect((await target.pendingMutations(scope)).single.baseSeq, 40);
          expect(
            (await target.getEntity(scope, 'mistake', 'm3'))!.syncStatus,
            LocalSyncStatus.pending,
          );
          await target.markFailed(scope, 'new');
          await target.applyLocalMutation(
            scope,
            _mutation('ack', 'mistake', 'm3', {'source': 'latest'}),
          );
          await target.markSynced(scope, 'ack', 21);
          expect((await target.getEntity(scope, 'mistake', 'm3'))!.syncSeq, 40);
          expect(
            (await target.getEntity(scope, 'mistake', 'm3'))!.syncStatus,
            LocalSyncStatus.failed,
          );
        },
      );
    }

    test(
      'applyChanges is transactional and does not advance on failure',
      () async {
        await store.setCursor(SyncScopes.userData, 7);
        final changes = [
          _change(8, 'mistake', 'm1', _mistakePayload('m1')),
          PullChange(
            syncSeq: 9,
            entityType: 'mistake',
            entityId: 'm2',
            op: 'unsupported',
            payload: _mistakePayload('m2'),
          ),
        ];

        await expectLater(
          store.applyChanges(SyncScopes.userData, changes, 9),
          throwsStateError,
        );

        expect(await store.cursor(SyncScopes.userData), 7);
        expect(
          await store.getEntity(SyncScopes.userData, 'mistake', 'm1'),
          isNull,
        );
      },
    );

    test(
      'review due filtering uses maintained epoch for pull and local writes',
      () async {
        final due = _reviewPlanPayload(
          'due',
          DateTime.utc(2026, 1, 1, 23, 59, 59),
        );
        final future = _reviewPlanPayload('future', DateTime.utc(2026, 1, 3));
        await store.applyChanges(SyncScopes.reviewData, [
          _change(2, 'review_plan', 'future', future),
          _change(1, 'review_plan', 'due', due),
        ], 2);

        var plans = await store.fetchDueReviewPlans(
          now: DateTime.utc(2026, 1, 2),
        );
        expect(plans.map((plan) => plan.id), ['due']);
        final dueRow = await store.getEntity(
          SyncScopes.reviewData,
          'review_plan',
          'due',
        );
        expect(
          dueRow!.dueAtEpoch,
          DateTime.utc(2026, 1, 1, 23, 59, 59).millisecondsSinceEpoch ~/ 1000,
        );

        await store.applyLocalMutation(
          SyncScopes.reviewData,
          _mutation(
            'mutation-future',
            'review_plan',
            'future',
            _reviewPlanPayload('future', DateTime.utc(2026, 1, 1, 12)),
            op: SyncOps.update,
            baseSeq: 2,
          ),
        );
        plans = await store.fetchDueReviewPlans(now: DateTime.utc(2026, 1, 2));
        expect(plans.map((plan) => plan.id), ['future', 'due']);
        expect(await store.cursor(SyncScopes.reviewData), 2);
      },
    );

    test('repository reads decode catalog, tags and batch mistakes', () async {
      await store.applyChanges(SyncScopes.userData, [
        _change(1, 'mistake', 'm1', _mistakePayload('m1')),
        _change(2, 'mistake', 'm2', _mistakePayload('m2')),
        _change(3, 'tag', 'tag-b', {
          'id': 'tag-b',
          'name': 'Beta',
          'sort_order': 2,
        }),
        _change(4, 'tag', 'tag-a', {
          'id': 'tag-a',
          'name': 'Alpha',
          'sort_order': 1,
        }),
      ], 4);
      await store.applyChanges(SyncScopes.catalog, [
        _change(1, 'subject', '1', {'id': 1, 'name': 'Math'}),
        _change(2, 'knowledge_point', '10', {
          'id': 10,
          'subject_id': 1,
          'name': 'Addition',
        }),
        _change(3, 'knowledge_edge', '20', {
          'id': 20,
          'from_kp': 9,
          'to_kp': 10,
        }),
      ], 3);

      expect((await store.fetchMistakes()).map((row) => row.id).toSet(), {
        'm1',
        'm2',
      });
      expect((await store.fetchTags()).map((row) => row.id), [
        'tag-a',
        'tag-b',
      ]);
      expect((await store.fetchSubjects()).single.name, 'Math');
      expect((await store.fetchKnowledgePoints()).single.subjectId, 1);
      expect((await store.fetchKnowledgeEdges()).single.toKp, 10);
      expect(
        (await store.mistakesByIds([
          'm2',
          'missing',
          'm1',
          'm2',
        ])).map((row) => row.id),
        ['m2', 'm1'],
      );
    });

    test(
      'conflict snapshots, dead counts and snapshot cleanup persist',
      () async {
        await store.applyLocalMutation(
          SyncScopes.userData,
          _mutation('mutation-1', 'mistake', 'm1', _mistakePayload('m1')),
        );
        await store.applyConflict(
          scope: SyncScopes.userData,
          entityType: 'mistake',
          entityId: 'm1',
          serverVersion: _mistakePayload('m1', source: 'server'),
          syncSeq: 12,
        );

        final snapshots = await database.select(database.localSnapshots).get();
        expect(snapshots, hasLength(1));
        expect(snapshots.single.replacedBySeq, 12);
        final queriedSnapshots = await store.fetchConflictSnapshots(
          SyncScopes.userData,
          'mistake',
          'm1',
        );
        expect(queriedSnapshots.single.payload['source'], 'local');
        final resolved = await store.getEntity(
          SyncScopes.userData,
          'mistake',
          'm1',
        );
        expect(resolved!.payload['source'], 'server');
        expect(resolved.syncStatus, LocalSyncStatus.synced);

        await store.applyLocalMutation(
          SyncScopes.userData,
          _mutation('mutation-2', 'mistake', 'm2', _mistakePayload('m2')),
        );
        await store.markFailed(SyncScopes.userData, 'mutation-2');
        expect(await store.deadMutationCounts(), {SyncScopes.userData: 1});

        await store.clearAllSnapshots();
        expect(await database.select(database.localSnapshots).get(), isEmpty);
      },
    );

    test('死信原因持久化，重试和丢弃同时收敛 mutation 与 entity', () async {
      await store.applyLocalMutation(
        SyncScopes.userData,
        _mutation('create-dead', 'mistake', 'm1', _mistakePayload('m1')),
      );
      await store.applyLocalMutation(
        SyncScopes.userData,
        _mutation(
          'update-dead',
          'mistake',
          'm2',
          _mistakePayload('m2'),
          op: SyncOps.update,
        ),
      );
      await store.markFailed(
        SyncScopes.userData,
        'create-dead',
        code: 'VALIDATION_FAILED',
        message: 'bad create',
      );
      await store.markFailed(
        SyncScopes.userData,
        'update-dead',
        code: 'CONFLICT',
        message: 'bad update',
      );

      var dead = await store.fetchDeadMutations();
      expect(dead, hasLength(2));
      expect(dead[0].failureCode, 'VALIDATION_FAILED');
      expect(dead[0].failureMessage, 'bad create');

      await store.retryFailedMutation(SyncScopes.userData, 'create-dead');
      expect(
        (await store.pendingMutations(
          SyncScopes.userData,
        )).map((mutation) => mutation.mutationId),
        ['create-dead'],
      );
      expect(
        (await store.getEntity(
          SyncScopes.userData,
          'mistake',
          'm1',
        ))?.syncStatus,
        LocalSyncStatus.pending,
      );
      final rows = await database.select(database.mutations).get();
      final retriedRow = rows.singleWhere(
        (row) => row.mutationId == 'create-dead',
      );
      expect(retriedRow.failureCode, isEmpty);
      expect(retriedRow.failureMessage, isEmpty);

      await store.markFailed(SyncScopes.userData, 'create-dead');
      await store.discardFailedMutation(SyncScopes.userData, 'create-dead');
      expect(
        await store.getEntity(SyncScopes.userData, 'mistake', 'm1'),
        isNull,
      );
      await store.discardFailedMutation(SyncScopes.userData, 'update-dead');
      expect(
        (await store.getEntity(
          SyncScopes.userData,
          'mistake',
          'm2',
        ))?.syncStatus,
        LocalSyncStatus.synced,
      );
      dead = await store.fetchDeadMutations();
      expect(dead, isEmpty);
    });

    test('resetAll clears entities, queue, snapshots and cursors', () async {
      await store.applyLocalMutation(
        SyncScopes.userData,
        _mutation('mutation-1', 'mistake', 'm1', _mistakePayload('m1')),
      );
      await store.applyConflict(
        scope: SyncScopes.userData,
        entityType: 'mistake',
        entityId: 'm1',
        serverVersion: _mistakePayload('m1'),
        syncSeq: 1,
      );
      await store.applyLocalMutation(
        SyncScopes.userData,
        _mutation('mutation-2', 'mistake', 'm2', _mistakePayload('m2')),
      );
      await store.setCursor(SyncScopes.userData, 20);

      await store.resetAll();

      expect(await database.select(database.localEntities).get(), isEmpty);
      expect(await database.select(database.mutations).get(), isEmpty);
      expect(await database.select(database.localSnapshots).get(), isEmpty);
      expect(await database.select(database.syncStates).get(), isEmpty);
      expect(await store.cursor(SyncScopes.userData), 0);
    });
  });

  test('v1 到 v2 迁移保留实体、mutation、cursor 和快照', () async {
    final directory = await Directory.systemTemp.createTemp('drift-v1-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/legacy.db');
    final payloadText = jsonEncode(_mistakePayload('legacy'));
    final database = AppDatabase(
      NativeDatabase(
        file,
        setup: (sqlite) {
          for (final statement in _v1Statements(payloadText)) {
            sqlite.execute(statement);
          }
        },
      ),
    );
    addTearDown(() => database.close());
    final store = DriftLocalStore(
      database,
      clock: () => DateTime.utc(2026, 1, 2),
    );

    expect((await store.fetchMistakes()).single.id, 'legacy');
    expect(
      (await store.pendingMutations(SyncScopes.userData)).single.mutationId,
      'mutation-legacy',
    );
    expect(await store.cursor(SyncScopes.userData), 41);
    final snapshots = await store.fetchConflictSnapshots(
      SyncScopes.userData,
      'mistake',
      'legacy',
    );
    expect(snapshots.single.replacedBySeq, 4);
    final version = await database
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(version.read<int>('user_version'), 3);
    final columns = await database
        .customSelect("PRAGMA table_info('mutations')")
        .get();
    final columnNames = columns.map((row) => row.read<String>('name')).toSet();
    expect(columnNames, containsAll(['failure_code', 'failure_message']));

    expect(await store.fetchPendingUploads(), isEmpty);
    await store.savePendingUpload(_pendingUpload('after-migration'));
    expect((await store.fetchPendingUploads()).single.id, 'after-migration');

    await store.markFailed(
      SyncScopes.userData,
      'mutation-legacy',
      code: 'LEGACY_FAILED',
      message: '迁移后写入失败原因',
    );
    final dead = await store.fetchDeadMutations();
    expect(dead.single.failureCode, 'LEGACY_FAILED');
    expect(dead.single.failureMessage, '迁移后写入失败原因');
  });

  test('v2 到 v3 迁移保留死信与数据，新建 pending_uploads，旧错题默认未归档', () async {
    final directory = await Directory.systemTemp.createTemp('drift-v2-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/legacy-v2.db');
    final payloadText = jsonEncode(_mistakePayload('legacy'));
    final statements = _v1Statements(payloadText)
      ..removeLast()
      ..addAll([
        'ALTER TABLE mutations ADD COLUMN failure_code TEXT',
        'ALTER TABLE mutations ADD COLUMN failure_message TEXT',
        "UPDATE mutations SET status = 'FAILED', failure_code = 'OLD_CODE', "
            "failure_message = '旧失败'",
        'PRAGMA user_version = 2',
      ]);
    final database = AppDatabase(
      NativeDatabase(
        file,
        setup: (sqlite) {
          for (final statement in statements) {
            sqlite.execute(statement);
          }
        },
      ),
    );
    addTearDown(() => database.close());
    final store = DriftLocalStore(
      database,
      clock: () => DateTime.utc(2026, 1, 2),
    );

    final mistake = (await store.fetchMistakes()).single;
    expect(mistake.id, 'legacy');
    expect(mistake.isArchived, isFalse);
    expect(await store.cursor(SyncScopes.userData), 41);
    final dead = await store.fetchDeadMutations();
    expect(dead.single.failureCode, 'OLD_CODE');
    expect(dead.single.failureMessage, '旧失败');
    final version = await database
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(version.read<int>('user_version'), 3);
    expect(await store.fetchPendingUploads(), isEmpty);
    await store.savePendingUpload(_pendingUpload('after-v2'));
    expect((await store.fetchPendingUploads()).single.id, 'after-v2');
  });

  for (final memory in [false, true]) {
    test(
      '${memory ? 'memory' : 'SQLite'} pending uploads round-trip and reset',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final LocalStore target = memory
            ? InMemoryLocalStore()
            : DriftLocalStore(db);
        final later = _pendingUpload('b', createdAt: DateTime.utc(2026, 1, 3));
        await target.savePendingUpload(later);
        await target.savePendingUpload(_pendingUpload('a'));
        expect((await target.fetchPendingUploads()).map((u) => u.id), [
          'a',
          'b',
        ]);

        final updated = later.copyWith(
          state: PendingUploadState.failed,
          objectKey: 'k',
          uploadUrl: 'https://u',
          uploadExpiresAt: DateTime.utc(2026, 1, 3, 1),
          objectUploaded: true,
          attempts: 2,
          nextAttemptAt: DateTime.utc(2026, 1, 3, 2),
          lastError: '失败',
        );
        await target.savePendingUpload(updated);
        final loaded = (await target.getPendingUpload('b'))!;
        expect(loaded.state, PendingUploadState.failed);
        expect(loaded.objectUploaded, isTrue);
        expect(loaded.uploadExpiresAt, DateTime.utc(2026, 1, 3, 1));
        expect(loaded.nextAttemptAt, DateTime.utc(2026, 1, 3, 2));
        expect(loaded.attempts, 2);
        expect(loaded.lastError, '失败');

        await target.deletePendingUpload('a');
        expect((await target.fetchPendingUploads()).single.id, 'b');
        await target.resetAll();
        expect(await target.fetchPendingUploads(), isEmpty);
      },
    );
  }

  test('real SQLite file persists entities, mutations and cursor', () async {
    final directory = await Directory.systemTemp.createTemp('drift-store-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/store.db');
    late AppDatabase database;
    addTearDown(() => database.close());

    database = await LocalDatabaseFactory.openFile(file);
    var store = DriftLocalStore(database);
    await store.applyLocalMutation(
      SyncScopes.userData,
      _mutation('mutation-1', 'mistake', 'm1', _mistakePayload('m1')),
    );
    await store.setCursor(SyncScopes.userData, 42);
    await database.close();

    database = await LocalDatabaseFactory.openFile(file);
    store = DriftLocalStore(database);
    expect((await store.fetchMistakes()).single.id, 'm1');
    expect(
      (await store.pendingMutations(SyncScopes.userData)).single.mutationId,
      'mutation-1',
    );
    expect(await store.cursor(SyncScopes.userData), 42);

    await store.markSynced(SyncScopes.userData, 'mutation-1', 43);
    expect(await store.pendingMutations(SyncScopes.userData), isEmpty);
    final entity = await store.getEntity(SyncScopes.userData, 'mistake', 'm1');
    expect(entity!.syncStatus, LocalSyncStatus.synced);
    expect(entity.syncSeq, 43);
  });

  test('openFile backs up an unreadable database and recreates it', () async {
    final directory = await Directory.systemTemp.createTemp('drift-recovery-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/broken.db');
    await file.writeAsBytes(List.generate(128, (index) => index % 251));

    final database = await LocalDatabaseFactory.openFile(file);
    addTearDown(() => database.close());

    final check = await database.customSelect('PRAGMA quick_check').getSingle();
    expect(check.read<String>('quick_check'), 'ok');
    expect(
      directory.listSync().where(
        (entry) => entry.path.contains('broken.db.corrupt-'),
      ),
      hasLength(1),
    );
  });
}

PendingUpload _pendingUpload(String id, {DateTime? createdAt}) {
  final created = createdAt ?? DateTime.utc(2026, 1, 2);
  return PendingUpload(
    id: id,
    subjectId: 1,
    difficulty: 3,
    filePath: '/files/$id.jpg',
    fileName: '$id.jpg',
    fileExtension: 'jpg',
    mimeType: 'image/jpeg',
    width: 2,
    height: 1,
    byteLength: 10,
    createdAt: created,
    updatedAt: created,
  );
}

List<String> _v1Statements(String payloadText) {
  return <String>[
    'CREATE TABLE local_entities ('
        'scope TEXT NOT NULL, entity_type TEXT NOT NULL, '
        'entity_id TEXT NOT NULL, payload TEXT NOT NULL, '
        'sync_seq INTEGER NOT NULL DEFAULT 0, '
        "sync_status TEXT NOT NULL DEFAULT 'SYNCED', "
        'due_at_epoch INTEGER, '
        'PRIMARY KEY (scope, entity_type, entity_id))',
    'CREATE TABLE mutations ('
        'enqueue_order INTEGER PRIMARY KEY AUTOINCREMENT, '
        'scope TEXT NOT NULL, mutation_id TEXT NOT NULL, '
        'entity_type TEXT NOT NULL, entity_id TEXT NOT NULL, '
        'op TEXT NOT NULL, base_seq INTEGER NOT NULL DEFAULT 0, '
        'client_updated_at TEXT NOT NULL, payload TEXT, '
        "status TEXT NOT NULL DEFAULT 'PENDING', "
        'UNIQUE (scope, mutation_id))',
    'CREATE TABLE local_snapshots ('
        'id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'scope TEXT NOT NULL, entity_type TEXT NOT NULL, '
        'entity_id TEXT NOT NULL, payload TEXT NOT NULL, '
        'replaced_by_seq INTEGER NOT NULL DEFAULT 0, '
        'created_at_epoch INTEGER NOT NULL, '
        'expires_at_epoch INTEGER NOT NULL)',
    'CREATE TABLE sync_states ('
        'scope TEXT PRIMARY KEY, cursor INTEGER NOT NULL DEFAULT 0, '
        'last_synced_at_epoch INTEGER)',
    'INSERT INTO local_entities (scope, entity_type, entity_id, payload, '
        'sync_seq, sync_status) VALUES ('
        "'user_data', 'mistake', 'legacy', "
        "${_sqlLiteral(payloadText)}, 5, 'PENDING')",
    'INSERT INTO mutations (scope, mutation_id, entity_type, entity_id, '
        'op, base_seq, client_updated_at, payload, status) VALUES ('
        "'user_data', 'mutation-legacy', 'mistake', 'legacy', 'create', 0, "
        "'2026-01-01T00:00:00.000Z', "
        "${_sqlLiteral(payloadText)}, 'PENDING')",
    'INSERT INTO local_snapshots (scope, entity_type, entity_id, payload, '
        'replaced_by_seq, created_at_epoch, expires_at_epoch) VALUES ('
        "'user_data', 'mistake', 'legacy', "
        '${_sqlLiteral(payloadText)}, 4, 100, 999999)',
    'INSERT INTO sync_states (scope, cursor) VALUES ('
        "'user_data', 41)",
    'PRAGMA user_version = 1',
  ];
}

String _sqlLiteral(String value) {
  return "'${value.replaceAll("'", "''")}'";
}

Mutation _mutation(
  String mutationId,
  String entityType,
  String entityId,
  JsonObject payload, {
  String op = SyncOps.create,
  int baseSeq = 0,
}) {
  return Mutation(
    mutationId: mutationId,
    entityType: entityType,
    entityId: entityId,
    op: op,
    baseSeq: baseSeq,
    clientUpdatedAt: DateTime.utc(2026, 1, 1),
    payload: payload,
  );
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

JsonObject _mistakePayload(String id, {String source = 'local'}) {
  return {
    'id': id,
    'subject_id': 1,
    'content': {'stem_text': 'Question $id'},
    'source': source,
    'tag_ids': <String>[],
    'kp_ids': <int>[],
  };
}

JsonObject _reviewPlanPayload(String id, DateTime nextReviewAt) {
  return {
    'id': id,
    'mistake_id': 'm1',
    'next_review_at': nextReviewAt.toIso8601String(),
    'interval_days': 1.0,
    'ease_factor': 2.5,
  };
}
