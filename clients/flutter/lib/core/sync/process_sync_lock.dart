import 'dart:async';

import 'package:drift/native.dart' show SqliteException;
// Background Drift isolates wrap native SQLite errors in this public type.
// ignore: experimental_member_use
import 'package:drift/remote.dart' show DriftRemoteException;
import 'package:math_mistakes/data/db/app_database.dart';
import 'package:uuid/uuid.dart';

class ProcessSyncLock {
  ProcessSyncLock(
    this.database, {
    this.scope = '_sync_process_lock',
    this.lease = const Duration(seconds: 30),
    this.retryDelay = const Duration(milliseconds: 10),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       assert(lease > Duration.zero),
       assert(retryDelay > Duration.zero);

  final AppDatabase database;
  final String scope;
  final Duration lease;
  final Duration retryDelay;
  final DateTime Function() _clock;
  Future<void>? _opened;

  Future<void> run(Future<void> Function() action) async {
    await _ensureOpened();
    final owner = _newOwner();
    while (!await _tryAcquire(owner)) {
      await Future<void>.delayed(retryDelay);
    }
    final heartbeat = Timer.periodic(
      Duration(
        milliseconds: lease.inMilliseconds < 3
            ? lease.inMilliseconds
            : lease.inMilliseconds ~/ 3,
      ),
      (_) => unawaited(_renew(owner)),
    );
    try {
      await action();
    } finally {
      heartbeat.cancel();
      await _release(owner);
    }
  }

  Future<void> _ensureOpened() async {
    final opened = _opened;
    if (opened != null) {
      return opened;
    }
    final future = database.ensureSchema();
    _opened = future;
    try {
      await future;
    } catch (_) {
      if (identical(_opened, future)) {
        _opened = null;
      }
      rethrow;
    }
  }

  Future<bool> _tryAcquire(int owner) async {
    try {
      final now = _epochSeconds(_clock());
      await database.customStatement(
        'INSERT OR IGNORE INTO ${database.syncStates.actualTableName} '
        '(scope, cursor, last_synced_at_epoch) VALUES (?, ?, ?)',
        [scope, owner, now],
      );
      final row = await (database.select(
        database.syncStates,
      )..where((table) => table.scope.equals(scope))).getSingleOrNull();
      if (row == null) {
        return false;
      }
      if (row.cursor == owner) {
        return true;
      }
      final syncedAt = row.lastSyncedAtEpoch;
      if (syncedAt != null &&
          syncedAt <= now - (lease.inMilliseconds / 1000).ceil()) {
        await database.customStatement(
          'DELETE FROM ${database.syncStates.actualTableName} '
          'WHERE scope = ? AND cursor = ? AND last_synced_at_epoch = ?',
          [scope, row.cursor, syncedAt],
        );
      }
      return false;
    } catch (error) {
      if (_isBusy(error)) {
        return false;
      }
      rethrow;
    }
  }

  Future<void> _renew(int owner) async {
    try {
      await database.customStatement(
        'UPDATE ${database.syncStates.actualTableName} SET last_synced_at_epoch = ? '
        'WHERE scope = ? AND cursor = ?',
        [_epochSeconds(_clock()), scope, owner],
      );
    } catch (_) {}
  }

  Future<void> _release(int owner) async {
    while (true) {
      try {
        await database.customStatement(
          'DELETE FROM ${database.syncStates.actualTableName} WHERE scope = ? AND cursor = ?',
          [scope, owner],
        );
        return;
      } catch (error) {
        if (!_isBusy(error)) {
          rethrow;
        }
        await Future<void>.delayed(retryDelay);
      }
    }
  }

  static bool _isBusy(Object error) {
    if (error is DriftRemoteException) {
      return _isBusy(error.remoteCause);
    }
    return error is SqliteException &&
        (error.resultCode == 5 || error.resultCode == 6);
  }

  int _epochSeconds(DateTime value) {
    return value.toUtc().millisecondsSinceEpoch ~/ 1000;
  }

  int _newOwner() {
    final value = const Uuid().v4().replaceAll('-', '');
    return int.parse(value.substring(0, 15), radix: 16);
  }
}
