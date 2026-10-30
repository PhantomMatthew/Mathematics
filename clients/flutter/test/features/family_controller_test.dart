import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/family/family_controller.dart';
import 'package:math_mistakes/features/family/family_workspace.dart';
import 'package:math_mistakes/features/family/family_coordination.dart';
import 'package:math_mistakes/features/family/family_safety_page.dart';
import 'package:math_mistakes/features/notebook/learning_store.dart';

Map<String, dynamic> child(String id, List<String> scopes) => {
  'child_id': id,
  'nickname': id,
  'granted_scopes': scopes,
};

void main() {
  late Directory directory;
  setUp(() async {
    directory = Directory('.family-controller-tests');
    await directory.create();
  });
  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });
  LearningStore storage() =>
      LearningStore(File('${directory.path}/family.json'), 'family|env|p');
  testWidgets(
    'operator request-information omits references while other case mutations retain them',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const id = '11111111-1111-4111-8111-111111111111';
      var revision = 7;
      Map<String, dynamic> current() => {
        'id': id,
        'status': 'accepted',
        'revision': revision,
      };
      final posts = <Map<String, dynamic>>[];
      final model = FamilyController(
        scope: 'env|p',
        currentScope: () => 'env|p',
        send: (path, {method = 'GET', body}) async {
          if (path == '/family/cases/capabilities') {
            return {'human_review_ready': true, 'is_operator': true};
          }
          if (method == 'POST') {
            posts.add({'path': path, ...body!});
            revision++;
            return current();
          }
          if (path.contains('?limit=')) {
            return {
              'items': [current()],
            };
          }
          return current();
        },
      );
      await tester.pumpWidget(
        MaterialApp(home: FamilySafetyPage(model: model)),
      );
      Future<void> tap(String label, {bool settle = true}) async {
        final target = find.text(label);
        await tester.scrollUntilVisible(
          target,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(target);
        if (settle) {
          await tester.pumpAndSettle();
        } else {
          await tester.pump(const Duration(milliseconds: 300));
        }
      }

      Future<void> fill(String label, String value) async {
        final target = find.widgetWithText(TextField, label);
        await tester.scrollUntilVisible(
          target,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.enterText(target, value);
        await tester.pump();
      }

      void expectPost(
        String root,
        String suffix,
        int expectedRevision, {
        String? reference,
        String? decision,
      }) {
        final post = Map<String, dynamic>.from(posts.last);
        expect(
          post.remove('request_id'),
          matches(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'),
        );
        expect(post, {
          'path': '$root/$id/$suffix',
          'expected_revision': expectedRevision,
          'reason': 'Please clarify',
          if (reference != null) 'external_reference': reference,
          if (decision != null) 'decision': decision,
        });
      }

      await tap('读取实际人工处理能力');
      await tap('实际配置操作员工作队列');
      await tap('刷新实际操作员队列');
      await tap('$id · accepted · 版本 7');
      await fill('本次事实说明（1–2000字；不含证件或秘密）', 'Please clarify');
      for (final reference in ['', 'case.123']) {
        await fill('可选外部参考编号（不含URL/原始文档，最多200字符）', reference);
        final expectedRevision = revision;
        await tap('操作员要求补充信息');
        expectPost(
          '/family/operator/cases',
          'request-information',
          expectedRevision,
        );
      }
      await tap('操作员决定：维持限制', settle: false);
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expectPost(
        '/family/operator/cases',
        'decision',
        9,
        reference: 'case.123',
        decision: 'uphold_restriction',
      );
      await tap('实际配置操作员工作队列');
      await tap('读取本人争议案件');
      await tap('$id · accepted · 版本 10');
      await tap('明确补充事实');
      expectPost('/family/cases', 'information', 10, reference: 'case.123');
      await tap('明确申诉（一次）', settle: false);
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expectPost('/family/cases', 'appeals', 11, reference: 'case.123');
      expect(posts, hasLength(5));
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
  );
  testWidgets(
    'self password change is obscured online only and clears on close and success',
    (tester) async {
      final local = storage();
      await tester.runAsync(
        () => local.saveDraft('existing', {'title': 'retained'}),
      );
      var fail = true;
      final calls = <Map<String, dynamic>>[];
      final model = FamilyController(
        scope: 'env|p',
        currentScope: () => 'env|p',
        storage: local,
        send: (path, {method = 'GET', body}) async {
          expect(path, '/family/credentials/change');
          expect(method, 'POST');
          calls.add(Map<String, dynamic>.from(body!));
          if (fail) throw StateError('offline');
          return {'status': 'changed'};
        },
      );
      model.select(child('not-the-password-target', []));
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => FamilyCredentialChangeDialog(model: model),
                ),
                child: const Text('打开本人密码修改'),
              ),
            ),
          ),
        ),
      );
      Future<void> open() async {
        await tester.tap(find.text('打开本人密码修改'));
        await tester.pumpAndSettle();
      }

      Future<void> fill(String newPassword) async {
        final controls = tester
            .widgetList<TextField>(find.byType(TextField))
            .toList();
        expect(controls.every((field) => field.obscureText), isTrue);
        await tester.enterText(
          find.byType(TextField).at(0),
          'current-private-password',
        );
        await tester.enterText(find.byType(TextField).at(1), newPassword);
        await tester.enterText(find.byType(TextField).at(2), newPassword);
        await tester.pump();
      }

      await open();
      await fill('short');
      await tester.tap(find.text('在线修改我的密码'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await fill('next-private-password');
      await tester.tap(find.text('在线修改我的密码'));
      await tester.pumpAndSettle();
      expect(calls.single, {
        'current_password': 'current-private-password',
        'new_password': 'next-private-password',
      });
      expect(local.pending, isEmpty);
      expect(model.pending, isEmpty);
      expect(model.drafts, isEmpty);
      final disk = await tester.runAsync(
        () => File('${directory.path}/family.json').readAsString(),
      );
      expect(disk, isNot(contains('private-password')));
      await tester.tap(find.text('取消（清除输入）'));
      await tester.pumpAndSettle();
      await open();
      expect(
        tester
            .widgetList<TextField>(find.byType(TextField))
            .every((field) => field.controller!.text.isEmpty),
        isTrue,
      );
      fail = false;
      await fill('next-private-password');
      final controls = tester
          .widgetList<TextField>(find.byType(TextField))
          .map((field) => field.controller!)
          .toList();
      await tester.tap(find.text('在线修改我的密码'));
      await tester.pumpAndSettle();
      expect(calls, hasLength(2));
      expect(controls.every((control) => control.text.isEmpty), isTrue);
      expect(find.textContaining('请到设置退出并用新密码重新登录'), findsOneWidget);
      expect(local.pending, isEmpty);
      expect(model.pending, isEmpty);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      model.dispose();
    },
  );
  test(
    'family drafts restore from disk without permission outbox or secret persistence',
    () async {
      var identity = 'api|parent';
      final posts = <Map<String, dynamic>>[];
      var fail = true;
      Future<Map<String, dynamic>> send(
        String path, {
        String method = 'GET',
        Map<String, dynamic>? body,
      }) async {
        if (method == 'POST') {
          posts.add(Map<String, dynamic>.from(body!));
          if (fail) throw StateError('offline');
        }
        return {};
      }

      Future<FamilyController> open(String scope) async {
        final model = FamilyController(
          scope: scope,
          currentScope: () => identity,
          send: send,
          storage: await LearningStore.open(
            'family|$scope',
            directory: directory,
          ),
        );
        await model.restore();
        return model;
      }

      final first = await open(identity);
      first.select(child('a', []));
      await first.saveField('capture:a:stem', 'unsent text');
      await first.saveField('plan:a:name', 'exam preparation');
      await first.saveField('code', 'do-not-save');
      await first.saveField('password', 'do-not-save');
      final mutable = {
        'content': {'stem_text': 'immutable'},
        'subject_id': 1,
      };
      await first.run(
        () => first.stableWrite(
          'capture',
          '/family/children/a/mistakes',
          mutable,
        ),
      );
      (mutable['content'] as Map)['stem_text'] = 'changed outside controller';
      final reopened = await open(identity);
      expect(reopened.drafts['capture:a:stem'], 'unsent text');
      expect(reopened.drafts['plan:a:name'], 'exam preparation');
      expect(reopened.drafts.keys, isNot(contains('code')));
      expect(reopened.storage!.pending, isEmpty);
      reopened.select(child('b', []));
      expect(reopened.locked('capture'), isFalse);
      expect(reopened.pending.keys, contains('capture:a'));
      expect((await open('other-api|parent')).drafts, isEmpty);
      expect((await open('api|another')).drafts, isEmpty);
      reopened.select(child('a', []));
      identity = 'api|another';
      await reopened.run(
        () => reopened.stableWrite('capture', '/family/children/a/mistakes', {
          'subject_id': 2,
        }),
      );
      expect(posts, hasLength(1));
      identity = 'api|parent';
      fail = false;
      await reopened.run(
        () => reopened.stableWrite('capture', '/family/children/a/mistakes', {
          'subject_id': 2,
        }),
      );
      expect(posts.last, posts.first);
      expect((posts.last['content'] as Map)['stem_text'], 'immutable');
      expect((await open(identity)).pending, isEmpty);
      await reopened.purgeDrafts();
      expect((await open(identity)).drafts, isEmpty);
    },
  );
  test(
    'family history follows cursor pages rather than silently truncating',
    () async {
      final model = FamilyController(
        storage: storage(),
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
        storage: storage(),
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
        storage: storage(),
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
        storage: storage(),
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
        storage: storage(),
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
          storage: storage(),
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
        storage: storage(),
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
        storage: storage(),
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
        storage: storage(),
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
