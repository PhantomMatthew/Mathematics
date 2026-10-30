import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/notebook/learning_page.dart';
import 'package:math_mistakes/features/notebook/learning_store.dart';

void main() {
  late Directory directory;
  late LearningStore store;
  setUp(() async {
    directory = Directory('.learning-page-tests');
    await directory.create();
    store = await LearningStore.open('api|alice', directory: directory);
  });
  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });
  Future<void> tap(
    WidgetTester tester,
    String label,
    bool Function() done,
  ) async {
    final target = find.text(label);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(0);
    await tester.pump();
    await tester.scrollUntilVisible(
      target,
      350,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(target);
      for (var i = 0; i < 100 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(
      done(),
      isTrue,
      reason:
          'Pending: ${store.pending}; UI: ${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).where((t) => t?.contains("保留") == true).join(";")}',
    );
  }

  testWidgets(
    'restored coordination stays visibly unverified without replaying a grant',
    (tester) async {
      await tester.runAsync(
        () => store.saveDraft('learning:m1', {
          '_tab': 'works',
          'work_id': 'restored-work',
        }),
      );
      final methods = <String>[];
      Future<Map<String, dynamic>> send(
        String path, {
        required String method,
        Map<String, dynamic>? body,
      }) async {
        methods.add(method);
        return {
          'restored_coordination_audit': [
            {
              'source': 'backup_unverified',
              'verified': false,
              'snapshot': {
                'actor_authenticated': false,
                'restored_from_backup': true,
              },
            },
          ],
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          home: LearningPage(
            store: store,
            send: send,
            sameAccount: () async => true,
            mistakeId: 'm1',
          ),
        ),
      );
      await tap(tester, '打开作答与逐步反馈', () => methods.isNotEmpty);
      expect(find.textContaining('backup_unverified'), findsOneWidget);
      expect(methods, ['GET']);
      expect(store.pending, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'daily inbox reads real budget and learner responds to the exact proposal revision',
    (tester) async {
      await tester.runAsync(
        () => store.saveDraft('learning:m1', {
          '_tab': 'daily',
          'daily_date': '2026-10-29',
          'daily_zone': 'Asia/Shanghai',
          'daily_minutes': '20',
        }),
      );
      Map<String, dynamic>? response;
      String dailyPath = '';
      Future<Map<String, dynamic>> send(
        String path, {
        required String method,
        Map<String, dynamic>? body,
      }) async {
        if (path.startsWith('/learning/daily')) {
          dailyPath = path;
          return {
            'budget_minutes': 20,
            'scheduled_minutes': 8,
            'tasks': [
              {
                'id': 'one',
                'kind': 'self_check',
                'resource_id': 'check',
                'title': '分数迁移检查',
                'reason': '延迟已到期',
                'estimated_minutes': 8,
                'evidence_basis': 'objective_self_check',
              },
            ],
            'overflow': [],
            'uncertainties': ['时间不等于掌握度'],
          };
        }
        if (path == '/learning/plan-proposals') {
          return {
            'items': [
              {
                'id': 'proposal',
                'state': 'pending',
                'settings': {'name': '建议计划', 'minutes_per_day': 20},
                'updated_at': '2026-10-29T01:00:00Z',
              },
            ],
          };
        }
        response = body;
        return {'id': 'proposal', 'decision': 'accept'};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: LearningPage(
            store: store,
            send: send,
            sameAccount: () async => true,
            mistakeId: 'm1',
          ),
        ),
      );
      await tap(tester, '读取今日收件箱', () => dailyPath.isNotEmpty);
      expect(Uri.parse(dailyPath).queryParameters['minutes'], '20');
      expect(
        Uri.parse(dailyPath).queryParameters['time_zone'],
        'Asia/Shanghai',
      );
      expect(find.textContaining('分数迁移检查'), findsOneWidget);
      await tap(
        tester,
        '查看家长计划提议',
        () => find.textContaining('建议计划').evaluate().isNotEmpty,
      );
      await tap(
        tester,
        '接受此版本',
        () => response != null && store.pending.isEmpty,
      );
      expect(response, {
        'decision': 'accept',
        'base_updated_at': '2026-10-29T01:00:00Z',
      });
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'teacher sharing selects known membership requires fresh consent and never queues a grant',
    (tester) async {
      await tester.runAsync(
        () => store.saveDraft('learning:m1', {
          '_tab': 'sharing',
          'share_work': 'work-one',
          'share_confirm': 'true',
        }),
      );
      final posts = <Map<String, dynamic>>[];
      var teachersLoaded = false;
      Future<Map<String, dynamic>> send(
        String path, {
        required String method,
        Map<String, dynamic>? body,
      }) async {
        if (path == '/classes') {
          return {
            'items': [
              {'id': 'class-one', 'name': '真实班级', 'archived': false},
            ],
          };
        }
        if (path.contains('/members')) {
          teachersLoaded = true;
          return {
            'items': [
              {'user_id': 'teacher-one', 'nickname': '真实教师', 'role': 'teacher'},
            ],
          };
        }
        if (method == 'POST') {
          posts.add(body!);
          return {'id': body['id'], 'work_id': 'work-one'};
        }
        return {'items': []};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: LearningPage(
            store: store,
            send: send,
            sameAccount: () async => true,
            mistakeId: 'm1',
          ),
        ),
      );
      await tap(tester, '明确共享此作答', () => true);
      expect(posts, isEmpty);
      await tap(
        tester,
        '从我的真实班级选择',
        () => find.text('选择班级 真实班级').evaluate().isNotEmpty,
      );
      await tap(tester, '选择班级 真实班级', () => teachersLoaded);
      await tap(tester, '选择班级教师 真实教师', () => true);
      await tap(tester, '我主动同意仅共享此作答给所选班级教师', () => true);
      await tap(tester, '明确共享此作答', () => posts.length == 1);
      expect(posts.single['teacher_id'], 'teacher-one');
      expect(posts.single['class_id'], 'class-one');
      expect(posts.single['work_id'], 'work-one');
      expect(store.pending, isEmpty);
      expect(
        (store.drafts['learning:m1']!['fields'] as Map).containsKey(
          'share_confirm',
        ),
        isFalse,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'content drafts submit current revision and hide unconfigured reviewer actions',
    (tester) async {
      await tester.runAsync(
        () => store.saveDraft('learning:m1', {
          '_tab': 'content',
          'content_kp_id': '1',
          'content_title': '分数说明',
          'content_explanation': '解释',
          'content_worked_example': '例题',
          'content_practice_prompt': '练习',
          'content_practice_answer': '参考',
          'content_source_title': '原创',
          'content_license': 'original',
        }),
      );
      final posts = <Map<String, dynamic>>[];
      Future<Map<String, dynamic>> send(
        String path, {
        required String method,
        Map<String, dynamic>? body,
      }) async {
        posts.add(body!);
        return {
          'id': 'content-one',
          'revision': posts.length,
          'author_id': 'alice',
          'status': posts.length == 1 ? 'draft' : 'submitted',
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          home: LearningPage(
            store: store,
            send: send,
            sameAccount: () async => true,
            mistakeId: 'm1',
          ),
        ),
      );
      await tap(
        tester,
        '保存草稿（保留版本冲突）',
        () => posts.length == 1 && store.pending.isEmpty,
      );
      expect(posts.single['license'], 'original');
      expect(posts.single['kp_id'], 1);
      await tap(
        tester,
        '提交审核',
        () => posts.length == 2 && store.pending.isEmpty,
      );
      expect(posts.last, {'base_revision': 1});
      expect(find.text('审核通过（不可自审）'), findsNothing);
      expect(find.text('发布（不可发布自己的内容）'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'full paper retains correct and omitted questions and updates acknowledged version',
    (tester) async {
      await tester.runAsync(
        () => store.saveDraft('learning:m1', {
          '_count': '2',
          '_tab': 'papers',
          'paper_name': '期中卷',
          'paper_subject_id': '1',
          'paper_occurred_on': '2026-10-29',
          'paper_source_title': '学校',
          'paper_materials': '共享材料',
          'q0_stem': '1+1',
          'q0_max': '2',
          'q0_earned': '2',
          'q0_answer': '2',
          'q1_stem': '2+2',
          'q1_max': '2',
          'q1_omitted': 'true',
        }),
      );
      final requests = <Map<String, dynamic>>[];
      final methods = <String>[];
      Future<Map<String, dynamic>> send(
        String p, {
        required String method,
        Map<String, dynamic>? body,
      }) async {
        requests.add(body!);
        methods.add(method);
        return {...body, 'updated_at': 'version-${requests.length}'};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: LearningPage(
            store: store,
            send: send,
            sameAccount: () async => true,
            mistakeId: 'm1',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(
        tester,
        '保存整卷（可离线待发送）',
        () => requests.length == 1 && store.pending.isEmpty,
      );
      expect(requests.single['materials'], '共享材料');
      final questions = requests.single['questions'] as List;
      expect(questions, hasLength(2));
      expect(questions[0]['earned_score'], 2);
      expect(questions[1]['omitted'], true);
      expect(questions[1]['earned_score'], isNull);
      expect(questions[0].containsKey('mistake_id'), false);
      await tap(
        tester,
        '更新整卷（版本冲突不覆盖）',
        () => requests.length == 2 && store.pending.isEmpty,
      );
      expect(methods, ['POST', 'PUT']);
      expect(requests.last['id'], requests.first['id']);
      expect(requests.last['base_updated_at'], 'version-1');
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'nested remediation practice answer stays hidden until explicit open',
    (tester) async {
      await tester.runAsync(
        () => store.saveDraft('learning:m1', {
          '_tab': 'materials',
          'mistake_id': 'm1',
          'material_practice_answer': 'HIDDEN_SECRET',
        }),
      );
      Future<Map<String, dynamic>> send(
        String p, {
        required String method,
        Map<String, dynamic>? body,
      }) async => {
        'knowledge_points': [
          {
            'name': '分数',
            'summary': '实际说明',
            'reviewed_lessons_status': 'available',
            'reviewed_lessons': [
              {
                'id': 'published',
                'title': '已发布课程',
                'explanation': '公开解释',
                'worked_example': '例题',
                'practice_prompt': '试一试',
                'practice_answer': 'PUBLISHED_HIDDEN',
                'source_title': '许可来源',
                'license': 'cc_by',
                'revision': 3,
              },
            ],
            'materials': [
              {
                'id': 'lesson',
                'title': '个人练习',
                'practice_answer': 'HIDDEN_SECRET',
              },
            ],
          },
        ],
      };
      await tester.pumpWidget(
        MaterialApp(
          home: LearningPage(
            store: store,
            send: send,
            sameAccount: () async => true,
            mistakeId: 'm1',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(
        tester,
        '读取补救路径与已确认知识点',
        () => find.textContaining('实际说明').evaluate().isNotEmpty,
      );
      expect(find.textContaining('HIDDEN_SECRET'), findsNothing);
      expect(find.textContaining('PUBLISHED_HIDDEN'), findsNothing);
      expect(find.textContaining('许可来源'), findsOneWidget);
      await tap(
        tester,
        '显示 / 编辑短练习答案',
        () => find
            .byWidgetPredicate(
              (w) => w is EditableText && w.controller.text == 'HIDDEN_SECRET',
            )
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is EditableText && w.controller.text == 'HIDDEN_SECRET',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'failed guessed work keeps immutable steps while a newer draft survives retry',
    (tester) async {
      await tester.runAsync(
        () => store.saveDraft('learning:m1', {
          '_tab': 'works',
          'mistake_id': 'm1',
          'work_answer': 'old',
          'work_status': 'guessed',
          'work_steps': '\nsecond step',
          'work_images': 'alice/part/first.png',
          'work_confidence': '30',
          'work_duration': '12',
        }),
      );
      final attempts = <Map<String, dynamic>>[];
      Future<Map<String, dynamic>> send(
        String p, {
        required String method,
        Map<String, dynamic>? body,
      }) async {
        attempts.add(body!);
        if (attempts.length == 1) throw StateError('offline');
        return {...body, 'created_at': 'now'};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: LearningPage(
            store: store,
            send: send,
            sameAccount: () async => true,
            mistakeId: 'm1',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(
        tester,
        '追加本次作答历史',
        () =>
            store.pending.isNotEmpty &&
            store.pending.first['state'] == 'failed',
      );
      final mutation = store.pending.single['id'];
      final field = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '本次最终作答',
      );
      await tester.scrollUntilVisible(
        field,
        -300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.runAsync(() => tester.enterText(field, 'new draft'));
      await tap(
        tester,
        '重试待发送（冲突需丢弃旧请求、读取后手动合并）',
        () => attempts.length == 2 && store.pending.isEmpty,
      );
      expect(attempts[1]['id'], attempts[0]['id']);
      expect(attempts[1]['answer'], 'old');
      expect(attempts[1]['status'], 'guessed');
      expect((attempts[1]['steps'] as List), hasLength(2));
      expect((attempts[1]['steps'] as List)[0]['images'], [
        'alice/part/first.png',
      ]);
      expect((attempts[1]['steps'] as List)[0]['text'], '');
      expect(store.drafts['learning:m1']['fields']['work_answer'], 'new draft');
      expect(mutation, isNotEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
