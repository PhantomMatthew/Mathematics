import 'dart:async';

class SyncScheduler {
  SyncScheduler(
    this._sync, {
    this.debounceDelay = const Duration(seconds: 30),
    this.periodicInterval = const Duration(minutes: 5),
    void Function(Object error)? onError,
  }) : _onError = onError ?? _ignoreError {
    if (debounceDelay < Duration.zero) {
      throw ArgumentError.value(
        debounceDelay,
        'debounceDelay',
        'Must not be negative.',
      );
    }
    if (periodicInterval <= Duration.zero) {
      throw ArgumentError.value(
        periodicInterval,
        'periodicInterval',
        'Must be greater than zero.',
      );
    }
  }

  final Future<void> Function() _sync;
  final Duration debounceDelay;
  final Duration periodicInterval;
  final void Function(Object error) _onError;

  Timer? _debounceTimer;
  Timer? _periodicTimer;
  Future<void>? _activeSync;
  bool _syncQueued = false;
  bool _disposed = false;

  bool get isPeriodicRunning => _periodicTimer?.isActive ?? false;
  bool get isSyncing => _activeSync != null;

  Future<void> onAppStart() => syncNow();

  Future<void> onForeground() => syncNow();

  Future<void> syncNow() {
    if (_disposed) {
      return Future<void>.value();
    }
    _syncQueued = true;
    return _activeSync ??= _drainSyncQueue();
  }

  void onLocalChange() {
    if (_disposed) {
      return;
    }
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounceDelay, () {
      _debounceTimer = null;
      syncNow();
    });
  }

  void startPeriodic() {
    if (_disposed || isPeriodicRunning) {
      return;
    }
    _periodicTimer = Timer.periodic(periodicInterval, (_) => syncNow());
  }

  void stopPeriodic() {
    _periodicTimer?.cancel();
    _periodicTimer = null;
  }

  Future<void> whenIdle() => _activeSync ?? Future<void>.value();

  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    stopPeriodic();
  }

  Future<void> _drainSyncQueue() async {
    try {
      while (_syncQueued) {
        _syncQueued = false;
        try {
          await _sync();
        } catch (error) {
          _onError(error);
        }
      }
    } finally {
      _activeSync = null;
    }
  }

  static void _ignoreError(Object error) {}
}
