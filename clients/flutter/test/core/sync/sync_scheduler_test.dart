import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/sync/sync_scheduler.dart';

void main() {
  test(
    'overlapping manual triggers coalesce into one follow-up sync',
    () async {
      final gate = Completer<void>();
      var calls = 0;
      final scheduler = SyncScheduler(() async {
        calls += 1;
        if (calls == 1) {
          await gate.future;
        }
      });
      addTearDown(scheduler.dispose);

      final first = scheduler.syncNow();
      final second = scheduler.syncNow();
      final third = scheduler.syncNow();
      expect(calls, 1);

      gate.complete();
      await Future.wait([first, second, third]);

      expect(calls, 2);
      expect(scheduler.isSyncing, isFalse);
    },
  );

  test(
    'local changes use the injected debounce and merge into one run',
    () async {
      var calls = 0;
      final scheduler = SyncScheduler(
        () async => calls += 1,
        debounceDelay: const Duration(milliseconds: 15),
      );
      addTearDown(scheduler.dispose);

      scheduler.onLocalChange();
      scheduler.onLocalChange();
      scheduler.onLocalChange();
      await _waitUntil(() => calls == 1);
      await Future<void>.delayed(const Duration(milliseconds: 25));

      expect(calls, 1);
    },
  );

  test('periodic sync can start and stop without OS background APIs', () async {
    var calls = 0;
    final scheduler = SyncScheduler(
      () async => calls += 1,
      periodicInterval: const Duration(milliseconds: 5),
    );
    addTearDown(scheduler.dispose);

    scheduler.startPeriodic();
    expect(scheduler.isPeriodicRunning, isTrue);
    await _waitUntil(() => calls > 0);
    scheduler.stopPeriodic();
    final stoppedAt = calls;
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(scheduler.isPeriodicRunning, isFalse);
    expect(calls, stoppedAt);
  });

  test(
    'sync errors are delivered to onError without killing later runs',
    () async {
      final errors = <Object>[];
      var calls = 0;
      final scheduler = SyncScheduler(() async {
        calls += 1;
        throw StateError('offline');
      }, onError: errors.add);
      addTearDown(scheduler.dispose);

      await scheduler.syncNow();
      await scheduler.syncNow();

      expect(calls, 2);
      expect(errors, hasLength(2));
      expect(errors.every((error) => error is StateError), isTrue);
    },
  );
}

Future<void> _waitUntil(bool Function() condition) async {
  final stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > const Duration(seconds: 1)) {
      fail('Condition was not met within one second.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}
