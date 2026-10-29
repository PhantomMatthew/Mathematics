import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/sync/process_sync_lock.dart';
import 'package:math_mistakes/data/db/app_database.dart';

void main() {
  test('SQLite 锁串行化两个连接的同步与清理', () async {
    final directory = await Directory.systemTemp.createTemp('sync-lock-test-');
    final foreground = AppDatabase(
      NativeDatabase.createInBackground(
        File('${directory.path}/database.sqlite'),
      ),
    );
    final background = AppDatabase(
      NativeDatabase.createInBackground(
        File('${directory.path}/database.sqlite'),
      ),
    );
    addTearDown(() async {
      await foreground.close();
      await background.close();
      await directory.delete(recursive: true);
    });
    final foregroundLock = ProcessSyncLock(
      foreground,
      retryDelay: const Duration(milliseconds: 2),
    );
    final backgroundLock = ProcessSyncLock(
      background,
      retryDelay: const Duration(milliseconds: 2),
    );
    final started = Completer<void>();
    final release = Completer<void>();
    var secondRan = false;

    final first = foregroundLock.run(() async {
      started.complete();
      await release.future;
    });
    await started.future;
    final second = backgroundLock.run(() async => secondRan = true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(secondRan, isFalse);

    release.complete();
    await Future.wait([first, second]);
    expect(secondRan, isTrue);
  });

  test('过期租约可被接管，正常释放不删除其他持有者', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final lock = ProcessSyncLock(database);
    await database.ensureSchema();
    await database.customStatement(
      'INSERT INTO ${database.syncStates.actualTableName} '
      '(scope, cursor, last_synced_at_epoch) '
      'VALUES (?, ?, ?)',
      [lock.scope, 123, 0],
    );

    await lock.run(() async {});
    final rows = await database.select(database.syncStates).get();
    expect(rows.where((row) => row.scope == lock.scope), isEmpty);
  });
}
