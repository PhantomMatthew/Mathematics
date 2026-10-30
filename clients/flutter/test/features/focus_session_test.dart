import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/notebook/focus_page.dart';
import 'package:math_mistakes/features/notebook/focus_session.dart';

const device = '11111111-1111-4111-8111-111111111111';
const sessionId = '22222222-2222-4222-8222-222222222222';

class Server {
  int now = 0, revision = 1;
  bool account = true, conflict = false;
  String status = 'working', owner = device;
  Map<String, dynamic>? reminder;
  final calls = <(String, String, Map<String, dynamic>?)>[];
  Completer<void>? entered, release;
  late final timer = FocusSession(
    send,
    () async => account,
    device,
    clock: () => now,
  );
  Future<Map<String, dynamic>> send(
    String path, {
    required String method,
    Map<String, dynamic>? body,
  }) async {
    calls.add((path, method, body));
    if (path.endsWith('/heartbeat') && release != null) {
      entered?.complete();
      await release!.future;
    }
    if (conflict && method == 'POST') throw StateError('409 revision');
    if (method == 'POST') {
      revision++;
      if (path == '/learning/sessions') status = 'working';
      status = switch (body?['action']) {
        'pause' => 'paused',
        'resume' => 'working',
        'end' => 'ended',
        'start_break' => 'resting',
        'skip_break' => 'paused',
        _ => status,
      };
      if (body?['action'] == 'resume') owner = device;
    }
    return {
      'session': method == 'DELETE'
          ? null
          : {
              'id': sessionId,
              'device_id': owner,
              'revision': revision,
              'status': status,
              'goal': '数学练习',
              'work_minutes': 25,
              'break_minutes': 5,
              'reminders_enabled': true,
              'time_zone': 'Asia/Shanghai',
              'work_elapsed_seconds': 15,
              'work_remaining_seconds': 120,
              'lease_until': '2026-10-30T00:00:45Z',
              'break_until': '2026-10-30T00:05:00Z',
            },
      'reminder': reminder,
      'server_time': '2026-10-30T00:00:00Z',
      'owner_only': true,
      'future_extra': true,
    };
  }
}

void main() {
  test(
    'exact current/create/device/revision/command paths, independent of analytics',
    () async {
      final f = Server(), s = Server().timer;
      await s.reload();
      await f.timer.reload();
      expect(f.calls.single, ('/learning/sessions/current', 'GET', null));
      await f.timer.start(goal: '练习');
      final create = f.calls.last;
      expect(create.$1, '/learning/sessions');
      expect(create.$3!.keys.toSet(), {
        'id',
        'device_id',
        'goal',
        'work_minutes',
        'break_minutes',
        'reminders_enabled',
        'time_zone',
      });
      expect(create.$3!['id'], matches(RegExp(r'^[0-9a-f-]{36}$')));
      expect(create.$3!['device_id'], device);
      expect(create.$3!['reminders_enabled'], false);
      expect(create.$3!['work_minutes'], 25);
      await f.timer.command(
        'configure',
        work: 30,
        rest: 6,
        reminders: false,
        zone: 'Europe/London',
      );
      expect(f.calls.last.$1, '/learning/sessions/$sessionId/commands');
      expect(f.calls.last.$3!['expected_revision'], 2);
      expect(f.calls.last.$3!['request_id'], isNot(sessionId));
      expect(f.calls.last.$3!['device_id'], device);
      expect(f.calls.last.$3!['time_zone'], 'Europe/London');
      expect(f.calls.every((c) => c.$1.startsWith('/learning/sessions')), true);
    },
  );
  test(
    'foreground heartbeat every 15 seconds; background pause and no automatic resume',
    () async {
      final f = Server(), s = Server();
      await f.timer.start(goal: '');
      f.now = 15000;
      await f.timer.tick();
      expect(f.calls.last.$1, '/learning/sessions/$sessionId/heartbeat');
      expect(f.calls.last.$3, {'device_id': device, 'expected_revision': 2});
      await f.timer.background();
      expect(f.calls.last.$3!['reason'], 'background');
      expect(f.timer.active, false);
      await f.timer.foregrounded();
      f.now += 15000;
      await f.timer.tick();
      expect(f.calls.last.$2, 'GET');
      expect(f.timer.active, false);
      // A restart reads even a still-working lease without starting heartbeats.
      await s.timer.reload();
      s.now = 15000;
      await s.timer.tick();
      expect(s.calls.where((c) => c.$1.endsWith('/heartbeat')), isEmpty);
      await s.timer.command('configure', work: 30);
      expect(s.timer.active, false);
      await s.timer.command('resume');
      expect(s.timer.active, true);
    },
  );
  test(
    'background serializes behind an in-flight heartbeat and does not resurrect work',
    () async {
      final f = Server();
      await f.timer.start(goal: '');
      f.entered = Completer<void>();
      f.release = Completer<void>();
      f.now = 15000;
      final pulse = f.timer.tick();
      await f.entered!.future;
      final background = f.timer.background();
      expect(f.timer.active, false);
      f.release!.complete();
      await pulse;
      await background;
      expect(f.calls.last.$3!['action'], 'pause');
      expect(f.calls.last.$3!['expected_revision'], 3);
      expect(f.timer.active, false);
    },
  );
  test(
    'deduplicates due IDs, honors null; break completion never resumes',
    () async {
      final f = Server();
      f.reminder = {
        'id': 'due-1',
        'kind': 'break_due',
        'title': '该休息了',
        'reason': '到达本次目标',
      };
      await f.timer.start(goal: '');
      expect(f.timer.prompt, contains('该休息了'));
      f.now = 15000;
      await f.timer.tick();
      expect(f.timer.prompt, null);
      f.reminder = null;
      await f.timer.command('start_break');
      expect(f.timer.active, false);
      expect(f.timer.breakSeconds, 300);
      f.status = 'paused';
      f.reminder = {
        'id': 'ready-1',
        'kind': 'resume_ready',
        'title': '休息结束',
        'reason': '可主动继续',
      };
      f.now += 15000;
      await f.timer.tick();
      expect(f.timer.prompt, contains('休息结束'));
      expect(f.timer.active, false);
    },
  );
  test(
    'lease and sleep bound countdown and never fabricate confirmed time',
    () async {
      final f = Server();
      await f.timer.start(goal: '');
      f.now = 90000;
      expect(f.timer.remainingSeconds, 75);
      expect(f.timer.confirmedSeconds, 15);
      await f.timer.tick();
      expect(f.timer.active, false);
      expect(f.calls.last.$2, 'GET');
      expect(f.calls.where((c) => c.$1.endsWith('heartbeat')), isEmpty);
    },
  );
  test(
    'conflicts refresh without replay, takeover must be explicit, clear own data',
    () async {
      final f = Server();
      await f.timer.start(goal: '');
      f.conflict = true;
      await expectLater(f.timer.command('pause'), throwsStateError);
      expect(f.calls.last.$1, '/learning/sessions/current');
      expect(f.calls.where((c) => c.$3?['action'] == 'pause').length, 1);
      expect(f.timer.active, false);
      f.conflict = false;
      f.owner = 'other';
      await f.timer.reload();
      f.now = 15000;
      await f.timer.tick();
      expect(f.timer.owner, false);
      expect(f.calls.last.$2, 'GET');
      await f.timer.command('resume');
      expect(f.timer.owner, true);
      await f.timer.deleteData();
      expect(f.calls.last.$1, '/learning/sessions/data');
      expect(f.calls.last.$2, 'DELETE');
      expect(f.calls.last.$3, isEmpty);
      expect(f.timer.session, null);
      expect(f.timer.prompt, null);
    },
  );
  test(
    'account changes and invalidated late responses clear all timers and prompts',
    () async {
      final f = Server();
      await f.timer.start(goal: '');
      f.account = false;
      f.now = 15000;
      await f.timer.tick();
      expect(f.timer.session, null);
      expect(f.timer.active, false);
      late FocusSession s;
      s = FocusSession(
        (_, {required method, body}) async {
          s.invalidate();
          return {
            'session': {'status': 'working', 'device_id': device},
            'reminder': null,
          };
        },
        () async => true,
        device,
      );
      await expectLater(s.reload(), throwsStateError);
      expect(s.session, null);
      var guardFailure = false;
      final guarded = FocusSession(f.send, () async {
        if (guardFailure) throw StateError('scope unavailable');
        return true;
      }, device);
      await guarded.start(goal: '');
      guardFailure = true;
      await expectLater(guarded.tick(), throwsStateError);
      expect(guarded.active, false);
      expect(guarded.session, null);
    },
  );
  testWidgets(
    'goal/durations/start controls and active pause/rest/snooze/end/settings visible',
    (tester) async {
      final f = Server();
      await tester.pumpWidget(MaterialApp(home: FocusPage(session: f.timer)));
      await tester.pump();
      expect(find.text('本次目标'), findsOneWidget);
      expect(find.text('学习分钟（5–120）'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('继续学习（休息中可提前继续）'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('继续学习（休息中可提前继续）'));
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('暂停学习'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('暂停学习'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('现在休息'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('现在休息'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('明确保存本次设置'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('稍后5分钟提醒'), findsOneWidget);
      expect(find.text('结束本次会话'), findsOneWidget);
      f.status = 'resting';
      await f.timer.reload();
      await tester.pump(const Duration(seconds: 1));
      await tester.scrollUntilVisible(
        find.text('跳过本次休息（仍需明确继续）'),
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('跳过本次休息（仍需明确继续）'), findsOneWidget);
      f.status = 'ended';
      await f.timer.reload();
      await tester.pump(const Duration(seconds: 1));
      await tester.scrollUntilVisible(
        find.text('明确开始学习'),
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('明确开始学习'), findsOneWidget);
      await tester.tap(find.text('明确开始学习'));
      await tester.pump();
      expect(f.calls.last.$1, '/learning/sessions');
      expect(f.calls.last.$3!['reminders_enabled'], false);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
  test(
    'failed background pause and heartbeat conflict stop counting without replay',
    () async {
      final f = Server();
      await f.timer.start(goal: '');
      f.conflict = true;
      await f.timer.background();
      expect(f.timer.active, false);
      await expectLater(f.timer.command('resume'), throwsStateError);
      await f.timer.foregrounded();
      f.now = 15000;
      await f.timer.tick();
      expect(f.calls.where((c) => c.$1.endsWith('/heartbeat')), isEmpty);
      f.conflict = false;
      await f.timer.command('resume');
      f.conflict = true;
      f.now += 15000;
      await expectLater(f.timer.tick(), throwsStateError);
      expect(f.timer.active, false);
      expect(f.calls.last.$1, '/learning/sessions/current');
      expect(f.calls.where((c) => c.$1.endsWith('/heartbeat')).length, 1);
    },
  );
  test(
    'sleep or wall-clock jump requires reload even when monotonic clock stopped',
    () async {
      var mono = 0, wall = 0;
      final f = Server();
      final s = FocusSession(
        f.send,
        () async => true,
        device,
        clock: () => mono,
        wallClock: () => wall,
      );
      await s.start(goal: '');
      mono = 1000;
      wall = 90000;
      await s.tick();
      expect(s.active, false);
      expect(f.calls.last.$2, 'GET');
      await s.read(sessionId);
      expect(f.calls.last.$1, '/learning/sessions/$sessionId');
    },
  );
  testWidgets(
    'app-managed session survives timer controls disposal and internal navigation',
    (tester) async {
      final f = Server();
      await f.timer.start(goal: '');
      await tester.pumpWidget(
        MaterialApp(home: FocusPage(session: f.timer, managed: true)),
      );
      await tester.pump();
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('练习页面'))),
      );
      await tester.pump();
      expect(f.timer.active, true);
      expect(f.calls.where((c) => c.$3?['reason'] == 'background'), isEmpty);
      f.now = 15000;
      await f.timer.tick();
      expect(f.calls.last.$1, '/learning/sessions/$sessionId/heartbeat');
    },
  );
}
