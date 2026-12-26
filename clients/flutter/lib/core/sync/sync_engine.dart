import '../../data/db/local_store.dart';
import '../models/sync.dart';
import 'sync_api.dart';

class SyncScopeFailure {
  const SyncScopeFailure(this.scope, this.error, this.stackTrace);

  final String scope;
  final Object error;
  final StackTrace stackTrace;
}

class SyncAllException implements Exception {
  const SyncAllException(this.failures);

  final List<SyncScopeFailure> failures;

  @override
  String toString() {
    final scopes = failures.map((failure) => failure.scope).join(', ');
    return 'Sync failed for scopes: $scopes';
  }
}

typedef SyncExecutor = Future<void> Function(Future<void> Function() action);

Future<void> directSyncExecutor(Future<void> Function() action) => action();

class SyncCancelledException implements Exception {
  const SyncCancelledException();

  @override
  String toString() => 'Synchronization was cancelled.';
}

class SyncEngine {
  SyncEngine({
    required SyncApi api,
    required LocalStore store,
    int pushBatchSize = 200,
    int pullPageSize = 500,
    SyncExecutor? executor,
    Future<bool> Function()? prepareSession,
  }) : _api = api,
       _store = store,
       _pushBatchSize = _checkedLimit(pushBatchSize, 200, 'pushBatchSize'),
       _pullPageSize = _checkedLimit(pullPageSize, 500, 'pullPageSize'),
       _executor = executor ?? directSyncExecutor,
       _prepareSession = prepareSession;

  final SyncApi _api;
  final LocalStore _store;
  final int _pushBatchSize;
  final int _pullPageSize;
  final SyncExecutor _executor;
  final Future<bool> Function()? _prepareSession;

  Future<void>? _active;
  int _generation = 0;
  bool _accepting = true;

  Future<void> syncAll() => _run(_syncAll);

  Future<void> syncScope(String scope) =>
      _run((generation) => _syncScope(scope, generation));

  Future<void> pushPending(String scope) =>
      _run((generation) => _pushPending(scope, generation));

  Future<void> pullLoop(String scope) =>
      _run((generation) => _pullLoop(scope, generation));

  Future<void> _syncAll(int generation) async {
    _check(generation);
    final failures = <SyncScopeFailure>[];
    for (final scope in SyncScopes.all) {
      try {
        await _syncScope(scope, generation);
      } on SyncCancelledException {
        rethrow;
      } catch (error, stackTrace) {
        failures.add(SyncScopeFailure(scope, error, stackTrace));
      }
    }
    if (failures.isNotEmpty) {
      throw SyncAllException(failures);
    }
  }

  Future<void> _syncScope(String scope, int generation) async {
    _check(generation);
    if (scope != SyncScopes.catalog) {
      await _pushPending(scope, generation);
    }
    await _pullLoop(scope, generation);
  }

  Future<void> _pushPending(String scope, int generation) async {
    var stalledIds = <String>{};
    var stallRounds = 0;
    while (true) {
      _check(generation);
      final batch = await _store.pendingMutations(scope, _pushBatchSize);
      if (batch.isEmpty) {
        return;
      }
      final byId = {
        for (final mutation in batch) mutation.mutationId: mutation,
      };
      _check(generation);
      final response = await _api.push(scope, batch);
      _check(generation);
      final adjudicated = <String>{};
      for (final result in response.results) {
        final mutation = byId[result.mutationId];
        if (mutation == null) {
          continue;
        }
        adjudicated.add(result.mutationId);
        _check(generation);
        if (result.status == MutationStatus.duplicate &&
            result.code == 'DUPLICATE_MISTAKE') {
          final serverVersion = result.serverVersion;
          if (scope != SyncScopes.userData ||
              mutation.entityType != 'mistake' ||
              result.entityId.isEmpty ||
              serverVersion == null) {
            await _store.markFailed(
              scope,
              result.mutationId,
              code: 'DUPLICATE_WITHOUT_SERVER_VERSION',
              message: result.message,
            );
            continue;
          }
          await _store.applyDuplicate(
            scope: scope,
            entityType: mutation.entityType,
            discardedEntityId: mutation.entityId,
            existingEntityId: result.entityId,
            serverVersion: serverVersion,
            syncSeq: result.syncSeq,
          );
          continue;
        }
        switch (result.status) {
          case MutationStatus.applied:
          case MutationStatus.duplicate:
            await _store.markSynced(scope, result.mutationId, result.syncSeq);
          case MutationStatus.conflict:
            final serverVersion = result.serverVersion;
            if (serverVersion == null) {
              await _store.markFailed(
                scope,
                result.mutationId,
                code: result.code.isEmpty
                    ? 'CONFLICT_WITHOUT_SERVER_VERSION'
                    : result.code,
                message: result.message.isEmpty
                    ? '同步冲突缺少服务端版本'
                    : result.message,
              );
              continue;
            }
            await _store.applyConflict(
              scope: scope,
              entityType: mutation.entityType,
              entityId: mutation.entityId,
              serverVersion: serverVersion,
              syncSeq: result.syncSeq,
              mutationId: mutation.mutationId,
            );
          default:
            await _store.markFailed(
              scope,
              result.mutationId,
              code: result.code,
              message: result.message,
            );
        }
      }

      final missed = batch
          .map((mutation) => mutation.mutationId)
          .where((id) => !adjudicated.contains(id))
          .toSet();
      if (missed.isEmpty) {
        stalledIds = <String>{};
        stallRounds = 0;
      } else if (_sameIds(missed, stalledIds)) {
        stallRounds += 1;
        if (stallRounds >= 2) {
          for (final mutationId in missed) {
            _check(generation);
            await _store.markFailed(
              scope,
              mutationId,
              code: 'NO_ADJUDICATION',
              message: '服务端连续未返回 mutation 裁决结果',
            );
          }
          stalledIds = <String>{};
          stallRounds = 0;
        }
      } else {
        stalledIds = missed;
        stallRounds = 1;
      }
    }
  }

  Future<void> _pullLoop(String scope, int generation) async {
    _check(generation);
    final cursor = await _store.cursor(scope);
    try {
      await _pullAll(scope, cursor, generation);
    } on CursorExpiredException {
      _check(generation);
      await _store.rebuildScope(scope);
      await _store.setCursor(scope, 0);
      if (scope == SyncScopes.catalog) {
        await _api.clearCatalogEtag();
      }
      await _pullAll(scope, 0, generation);
    }
  }

  Future<void> _pullAll(String scope, int startCursor, int generation) async {
    var cursor = startCursor;
    while (true) {
      _check(generation);
      final response = await _api.pull(scope, cursor, _pullPageSize);
      _check(generation);
      await _store.applyChanges(scope, response.changes, response.nextCursor);
      if (!response.hasMore) {
        return;
      }
      if (response.nextCursor == cursor) {
        throw StateError('Pull cursor did not advance for $scope at $cursor.');
      }
      cursor = response.nextCursor;
    }
  }

  Future<void> _run(Future<void> Function(int generation) action) async {
    final previous = _active;
    final operation = _runAfter(previous, action);
    _active = operation;
    try {
      await operation;
    } finally {
      if (identical(_active, operation)) {
        _active = null;
      }
    }
  }

  Future<void> _runAfter(
    Future<void>? previous,
    Future<void> Function(int generation) action,
  ) async {
    if (previous != null) {
      try {
        await previous;
      } catch (_) {}
    }
    if (!_accepting) {
      return;
    }
    await _executor(() async {
      if (!_accepting) {
        return;
      }
      final generation = _generation;
      final prepare = _prepareSession;
      if (prepare != null && !await prepare()) {
        throw const SyncCancelledException();
      }
      _check(generation);
      await action(generation);
    });
  }

  void cancel() {
    _generation += 1;
    _accepting = false;
    _api.cancelSync();
  }

  void resume() {
    _accepting = true;
  }

  Future<void> whenIdle() async {
    while (_active != null) {
      try {
        await _active;
      } catch (_) {}
    }
  }

  void _check(int generation) {
    if (generation != _generation) {
      throw const SyncCancelledException();
    }
  }

  static bool _sameIds(Set<String> left, Set<String> right) {
    return left.length == right.length && left.containsAll(right);
  }

  static int _checkedLimit(int value, int maximum, String name) {
    if (value <= 0) {
      throw ArgumentError.value(value, name, 'Must be greater than zero.');
    }
    return value > maximum ? maximum : value;
  }
}
