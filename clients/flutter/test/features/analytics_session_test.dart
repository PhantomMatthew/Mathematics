import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/notebook/analytics_page.dart';
import 'package:math_mistakes/features/notebook/analytics_session.dart';
import 'package:math_mistakes/features/notebook/material_events.dart';
import 'package:math_mistakes/data/api/api_models.dart';

void main() {
  group('material event consent and queue', () {
    late Map<String, dynamic> preferences;
    late List<Map<String, dynamic>> batches;
    late List<Map<String, dynamic>> updates;
    late bool owner, offline;
    late MaterialEvents events;
    late AnalyticsSession analytics;
    setUp(() {
      preferences = {
        'enabled': true,
        'revision': 7,
        'semantic_events_enabled': false,
        'events_policy_version': '',
      };
      batches = [];
      updates = [];
      owner = true;
      offline = false;
      Future<Map<String, dynamic>> send(
        String path, {
        required String method,
        Map<String, dynamic>? body,
      }) async {
        if (path == '/learning/analytics/preferences') {
          if (method == 'PUT') {
            updates.add(Map<String, dynamic>.from(body!));
            final enabled = body['enabled'] == true;
            final policy = enabled
                ? body['events_policy_version'] ??
                      preferences['events_policy_version']
                : '';
            preferences = {
              ...preferences,
              'enabled': enabled,
              'revision': (preferences['revision'] as int) + 1,
              'semantic_events_enabled':
                  enabled && policy == 'material-open-v1',
              'events_policy_version': policy,
            };
          }
          return Map<String, dynamic>.from(preferences);
        }
        if (path == '/learning/analytics/data') {
          preferences = {
            ...preferences,
            'enabled': false,
            'semantic_events_enabled': false,
            'events_policy_version': '',
          };
          return {};
        }
        if (path == '/learning/reports/subscription') {
          if (method == 'PUT') {
            expect(body!.containsKey('events_policy_version'), isFalse);
          }
          return {'revision': 3};
        }
        batches.add(Map<String, dynamic>.from(body!));
        if (offline) throw StateError('offline');
        return {
          'accepted': (body['events'] as List).length,
          'duplicates': 0,
          'dropped': 0,
          'consent_revision': body['consent_revision'],
          'server_time': DateTime.now().toUtc().toIso8601String(),
        };
      }

      events = MaterialEvents(send, () async => owner, 'persisted-jwt-device');
      analytics = AnalyticsSession(
        send,
        () async => owner,
        materialEvents: events,
      );
    });
    Future<void> consent() async {
      await analytics.readPreferences();
      await analytics.setEnabled(true, eventsPolicy: 'material-open-v1');
    }

    test(
      'legacy analytics never collects; separate acceptance binds revision and JWT device',
      () async {
        await events.opened('legacy-material');
        expect(batches, isEmpty);
        await consent();
        expect(updates.single, {
          'enabled': true,
          'expected_revision': 7,
          'events_policy_version': 'material-open-v1',
        });
        await events.opened('actual-material');
        expect(batches.single['device_id'], 'persisted-jwt-device');
        expect(batches.single['consent_revision'], 8);
        expect(
          (batches.single['events'] as List).single,
          containsPair('source_id', 'actual-material'),
        );
        await analytics.readSubscription();
        await analytics.subscribe(false, false, 'Asia/Shanghai');
        expect(updates.length, 1);
      },
    );
    test(
      'transient retry preserves IDs and bounds pending queue to newest 100 in batches of 20',
      () async {
        await consent();
        offline = true;
        for (var i = 0; i < 105; i++) {
          await events.opened('material-$i');
        }
        final ids = <String, String>{};
        for (final batch in batches) {
          for (final event
              in (batch['events'] as List).cast<Map<String, dynamic>>()) {
            final source = event['source_id'] as String;
            if (ids.containsKey(source)) expect(event['id'], ids[source]);
            ids[source] = event['id'] as String;
          }
        }
        offline = false;
        await events.flush();
        final sent = (batches.last['events'] as List)
            .cast<Map<String, dynamic>>();
        expect(
          sent.map((event) => event['source_id']),
          List.generate(20, (i) => 'material-${i + 5}'),
        );
        expect(
          sent.map((event) => event['id']),
          sent.map((event) => ids[event['source_id']]),
        );
        expect(sent.map((event) => event['id']).toSet(), hasLength(20));
      },
    );
    test(
      'purpose withdrawal, global off, and deletion discard pending instead of relabeling on re-enable',
      () async {
        await consent();
        offline = true;
        await events.opened('before-withdrawal');
        await analytics.setEnabled(true, eventsPolicy: '');
        final withdrawn = batches.length;
        await events.flush();
        expect(batches.length, withdrawn);
        await analytics.setEnabled(true, eventsPolicy: 'material-open-v1');
        await events.opened('before-off');
        await analytics.setEnabled(false);
        await analytics.setEnabled(true);
        expect(preferences['semantic_events_enabled'], false);
        final stopped = batches.length;
        await events.opened('legacy-reenabled');
        expect(batches.length, stopped);
        await analytics.setEnabled(true, eventsPolicy: 'material-open-v1');
        await events.opened('before-delete');
        await analytics.deleteData();
        final deleted = batches.length;
        await events.flush();
        expect(batches.length, deleted);
        offline = false;
        await consent();
        await events.opened('new-consent-only');
        expect(
          (batches.last['events'] as List).map((event) => event['source_id']),
          ['new-consent-only'],
        );
        expect(batches.last['consent_revision'], preferences['revision']);
      },
    );
    test(
      'account loss drops pending and ignores a late preferences response',
      () async {
        await consent();
        offline = true;
        await events.opened('old-account-material');
        owner = false;
        await events.flush();
        owner = true;
        offline = false;
        final count = batches.length;
        await events.flush();
        expect(batches.length, count);
        final reply = Completer<Map<String, dynamic>>();
        final entered = Completer<void>();
        final scoped = MaterialEvents(
          (path, {required method, body}) async {
            if (path.endsWith('/preferences')) {
              entered.complete();
              return reply.future;
            }
            batches.add(body!);
            return {'consent_revision': 8};
          },
          () async => owner,
          'persisted-jwt-device',
        );
        final opening = scoped.opened('late-old-account');
        await entered.future;
        owner = false;
        reply.complete({...preferences});
        await opening;
        owner = true;
        await scoped.flush();
        expect(batches.length, count);
      },
    );
    test('409 stale consent permanently drops that queued revision', () async {
      var attempts = 0;
      final stale = MaterialEvents(
        (path, {required method, body}) async {
          if (path.endsWith('/preferences')) {
            return {
              'enabled': true,
              'semantic_events_enabled': true,
              'events_policy_version': 'material-open-v1',
              'revision': 12,
            };
          }
          attempts++;
          throw const ApiHttpException(409, 'STALE_CONSENT', 'refresh');
        },
        () async => true,
        'persisted-jwt-device',
      );
      await stale.opened('material');
      await stale.flush();
      expect(attempts, 1);
    });
  });
  late List<(String, String, Map<String, dynamic>?)> calls;
  late bool fail, account;
  late AnalyticsSession session;
  setUp(() {
    calls = [];
    fail = false;
    account = true;
    session = AnalyticsSession((path, {required method, body}) async {
      calls.add((path, method, body));
      if (fail) throw StateError('409 / offline');
      if (path == '/learning/analytics/preferences') {
        return {
          'enabled': body?['enabled'] ?? false,
          'revision': 4,
          'policy_version': 'in-app-v1',
          'retention_days': 90,
        };
      }
      if (path == '/learning/reports/subscription') {
        return {
          'weekly': false,
          'monthly': false,
          'time_zone': 'Asia/Shanghai',
          'revision': 8,
        };
      }
      if (path.startsWith('/learning/reports?')) {
        return {
          'items': [
            {'id': 'report-1', 'period': 'weekly'},
          ],
          'next_cursor': 'page-2',
        };
      }
      return {'enabled': true, 'status': 'ready', 'window_days': 30};
    }, () async => account);
  });
  Future<void> enable() async {
    await session.readPreferences();
    await session.setEnabled(true);
  }

  test(
    'default off requires explicit opt-in with revision; failed update invalidates',
    () async {
      expect(session.enabled, false);
      await session.readPreferences();
      expect(calls.map((e) => e.$2), ['GET']);
      await expectLater(session.analyze(30), throwsStateError);
      await session.setEnabled(true);
      expect(calls.last.$1, '/learning/analytics/preferences');
      expect(calls.last.$2, 'PUT');
      expect(calls.last.$3, {'enabled': true, 'expected_revision': 4});
      await session.analyze(30);
      fail = true;
      await expectLater(session.setEnabled(false), throwsStateError);
      expect(session.enabled, false);
      expect(session.result, null);
      await expectLater(session.setEnabled(true), throwsStateError);
    },
  );
  test(
    'disable and delete only target derived endpoints and clear reports',
    () async {
      await enable();
      await session.analyze(7);
      await session.listReports();
      await session.setEnabled(false);
      expect(session.reports, isEmpty);
      expect(session.result, null);
      await session.deleteData();
      expect(calls.last.$1, '/learning/analytics/data');
      expect(calls.last.$2, 'DELETE');
      expect(calls.last.$3, isEmpty);
      expect(
        calls.any(
          (e) =>
              e.$1.startsWith('/mistakes') ||
              e.$1.startsWith('/learning/daily'),
        ),
        false,
      );
    },
  );
  test('feedback manual retry has stable UUID and frozen body', () async {
    await enable();
    fail = true;
    await expectLater(
      session.feedback('r1', 'correct', '协助证据'),
      throwsStateError,
    );
    final first = calls.last.$3;
    fail = false;
    await session.feedback('r1', 'correct', '协助证据');
    expect(calls.last.$1, '/learning/analytics/recommendations/feedback');
    expect(calls.last.$3, first);
    expect(first!['id'], matches(RegExp(r'^[0-9a-f-]{36}$')));
  });
  test(
    'subscription exact body; pagination uses returned cursor and source actions',
    () async {
      await enable();
      await session.readSubscription();
      await session.subscribe(true, false, 'Europe/London');
      expect(calls.last.$3, {
        'weekly': true,
        'monthly': false,
        'time_zone': 'Europe/London',
        'expected_revision': 8,
      });
      await session.listReports();
      await session.listReports(next: true);
      expect(calls.last.$1, '/learning/reports?limit=20&cursor=page-2');
      expect(session.reports.length, 2);
      expect(analyticsSourcePath('work', 'w1'), '/learning/works/w1');
      expect(analyticsSourcePath('check', 'c1'), '/learning/checks/c1');
      expect(
        analyticsSourcePath('remediation', 'm1'),
        '/mistakes/m1/remediation',
      );
      expect(() => analyticsSourcePath('https://evil', 'm1'), throwsStateError);
    },
  );
  test('account change drops previously rendered results', () async {
    await enable();
    await session.analyze(30);
    account = false;
    await expectLater(session.readPreferences(), throwsStateError);
    expect(session.result, null);
    expect(session.preferences, null);
  });
  testWidgets('opening UI reads only preferences; no forced opt-in', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AnalyticsPage(session: session, openSource: (_, _) async {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls.length, 1);
    expect(calls.single.$2, 'GET');
    expect(find.text('本人明确开启分析'), findsOneWidget);
    await tester.tap(find.text('本人明确开启分析'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(calls.length, 1);
    await tester.pumpWidget(const SizedBox());
  });
  test(
    'late response after invalidation cannot restore derived output',
    () async {
      final pending = Completer<Map<String, dynamic>>();
      final s = AnalyticsSession((path, {required method, body}) async {
        if (path.contains('?days')) return pending.future;
        return {'enabled': true, 'revision': 1};
      }, () async => true);
      await s.readPreferences();
      final reading = s.analyze(30);
      await Future<void>.delayed(Duration.zero);
      s.invalidate();
      pending.complete({'enabled': true, 'status': 'ready'});
      await expectLater(reading, throwsStateError);
      expect(s.result, null);
    },
  );
  testWidgets(
    'evidence limits and real recommendation navigation are visible',
    (tester) async {
      final sources = <String>[];
      final s = AnalyticsSession((path, {required method, body}) async {
        if (!path.contains('?days')) return {'enabled': true, 'revision': 2};
        return {
          'enabled': true,
          'status': 'ready',
          'window_days': 30,
          'uncertainties': ['缺少独立再测'],
          'evidence': [
            {
              'id': 'e1',
              'kind': 'work',
              'source_kind': 'work',
              'source_id': 'w1',
              'evidence_basis': 'self_report',
            },
          ],
          'recommendations': [
            {
              'id': 'r1',
              'title': '独立再测',
              'reason': '协助后尚未独立复测',
              'evidence_ids': ['e1'],
              'uncertainties': ['不认证掌握'],
              'status': 'active',
              'action': {'kind': 'check', 'id': 'c1'},
            },
          ],
        };
      }, () async => true);
      await tester.pumpWidget(
        MaterialApp(
          home: AnalyticsPage(
            session: s,
            openSource: (kind, id) async {
              sources.add(analyticsSourcePath(kind, id));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('在线读取已有记录分析'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('在线读取已有记录分析'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('执行建议（打开原学习功能）'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('不认证掌握'), findsOneWidget);
      await Scrollable.ensureVisible(
        tester.element(find.text('执行建议（打开原学习功能）')),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('执行建议（打开原学习功能）'));
      await tester.pumpAndSettle();
      expect(sources, ['/learning/checks/c1']);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
