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
    await tester.runAsync(() async {
      await tester.tap(target);
      for (var i = 0; i < 100 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(done(), isTrue);
  }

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
