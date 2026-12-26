import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:exercitare/core/models/json_utils.dart';
import 'package:exercitare/core/models/sync.dart';
import 'package:exercitare/core/sync/sync_api.dart';
import 'package:exercitare/core/sync/sync_engine.dart';
import 'package:exercitare/data/db/local_store.dart';
import 'package:exercitare/data/db/app_database.dart';
import 'package:exercitare/data/db/drift_local_store.dart';
import 'package:exercitare/data/db/memory_local_store.dart';

void main() {
  late InMemoryLocalStore store;
  late FakeSyncApi api;
  late SyncEngine engine;

  setUp(() {
    store = InMemoryLocalStore(clock: () => DateTime.utc(2026, 1, 2));
    api = FakeSyncApi();
    engine = SyncEngine(api: api, store: store);
  });

  for (final sqlite in [false, true]) {
    final implementation = sqlite ? 'SQLite' : 'memory';
    for (final delete in [false, true]) {
      test(
        '$implementation in-flight conflict retains and uploads later ${delete ? 'delete' : 'edit'}',
        () async {
          final database = sqlite ? AppDatabase(NativeDatabase.memory()) : null;
          if (database != null) addTearDown(database.close);
          final LocalStore target = database == null
              ? store
              : DriftLocalStore(database);
          final started = Completer<void>();
          final release = Completer<void>();
          await target.applyLocalMutation(
            SyncScopes.userData,
            _mutation('sent', 'm1'),
          );
          api.onPush = (scope, mutations) async {
            if (mutations.single.mutationId == 'sent') {
              started.complete();
              await release.future;
              return PushResponse(
                scope: scope,
                results: [
                  MutationResult(
                    mutationId: 'sent',
                    status: MutationStatus.conflict,
                    syncSeq: 20,
                    serverVersion: _mistakePayload('m1', source: 'server'),
                  ),
                ],
              );
            }
            expect(mutations.single.mutationId, 'new');
            expect(mutations.single.baseSeq, 20);
            expect(
              mutations.single.op,
              delete ? SyncOps.delete : SyncOps.update,
            );
            expect(
              (await target.getEntity(
                scope,
                'mistake',
                'm1',
              ))?.payload['source'],
              delete ? null : 'new',
            );
            return PushResponse(
              scope: scope,
              results: [_result('new', MutationStatus.applied, 'm1', 21)],
            );
          };
          final sync = SyncEngine(
            api: api,
            store: target,
          ).pushPending(SyncScopes.userData);
          await started.future;
          await target.applyLocalMutation(
            SyncScopes.userData,
            _mutation('new', 'm1').copyWith(
              op: delete ? SyncOps.delete : SyncOps.update,
              payload: _mistakePayload('m1', source: 'new'),
            ),
          );
          release.complete();
          await sync;
          expect(
            api.pushCalls.map((call) => call.mutations.single.mutationId),
            ['sent', 'new'],
          );
          expect(
            (await target.fetchConflictSnapshots(
              SyncScopes.userData,
              'mistake',
              'm1',
            )).single.payload['source'],
            'local',
          );
        },
      );
    }

    for (final expires in [false, true]) {
      test(
        '$implementation in-flight ${expires ? 'expired' : 'normal'} pull preserves overlays and dead deletes',
        () async {
          final database = sqlite ? AppDatabase(NativeDatabase.memory()) : null;
          if (database != null) addTearDown(database.close);
          final LocalStore target = database == null
              ? store
              : DriftLocalStore(database);
          const scope = SyncScopes.userData;
          await target.setCursor(scope, 10);
          await target.applyLocalMutation(scope, _mutation('failed', 'failed'));
          await target.markFailed(scope, 'failed');
          final started = Completer<void>();
          final release = Completer<void>();
          api.onPull = (scope, cursor, _) async {
            if (cursor == 10) {
              started.complete();
              await release.future;
              if (expires) throw CursorExpiredException(scope, 20);
            }
            return PullResponse(
              scope: scope,
              nextCursor: 30,
              changes: [
                for (final id in ['edit', 'delete', 'dead-delete', 'failed'])
                  _change(30, id, _mistakePayload(id, source: 'server')),
              ],
            );
          };
          final sync = SyncEngine(api: api, store: target).pullLoop(scope);
          await started.future;
          await target.applyLocalMutation(scope, _mutation('edit', 'edit'));
          await target.applyLocalMutation(
            scope,
            _mutation('delete', 'delete').copyWith(op: SyncOps.delete),
          );
          await target.applyLocalMutation(
            scope,
            _mutation(
              'dead-delete',
              'dead-delete',
            ).copyWith(op: SyncOps.delete),
          );
          await target.markFailed(scope, 'dead-delete');
          release.complete();
          await sync;
          expect(
            api.pullCalls.map((call) => call.cursor),
            expires ? [10, 0] : [10],
          );
          expect(
            (await target.getEntity(
              scope,
              'mistake',
              'edit',
            ))!.payload['source'],
            'local',
          );
          expect(
            (await target.getEntity(scope, 'mistake', 'failed'))!.syncStatus,
            LocalSyncStatus.failed,
          );
          expect(await target.getEntity(scope, 'mistake', 'delete'), isNull);
          expect(
            await target.getEntity(scope, 'mistake', 'dead-delete'),
            isNull,
          );
          expect((await target.pendingMutations(scope)).map((m) => m.baseSeq), [
            30,
            30,
          ]);
          expect(
            (await target.fetchDeadMutations()).map((d) => d.mutation.baseSeq),
            [30, 30],
          );
        },
      );
    }
  }

  test(
    'push handles applied, duplicate, conflict and error independently',
    () async {
      for (final id in ['applied', 'duplicate', 'conflict', 'error']) {
        await store.applyLocalMutation(
          SyncScopes.userData,
          _mutation('mutation-$id', id),
        );
      }
      api.onPush = (scope, mutations) async {
        return PushResponse(
          scope: scope,
          results: [
            _result('mutation-applied', MutationStatus.applied, 'applied', 1),
            _result(
              'mutation-duplicate',
              MutationStatus.duplicate,
              'duplicate',
              2,
            ),
            MutationResult(
              mutationId: 'mutation-conflict',
              status: MutationStatus.conflict,
              entityType: 'mistake',
              entityId: 'conflict',
              syncSeq: 3,
              serverVersion: _mistakePayload('conflict', source: 'server'),
            ),
            MutationResult(
              mutationId: 'mutation-error',
              status: MutationStatus.error,
              entityType: 'mistake',
              entityId: 'error',
              code: 'VALIDATION_FAILED',
              message: '题干不合法',
            ),
          ],
        );
      };

      await engine.pushPending(SyncScopes.userData);

      expect(await store.pendingMutations(SyncScopes.userData), isEmpty);
      final applied = await store.getEntity(
        SyncScopes.userData,
        'mistake',
        'applied',
      );
      final duplicate = await store.getEntity(
        SyncScopes.userData,
        'mistake',
        'duplicate',
      );
      final conflict = await store.getEntity(
        SyncScopes.userData,
        'mistake',
        'conflict',
      );
      final error = await store.getEntity(
        SyncScopes.userData,
        'mistake',
        'error',
      );
      expect(applied!.syncStatus, LocalSyncStatus.synced);
      expect(applied.syncSeq, 1);
      expect(duplicate!.syncStatus, LocalSyncStatus.synced);
      expect(duplicate.syncSeq, 2);
      expect(conflict!.syncStatus, LocalSyncStatus.synced);
      expect(conflict.payload['source'], 'server');
      expect(store.snapshots.single.payload['source'], 'local');
      expect(error!.syncStatus, LocalSyncStatus.failed);
      expect(await store.deadMutationCounts(), {SyncScopes.userData: 1});
      final dead = await store.fetchDeadMutations();
      expect(dead.single.failureCode, 'VALIDATION_FAILED');
      expect(dead.single.failureMessage, '题干不合法');
    },
  );

  for (final sqlite in [false, true]) {
    test(
      '${sqlite ? 'SQLite' : 'memory'} duplicate create discards candidate and queue',
      () async {
        final database = sqlite ? AppDatabase(NativeDatabase.memory()) : null;
        if (database != null) addTearDown(database.close);
        final LocalStore target = database == null
            ? store
            : DriftLocalStore(database);
        const scope = SyncScopes.userData;
        final server = _mistakePayload('existing', source: 'server');
        await target.applyChanges(scope, [_change(5, 'existing', server)], 5);
        await target.applyLocalMutation(
          scope,
          _mutation('create', 'candidate'),
        );
        await target.applyLocalMutation(
          scope,
          _mutation('later-edit', 'candidate').copyWith(op: SyncOps.update),
        );
        api.onPush = (scope, mutations) async => PushResponse(
          scope: scope,
          results: [
            MutationResult(
              mutationId: 'create',
              status: MutationStatus.duplicate,
              entityType: 'mistake',
              entityId: 'existing',
              syncSeq: 8,
              serverVersion: server,
              code: 'DUPLICATE_MISTAKE',
            ),
          ],
        );

        await SyncEngine(api: api, store: target).pushPending(scope);

        expect(api.pushCalls, hasLength(1));
        expect(await target.getEntity(scope, 'mistake', 'candidate'), isNull);
        expect(
          (await target.getEntity(scope, 'mistake', 'existing'))?.payload,
          server,
        );
        expect(await target.pendingMutations(scope), isEmpty);
      },
    );
  }

  test('push drains the queue in batches of at most 200', () async {
    for (var index = 0; index < 201; index += 1) {
      await store.applyLocalMutation(
        SyncScopes.userData,
        _mutation('mutation-$index', 'm$index'),
      );
    }
    api.onPush = (scope, mutations) async {
      return PushResponse(
        scope: scope,
        results: [
          for (final mutation in mutations)
            _result(
              mutation.mutationId,
              MutationStatus.applied,
              mutation.entityId,
              1,
            ),
        ],
      );
    };

    await engine.pushPending(SyncScopes.userData);

    expect(api.pushCalls.map((call) => call.mutations.length), [200, 1]);
    expect(await store.pendingMutations(SyncScopes.userData), isEmpty);
  });

  test(
    'missing adjudications fail after two rounds without progress',
    () async {
      await store.applyLocalMutation(
        SyncScopes.userData,
        _mutation('mutation-stalled', 'm1'),
      );
      api.onPush = (scope, mutations) async => PushResponse(scope: scope);

      await engine.pushPending(SyncScopes.userData);

      expect(api.pushCalls, hasLength(2));
      expect(await store.pendingMutations(SyncScopes.userData), isEmpty);
      expect(await store.deadMutationCounts(), {SyncScopes.userData: 1});
      final entity = await store.getEntity(
        SyncScopes.userData,
        'mistake',
        'm1',
      );
      expect(entity!.syncStatus, LocalSyncStatus.failed);
    },
  );

  test('a missed adjudication can recover on the next round', () async {
    await store.applyLocalMutation(
      SyncScopes.userData,
      _mutation('mutation-retry', 'm1'),
    );
    var calls = 0;
    api.onPush = (scope, mutations) async {
      calls += 1;
      if (calls == 1) {
        return PushResponse(scope: scope);
      }
      return PushResponse(
        scope: scope,
        results: [_result('mutation-retry', MutationStatus.applied, 'm1', 8)],
      );
    };

    await engine.pushPending(SyncScopes.userData);

    expect(calls, 2);
    expect(await store.deadMutationCounts(), isEmpty);
    expect(
      (await store.getEntity(SyncScopes.userData, 'mistake', 'm1'))!.syncSeq,
      8,
    );
  });

  test(
    'pull applies ordered pages and follows hasMore with limit 500',
    () async {
      api.onPull = (scope, cursor, limit) async {
        if (cursor == 0) {
          return PullResponse(
            scope: scope,
            changes: [
              _change(2, 'm1', _mistakePayload('m1', source: 'new')),
              _change(1, 'm1', _mistakePayload('m1', source: 'old')),
            ],
            nextCursor: 2,
            hasMore: true,
          );
        }
        if (cursor == 2) {
          return PullResponse(
            scope: scope,
            changes: [_change(3, 'm2', _mistakePayload('m2'))],
            nextCursor: 3,
          );
        }
        throw StateError('Unexpected cursor $cursor');
      };

      await engine.pullLoop(SyncScopes.userData);

      expect(api.pullCalls.map((call) => call.cursor), [0, 2]);
      expect(api.pullCalls.map((call) => call.limit), [500, 500]);
      expect(await store.cursor(SyncScopes.userData), 3);
      final first = await store.getEntity(SyncScopes.userData, 'mistake', 'm1');
      expect(first!.payload['source'], 'new');
      expect(first.syncSeq, 2);
      expect(
        await store.getEntity(SyncScopes.userData, 'mistake', 'm2'),
        isNotNull,
      );
    },
  );

  test(
    'catalog cursor expiry clears scope and ETag before a full pull',
    () async {
      await store.applyChanges(SyncScopes.catalog, [
        PullChange(
          syncSeq: 4,
          entityType: 'subject',
          entityId: '1',
          op: SyncOps.upsert,
          payload: {'id': 1, 'name': 'Old'},
        ),
      ], 4);
      api.onPull = (scope, cursor, limit) async {
        if (cursor == 4) {
          throw const CursorExpiredException(SyncScopes.catalog, 10);
        }
        expect(cursor, 0);
        return PullResponse(
          scope: scope,
          changes: [
            PullChange(
              syncSeq: 1,
              entityType: 'subject',
              entityId: '2',
              op: SyncOps.upsert,
              payload: {'id': 2, 'name': 'New'},
            ),
          ],
          nextCursor: 1,
        );
      };

      await engine.pullLoop(SyncScopes.catalog);

      expect(api.clearCatalogEtagCalls, 1);
      expect(api.pullCalls.map((call) => call.cursor), [4, 0]);
      expect(await store.cursor(SyncScopes.catalog), 1);
      expect(await store.getEntity(SyncScopes.catalog, 'subject', '1'), isNull);
      expect(
        (await store.getEntity(
          SyncScopes.catalog,
          'subject',
          '2',
        ))!.payload['name'],
        'New',
      );
    },
  );

  test('syncScope pushes pending mutations before cursor rebuild', () async {
    await store.applyLocalMutation(
      SyncScopes.userData,
      _mutation('mutation-1', 'local'),
    );
    var pullCount = 0;
    api.onPull = (scope, cursor, limit) async {
      pullCount += 1;
      if (pullCount == 1) {
        throw const CursorExpiredException(SyncScopes.userData, 10);
      }
      return PullResponse(
        scope: scope,
        changes: [_change(1, 'remote', _mistakePayload('remote'))],
        nextCursor: 1,
      );
    };

    await engine.syncScope(SyncScopes.userData);

    expect(api.pushCalls, hasLength(1));
    expect(pullCount, 2);
    expect(api.clearCatalogEtagCalls, 0);
    expect(await store.pendingMutations(SyncScopes.userData), isEmpty);
    expect(
      await store.getEntity(SyncScopes.userData, 'mistake', 'local'),
      isNull,
    );
    expect(
      await store.getEntity(SyncScopes.userData, 'mistake', 'remote'),
      isNotNull,
    );
  });

  test('syncAll isolates scope errors and preserves scope order', () async {
    api.onPull = (scope, cursor, limit) async {
      if (scope == SyncScopes.catalog) {
        throw StateError('catalog unavailable');
      }
      return PullResponse(scope: scope, nextCursor: cursor);
    };

    Object? error;
    try {
      await engine.syncAll();
    } catch (caught) {
      error = caught;
    }

    expect(error, isA<SyncAllException>());
    expect(
      (error! as SyncAllException).failures.single.scope,
      SyncScopes.catalog,
    );
    expect(api.pullCalls.map((call) => call.scope), SyncScopes.all);
  });

  test('共享锁阻止清库与旧同步交错，失效会话不再发起请求', () async {
    var tail = Future<void>.value();
    Future<void> shared(Future<void> Function() action) {
      final previous = tail;
      final completer = Completer<void>();
      tail = completer.future;
      return () async {
        await previous;
        try {
          await action();
        } finally {
          completer.complete();
        }
      }();
    }

    var sessionActive = true;
    final first = SyncEngine(
      api: api,
      store: store,
      executor: shared,
      prepareSession: () async => sessionActive,
    );
    final second = SyncEngine(
      api: api,
      store: store,
      executor: shared,
      prepareSession: () async => sessionActive,
    );
    final started = Completer<void>();
    final response = Completer<PullResponse>();
    api.onPull = (scope, cursor, limit) {
      started.complete();
      return response.future;
    };

    final syncing = first.pullLoop(SyncScopes.userData);
    await started.future;
    var logoutFinished = false;
    final logout = shared(() async {
      sessionActive = false;
      await store.resetAll();
    }).then((_) => logoutFinished = true);
    await Future<void>.delayed(Duration.zero);
    expect(logoutFinished, isFalse);

    response.complete(
      PullResponse(
        scope: SyncScopes.userData,
        changes: [_change(1, 'old', _mistakePayload('old'))],
        nextCursor: 1,
      ),
    );
    await Future.wait([syncing, logout]);
    expect(await store.fetchMistakes(), isEmpty);

    await expectLater(
      second.pullLoop(SyncScopes.userData),
      throwsA(isA<SyncCancelledException>()),
    );
    expect(api.pullCalls, hasLength(1));
  });
}

MutationResult _result(
  String mutationId,
  String status,
  String entityId,
  int syncSeq,
) {
  return MutationResult(
    mutationId: mutationId,
    status: status,
    entityType: 'mistake',
    entityId: entityId,
    syncSeq: syncSeq,
  );
}

Mutation _mutation(String mutationId, String entityId) {
  return Mutation(
    mutationId: mutationId,
    entityType: 'mistake',
    entityId: entityId,
    op: SyncOps.create,
    clientUpdatedAt: DateTime.utc(2026, 1, 1),
    payload: _mistakePayload(entityId),
  );
}

PullChange _change(int syncSeq, String entityId, JsonObject payload) {
  return PullChange(
    syncSeq: syncSeq,
    entityType: 'mistake',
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
  };
}

class FakeSyncApi implements SyncApi {
  Future<PushResponse> Function(String scope, List<Mutation> mutations)? onPush;
  Future<PullResponse> Function(String scope, int cursor, int limit)? onPull;

  final List<({String scope, List<Mutation> mutations})> pushCalls = [];
  final List<({String scope, int cursor, int limit})> pullCalls = [];
  int clearCatalogEtagCalls = 0;

  @override
  Future<PushResponse> push(String scope, List<Mutation> mutations) {
    pushCalls.add((scope: scope, mutations: List.of(mutations)));
    final handler = onPush;
    if (handler != null) {
      return handler(scope, mutations);
    }
    return Future.value(
      PushResponse(
        scope: scope,
        results: [
          for (final mutation in mutations)
            _result(
              mutation.mutationId,
              MutationStatus.applied,
              mutation.entityId,
              1,
            ),
        ],
      ),
    );
  }

  @override
  Future<PullResponse> pull(String scope, int cursor, int limit) {
    pullCalls.add((scope: scope, cursor: cursor, limit: limit));
    final handler = onPull;
    if (handler != null) {
      return handler(scope, cursor, limit);
    }
    return Future.value(PullResponse(scope: scope, nextCursor: cursor));
  }

  @override
  Future<void> clearCatalogEtag() async {
    clearCatalogEtagCalls += 1;
  }

  int cancelSyncCalls = 0;

  @override
  void cancelSync() {
    cancelSyncCalls += 1;
  }
}
