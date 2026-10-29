import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/family/family_controller.dart';
import 'package:math_mistakes/features/family/family_workspace.dart';

Map<String, dynamic> child(String id, List<String> scopes) => {
  'child_id': id,
  'nickname': id,
  'granted_scopes': scopes,
};

void main() {
  test(
    'family history follows cursor pages rather than silently truncating',
    () async {
      final model = FamilyController(
        scope: 'env|p',
        currentScope: () => 'env|p',
        send: (path, {method = 'GET', body}) async => path.contains('cursor=')
            ? {
                'items': [
                  {'id': 'second'},
                ],
                'next_cursor': '',
              }
            : {
                'items': [
                  {'id': 'first'},
                ],
                'next_cursor': 'next-page',
              },
      );
      expect(
        familyItems(
          await model.collection('/family/audit'),
        ).map((e) => e['id']),
        ['first', 'second'],
      );
    },
  );
  test(
    'assisted source copy sends only own question reference and labels provenance',
    () async {
      Map<String, dynamic>? sent;
      final model = FamilyController(
        scope: 'env|p',
        currentScope: () => 'env|p',
        send: (path, {method = 'GET', body}) async {
          sent = body;
          return {'source': 'PARENT_ASSISTED', 'independent': false};
        },
      );
      model.profile = {'enabled': true};
      model.select(child('a', ['assist_capture']));
      await model.capture({'source_mistake_id': 'own-question'});
      expect(sent!.keys.toSet(), {'id', 'source_mistake_id'});
      expect(model.notice, contains('PARENT_ASSISTED'));
      expect(model.acknowledged['capture:a'], 1);
      expect(model.pending, isEmpty);
    },
  );
  test(
    'invalid plan and capture do not freeze an unsendable request',
    () async {
      var calls = 0;
      final model = FamilyController(
        scope: 'env|p',
        currentScope: () => 'env|p',
        send: (path, {method = 'GET', body}) async {
          calls++;
          return {};
        },
      );
      model.profile = {'enabled': true};
      model.select(child('a', ['manage_plans', 'assist_capture']));
      await model.plan({'name': '', 'exam_date': 'bad', 'minutes_per_day': 0});
      await model.capture({
        'subject_id': 0,
        'content': {'stem_text': ''},
      });
      expect(calls, 0);
      expect(model.pending, isEmpty);
    },
  );
  test(
    'recipient does not need parent enrollment; preview and active consent required',
    () async {
      final calls = <String>[];
      final model = FamilyController(
        scope: 'env|learner',
        currentScope: () => 'env|learner',
        send: (path, {method = 'GET', body}) async {
          calls.add('$method $path');
          if (path == '/family/profile') return {'enabled': false};
          if (path.endsWith('/preview')) {
            return {
              'parent_name': '家长',
              'requested_scopes': ['read_summary'],
            };
          }
          return {'items': []};
        },
      );
      await model.load();
      expect(calls.any((c) => c.contains('/children')), isFalse);
      await model.createChild('孩子', 3, true);
      expect(await model.createInvitation({'read_summary'}, 'parent'), isNull);
      expect(calls.any((c) => c.startsWith('POST')), isFalse);
      await model.accept({'read_summary'}, true);
      expect(calls.any((c) => c.endsWith('/accept')), isFalse);
      await model.previewCode('secret');
      await model.accept({'manage_plans'}, true);
      await model.accept({'read_summary'}, false);
      expect(calls.any((c) => c.endsWith('/accept')), isFalse);
      await model.accept({'read_summary'}, true);
      expect(
        calls.indexOf('POST /family/invitations/preview'),
        lessThan(calls.indexOf('POST /family/invitations/accept')),
      );
      expect(model.preview, isEmpty);
      expect(model.pending, isEmpty);
    },
  );
  test(
    'parent enable requires explicit declaration and preserves truthful verification',
    () async {
      final bodies = <Map<String, dynamic>?>[];
      final model = FamilyController(
        scope: 'env|p',
        currentScope: () => 'env|p',
        send: (path, {method = 'GET', body}) async {
          if (method == 'PUT') bodies.add(body);
          return {'enabled': false, 'items': []};
        },
      );
      await model.enable('家长', false);
      expect(bodies, isEmpty);
      await model.enable('家长', true);
      expect(bodies.single, {
        'display_name': '家长',
        'guardian_declaration': true,
      });
    },
  );
  for (final kind in ['child', 'capture', 'plan']) {
    test(
      '$kind failure retains frozen payload and UUID until acknowledged',
      () async {
        final posts = <Map<String, dynamic>>[];
        var fail = true;
        final model = FamilyController(
          scope: 'env|p',
          currentScope: () => 'env|p',
          send: (path, {method = 'GET', body}) async {
            if (method == 'POST') {
              posts.add(Map.from(body!));
              if (fail) throw StateError('offline');
            }
            return {'items': []};
          },
        );
        model.select(child('a', familyScopes.keys.toList()));
        Future<void> write(String value) => model.run(
          () => model.stableWrite(kind, '/family/children/a/$kind', {
            'name': value,
          }),
        );
        await write('original');
        expect(model.locked(kind), isTrue);
        expect(posts.single['id'], matches(RegExp(r'^[0-9a-f-]{36}$')));
        fail = false;
        await write('changed input cannot change uncertain request');
        expect(posts[1], posts[0]);
        expect(model.locked(kind), isFalse);
        fail = true;
        await write('second uncertain request');
        final abandonedId = posts.last['id'];
        model.abandon(model.key(kind));
        fail = false;
        await write('explicitly changed content after abandonment');
        expect(posts.last['id'], isNot(abandonedId));
        expect(
          posts.last['name'],
          'explicitly changed content after abandonment',
        );
      },
    );
  }
  test(
    'child switch clears visible data and ignores late summary response',
    () async {
      final reply = Completer<Map<String, dynamic>>();
      final model = FamilyController(
        scope: 'env|p',
        currentScope: () => 'env|p',
        send: (path, {method = 'GET', body}) => reply.future,
      );
      model.profile = {'enabled': true};
      model.select(child('a', ['read_summary']));
      final loading = model.loadSummary();
      model.select(child('b', []));
      reply.complete({
        'overview': {'total_mistakes': 99},
      });
      await loading;
      expect(model.childId, 'b');
      expect(model.summary, isEmpty);
      expect(model.can('read_summary'), isFalse);
    },
  );
  test(
    'logout ignores late response; denied assistance never sends HTTP',
    () async {
      var identity = 'env|p';
      final reply = Completer<Map<String, dynamic>>();
      var count = 0;
      final model = FamilyController(
        scope: identity,
        currentScope: () => identity,
        send: (path, {method = 'GET', body}) {
          count++;
          return reply.future;
        },
      );
      model.profile = {'enabled': true};
      model.select(child('a', []));
      await model.capture({'source_mistake_id': 'own'});
      expect(count, 0);
      model.select(child('a', ['read_summary']));
      final loading = model.loadSummary();
      identity = 'other-env|p';
      reply.complete({
        'overview': {'total_mistakes': 99},
      });
      await loading;
      expect(model.summary, isEmpty);
    },
  );
  testWidgets(
    'workspace exposes recipient path and no delegated mastery controls',
    (tester) async {
      final model = FamilyController(
        scope: 'env|learner',
        currentScope: () => 'env|learner',
        send: (path, {method = 'GET', body}) async => {
          'enabled': false,
          'items': [],
        },
      );
      await tester.pumpWidget(
        MaterialApp(home: FamilyWorkspace(controller: model)),
      );
      await tester.pumpAndSettle();
      expect(find.text('家庭与家长'), findsOneWidget);
      expect(find.text('预览邀请'), findsOneWidget);
      expect(find.text('接受所选共享'), findsNothing);
      expect(find.text('标记完成'), findsNothing);
      expect(find.text('设为已掌握'), findsNothing);
      expect(model.pending.values.toString(), isNot(contains('code')));
    },
  );
}
