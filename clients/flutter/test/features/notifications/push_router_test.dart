import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/features/classes/assignment_pages.dart';
import 'package:math_mistakes/features/classes/class_home_page.dart';
import 'package:math_mistakes/features/notifications/push_router.dart';
import 'package:math_mistakes/features/practice/practice_answer_page.dart';

import '../test_doubles.dart';

void main() {
  group('parsePushTarget', () {
    test('学生作业推送（assigned/due_soon/nudge）路由到练习套卷', () {
      final target = parsePushTarget({
        'route': '/practice/sets/ps-1',
        'assignment_id': 'a1',
        'class_id': 'c1',
        'practice_set_id': 'ps-1',
        'due_at': '2026-11-01T00:00:00Z',
      });
      expect(target, isA<PracticeSetTarget>());
      final set = target! as PracticeSetTarget;
      expect(set.practiceSetId, 'ps-1');
      expect(set.assignmentId, 'a1');
      expect(set.classId, 'c1');
    });

    test('教师 due_summary 路由到作业详情', () {
      final target = parsePushTarget({
        'route': '/classes/c1/assignments/a1',
        'assignment_id': 'a1',
        'class_id': 'c1',
        'due_at': '2026-11-01T00:00:00Z',
        'finished': '3',
        'total': '10',
      });
      final assignment = target! as AssignmentTarget;
      expect(assignment.assignmentId, 'a1');
      expect(assignment.classId, 'c1');
    });

    test('route 缺失时用 practice_set_id 兜底；未知或畸形 route 被忽略', () {
      expect(
        (parsePushTarget({'practice_set_id': 'ps-9'})! as PracticeSetTarget)
            .practiceSetId,
        'ps-9',
      );
      expect(parsePushTarget({'route': '/unknown/x'}), isNull);
      expect(parsePushTarget({'route': '/practice/sets/'}), isNull);
      expect(parsePushTarget({'title': '提醒'}), isNull);
    });
  });

  Future<PushRouter> pump(WidgetTester tester, AppWidgetHarness harness) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final router = PushRouter(harness.repository);
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MathApp(
        repository: harness.repository,
        navigatorKey: router.navigatorKey,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  testWidgets('学生推送打开对应练习套卷', (tester) async {
    final harness = AppWidgetHarness();
    final router = await pump(tester, harness);

    await router.handle({'route': '/practice/sets/set-1', 'class_id': 'c1'});
    await tester.pumpAndSettle();

    expect(
      tester.widget<PracticeAnswerPage>(find.byType(PracticeAnswerPage)).setId,
      'set-1',
    );
  });

  testWidgets('套卷不存在时降级到班级页，无班级信息则停留首页', (tester) async {
    final harness = AppWidgetHarness();
    harness.api.getPracticeSetError = StateError('gone');
    final router = await pump(tester, harness);

    await router.handle({'route': '/practice/sets/missing'});
    await tester.pumpAndSettle();
    expect(find.byType(PracticeAnswerPage), findsNothing);
    expect(find.byType(ClassHomePage), findsNothing);

    await router.handle({'route': '/practice/sets/missing', 'class_id': 'c1'});
    await tester.pumpAndSettle();
    expect(find.byType(PracticeAnswerPage), findsNothing);
    expect(find.byType(ClassHomePage), findsOneWidget);
  });

  testWidgets('作业已撤回时学生推送降级到班级页', (tester) async {
    final harness = AppWidgetHarness();
    harness.api.myAssignments = const [Assignment(id: 'a1', withdrawn: true)];
    final router = await pump(tester, harness);

    await router.handle({
      'route': '/practice/sets/set-1',
      'assignment_id': 'a1',
      'class_id': 'c1',
    });
    await tester.pumpAndSettle();

    expect(find.byType(PracticeAnswerPage), findsNothing);
    expect(find.byType(ClassHomePage), findsOneWidget);
  });

  testWidgets('教师 due_summary 打开作业详情；未登录时暂存、登录后再打开', (tester) async {
    final harness = AppWidgetHarness(authenticated: false);
    harness.api.assignmentDetail = const Assignment(id: 'a1', title: '方程练习');
    final router = await pump(tester, harness);

    await router.handle({'route': '/classes/c1/assignments/a1'});
    await tester.pumpAndSettle();
    expect(find.byType(AssignmentDetailPage), findsNothing);

    harness.api.tokens = testTokens();
    await harness.repository.restoreSession();
    await tester.pumpAndSettle();

    expect(find.byType(AssignmentDetailPage), findsOneWidget);
  });
}
