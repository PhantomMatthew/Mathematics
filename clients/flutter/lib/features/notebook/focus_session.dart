import 'dart:async';
import 'dart:math' as math;
import 'package:uuid/uuid.dart';
import 'learning_store.dart';

/// Manual, online-only timer. Nothing is queued or persisted.
class FocusSession {
  FocusSession(
    this.send,
    this.sameAccount,
    this.deviceId, {
    int Function()? clock,
    int Function()? wallClock,
  }) : _clock = clock ?? (() => _watch.elapsedMilliseconds),
       _wallClock = wallClock ?? (() => DateTime.now().millisecondsSinceEpoch);
  static final _watch = Stopwatch()..start();
  final LearningSend send;
  final Future<bool> Function() sameAccount;
  final String deviceId;
  final int Function() _clock;
  final int Function() _wallClock;
  Map<String, dynamic>? session, reminder;
  bool foreground = true, active = false;
  int _generation = 0, _received = 0, _lastTick = 0;
  int _lastWallTick = 0;
  int _leaseSeconds = 0;
  Future<void>? _pending;
  final Set<String> _seen = {};
  String? prompt;
  bool get busy => _pending != null;
  String get status => session?['status'] as String? ?? 'none';
  bool get owner => session?['device_id'] == deviceId;
  int get confirmedSeconds =>
      (session?['work_elapsed_seconds'] as num?)?.toInt() ?? 0;
  int get remainingSeconds {
    final remaining =
        (session?['work_remaining_seconds'] as num?)?.toInt() ?? 0;
    final elapsed = active && status == 'working'
        ? math.min((_clock() - _received) ~/ 1000, _leaseSeconds)
        : 0;
    return math.max(0, remaining - elapsed);
  }

  int get breakSeconds {
    final until = DateTime.tryParse('${session?['break_until']}');
    final server = DateTime.tryParse('$_serverTime');
    if (until == null || server == null) return 0;
    return math.max(
      0,
      until.difference(server).inSeconds - (_clock() - _received) ~/ 1000,
    );
  }

  String? _serverTime;
  void invalidate() {
    _generation++;
    active = false;
    session = reminder = null;
    prompt = null;
    _seen.clear();
  }

  Future<bool> validateScope() async {
    try {
      if (await sameAccount()) return true;
      invalidate();
      return false;
    } catch (_) {
      invalidate();
      rethrow;
    }
  }

  Future<void> _exclusive(Future<void> Function() action) {
    if (busy) return Future.error(StateError('正在发送，请稍后再操作'));
    final future = action();
    _pending = future;
    return future.whenComplete(() {
      _pending = null;
    });
  }

  Future<void> _request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    final generation = _generation;
    final began = _clock();
    if (!await validateScope()) throw StateError('账号或环境已改变');
    final value = await send(path, method: method, body: body);
    if (!await validateScope() || generation != _generation) {
      throw StateError('会话已关闭或账号已改变');
    }
    session = value['session'] is Map
        ? Map<String, dynamic>.from(value['session'] as Map)
        : null;
    reminder = value['reminder'] is Map
        ? Map<String, dynamic>.from(value['reminder'] as Map)
        : null;
    _received = _clock();
    _lastTick = _received;
    _lastWallTick = _wallClock();
    _serverTime = value['server_time'] as String?;
    final lease = DateTime.tryParse('${session?['lease_until']}');
    final now = DateTime.tryParse('$_serverTime');
    _leaseSeconds = lease != null && now != null
        ? math.max(
            0,
            lease.difference(now).inSeconds - (_received - began) ~/ 1000,
          )
        : 0;
    if (!owner || status != 'working' || !foreground) active = false;
    prompt = null;
    final reminderId = reminder?['id'] as String?;
    if (foreground && reminderId != null && _seen.add(reminderId)) {
      prompt = '${reminder?['title'] ?? ''}\n${reminder?['reason'] ?? ''}';
      if (_seen.length > 64) _seen.remove(_seen.first);
    }
    if (status == 'ended' || session == null) {
      active = false;
      prompt = null;
    }
  }

  Future<void> reload() => _exclusive(() async {
    active = false;
    await _request('/learning/sessions/current');
  });
  Future<void> read(String id) => _exclusive(() async {
    active = false;
    await _request('/learning/sessions/${Uri.encodeComponent(id)}');
  });
  Future<void> start({
    required String goal,
    int work = 25,
    int rest = 5,
    bool reminders = false,
    String zone = 'Asia/Shanghai',
  }) => _exclusive(() async {
    final generation = _generation;
    if (!foreground) throw StateError('请返回前台后开始');
    if (goal.length > 200 ||
        work < 5 ||
        work > 120 ||
        rest < 1 ||
        rest > 30 ||
        zone.isEmpty ||
        zone == 'Local') {
      throw const FormatException('目标最多200字；学习5–120分钟，休息1–30分钟，IANA时区');
    }
    try {
      await _request(
        '/learning/sessions',
        method: 'POST',
        body: {
          'id': const Uuid().v4(),
          'device_id': deviceId,
          'goal': goal,
          'work_minutes': work,
          'break_minutes': rest,
          'reminders_enabled': reminders,
          'time_zone': zone,
        },
      );
    } catch (_) {
      active = false;
      if (generation == _generation) {
        try {
          await _request('/learning/sessions/current');
        } catch (_) {}
      }
      rethrow;
    }
    active = foreground && owner && status == 'working';
    _lastTick = _clock();
    _lastWallTick = _wallClock();
  });
  Future<void> command(
    String action, {
    int? minutes,
    String reason = 'manual',
    int? work,
    int? rest,
    bool? reminders,
    String? zone,
    String? goal,
  }) => _exclusive(
    () => _command(
      action,
      minutes: minutes,
      reason: reason,
      work: work,
      rest: rest,
      reminders: reminders,
      zone: zone,
      goal: goal,
    ),
  );
  Future<void> _command(
    String action, {
    int? minutes,
    String reason = 'manual',
    int? work,
    int? rest,
    bool? reminders,
    String? zone,
    String? goal,
  }) async {
    final current = session;
    final generation = _generation;
    if (current == null) throw StateError('请先在线读取会话');
    if (action == 'switch_task' &&
        (!owner ||
            goal == null ||
            goal.trim().isEmpty ||
            goal.runes.length > 200)) {
      throw StateError('仅当前控制设备可切换，目标须为1–200字');
    }
    if (!foreground && !(action == 'pause' && reason == 'background')) {
      throw StateError('请在前台明确操作');
    }
    final wasActive = active;
    active = false;
    prompt = null;
    try {
      await _request(
        '/learning/sessions/${current['id']}/commands',
        method: 'POST',
        body: {
          'request_id': const Uuid().v4(),
          'action': action,
          'device_id': deviceId,
          'expected_revision': current['revision'],
          if (action == 'pause') 'reason': reason,
          if (minutes != null) 'minutes': minutes,
          if (work != null) 'work_minutes': work,
          if (rest != null) 'break_minutes': rest,
          if (reminders != null) 'reminders_enabled': reminders,
          if (zone != null) 'time_zone': zone,
          if (goal != null) 'goal': goal.trim(),
        },
      );
      active =
          foreground &&
          owner &&
          status == 'working' &&
          (action == 'resume' ||
              wasActive && ['snooze', 'configure'].contains(action));
      _lastTick = _clock();
      _lastWallTick = _wallClock();
    } catch (_) {
      // Unknown outcome/conflict: refresh, never replay a new decision.
      if (generation == _generation) {
        try {
          await _request('/learning/sessions/current');
        } catch (_) {}
      }
      active = false;
      rethrow;
    }
  }

  Future<void> tick() async {
    if (busy || !foreground || !await validateScope()) return;
    final now = _clock();
    if (session != null &&
        status != 'ended' &&
        (now - _lastTick > 20000 ||
            (_wallClock() - _lastWallTick).abs() > 20000 ||
            active && now - _received >= _leaseSeconds * 1000)) {
      active = false;
      await reload();
      return;
    }
    _lastTick = now;
    _lastWallTick = _wallClock();
    if (active && now - _received >= 15000) {
      await _exclusive(() async {
        final generation = _generation;
        try {
          await _request(
            '/learning/sessions/${session!['id']}/heartbeat',
            method: 'POST',
            body: {
              'device_id': deviceId,
              'expected_revision': session!['revision'],
            },
          );
        } catch (_) {
          active = false;
          prompt = null;
          if (generation == _generation) {
            try {
              await _request('/learning/sessions/current');
            } catch (_) {}
          }
          rethrow;
        }
      });
    } else if (session != null &&
        status != 'ended' &&
        now - _received >= 15000) {
      await _exclusive(() => _request('/learning/sessions/current'));
    }
  }

  Future<void> background() async {
    foreground = false;
    active = false;
    prompt = null;
    final generation = _generation;
    try {
      await _pending;
    } catch (_) {}
    if (generation != _generation || !await validateScope()) return;
    if (owner && status == 'working') {
      try {
        await command('pause', reason: 'background');
      } catch (_) {}
    }
    prompt = null;
  }

  Future<void> foregrounded() async {
    foreground = true;
    active = false;
    try {
      await _pending;
    } catch (_) {}
    await reload();
  }

  Future<void> deleteData() => _exclusive(() async {
    active = false;
    prompt = null;
    await _request('/learning/sessions/data', method: 'DELETE', body: {});
    invalidate();
  });
}
