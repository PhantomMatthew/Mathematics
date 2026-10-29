import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/upload/connectivity_monitor.dart';
import 'package:math_mistakes/core/upload/upload_scheduler.dart';

class _FakeConnectivity implements ConnectivityMonitor {
  _FakeConnectivity(this.online);

  bool online;
  final controller = StreamController<bool>.broadcast();

  @override
  Stream<bool> get onlineChanges => controller.stream;

  @override
  Future<bool> isOnline() async => online;

  void set(bool value) {
    online = value;
    controller.add(value);
  }
}

void main() {
  test('离线不运行；联网后立即忽略退避重试；入队触发运行', () {
    fakeAsync((async) {
      final start = async.getClock(DateTime.utc(2026)).now();
      final connectivity = _FakeConnectivity(false);
      final kicks = StreamController<void>.broadcast();
      final runs = <bool>[];
      final scheduler = UploadScheduler(
        run: ({bool ignoreBackoff = false}) async => runs.add(ignoreBackoff),
        nextDue: () async => null,
        kicks: kicks.stream,
        connectivity: connectivity,
        clock: () => start.add(async.elapsed),
      )..start();
      async.flushMicrotasks();
      expect(runs, isEmpty);

      connectivity.set(true);
      async.flushMicrotasks();
      expect(runs, [true]);

      kicks.add(null);
      async.flushMicrotasks();
      expect(runs, [true, false]);

      connectivity.set(false);
      kicks.add(null);
      async.flushMicrotasks();
      expect(runs, hasLength(2));

      scheduler.dispose();
      kicks.close();
    });
  });

  test('按下一次到期时间唤醒；进入前台立即重试；停止后不再运行', () {
    fakeAsync((async) {
      final start = DateTime.utc(2026);
      DateTime? due = start.add(const Duration(seconds: 30));
      final runs = <bool>[];
      final scheduler = UploadScheduler(
        run: ({bool ignoreBackoff = false}) async {
          runs.add(ignoreBackoff);
          if (runs.length >= 2) {
            due = null;
          }
        },
        nextDue: () async => due,
        kicks: const Stream<void>.empty(),
        clock: () => start.add(async.elapsed),
      )..start();
      async.flushMicrotasks();
      expect(runs, [true]);

      async.elapse(const Duration(seconds: 29));
      expect(runs, hasLength(1));
      async.elapse(const Duration(seconds: 2));
      expect(runs, [true, false]);

      async.elapse(const Duration(minutes: 5));
      expect(runs, hasLength(2), reason: '没有待处理项时不再唤醒');

      scheduler.onForeground();
      async.flushMicrotasks();
      expect(runs, [true, false, true]);

      scheduler.stop();
      scheduler.onForeground();
      async.flushMicrotasks();
      expect(runs, hasLength(3));
    });
  });
}
