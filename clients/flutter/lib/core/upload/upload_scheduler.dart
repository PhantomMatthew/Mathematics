import 'dart:async';

import 'package:math_mistakes/core/upload/connectivity_monitor.dart';

/// Drives the upload queue: reacts to enqueue/retry kicks, connectivity
/// returning, app foreground, and wakes up when a backoff delay elapses.
class UploadScheduler {
  UploadScheduler({
    required Future<void> Function({bool ignoreBackoff}) run,
    required Future<DateTime?> Function() nextDue,
    required Stream<void> kicks,
    ConnectivityMonitor? connectivity,
    DateTime Function()? clock,
    this.minDelay = const Duration(seconds: 1),
    void Function(Object error)? onError,
  }) : _run = run,
       _nextDue = nextDue,
       _kicks = kicks,
       _connectivity = connectivity,
       _clock = clock ?? DateTime.now,
       _onError = onError ?? ((_) {});

  final Future<void> Function({bool ignoreBackoff}) _run;
  final Future<DateTime?> Function() _nextDue;
  final Stream<void> _kicks;
  final ConnectivityMonitor? _connectivity;
  final DateTime Function() _clock;
  final Duration minDelay;
  final void Function(Object error) _onError;

  StreamSubscription<void>? _kickSubscription;
  StreamSubscription<bool>? _connectivitySubscription;
  Timer? _timer;
  bool _started = false;
  bool _disposed = false;

  bool get isStarted => _started;

  void start() {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    _kickSubscription = _kicks.listen((_) => unawaited(_attempt()));
    _connectivitySubscription = _connectivity?.onlineChanges.listen((online) {
      if (online) {
        unawaited(_attempt(ignoreBackoff: true));
      } else {
        _timer?.cancel();
      }
    });
    unawaited(_attempt(ignoreBackoff: true));
  }

  void stop() {
    _started = false;
    _timer?.cancel();
    _timer = null;
    _kickSubscription?.cancel();
    _kickSubscription = null;
    _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
  }

  Future<void> onForeground() => _attempt(ignoreBackoff: true);

  Future<void> retryNow() => _attempt(ignoreBackoff: true);

  void dispose() {
    _disposed = true;
    stop();
  }

  Future<void> _attempt({bool ignoreBackoff = false}) async {
    if (!_started || _disposed) {
      return;
    }
    _timer?.cancel();
    final online = await (_connectivity?.isOnline() ?? Future.value(true));
    if (!online) {
      return;
    }
    try {
      await _run(ignoreBackoff: ignoreBackoff);
    } catch (error) {
      _onError(error);
    }
    await _scheduleWake();
  }

  Future<void> _scheduleWake() async {
    if (!_started || _disposed) {
      return;
    }
    DateTime? due;
    try {
      due = await _nextDue();
    } catch (error) {
      _onError(error);
    }
    if (due == null || !_started || _disposed) {
      return;
    }
    var delay = due.difference(_clock());
    if (delay < minDelay) {
      delay = minDelay;
    }
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(_attempt()));
  }
}
