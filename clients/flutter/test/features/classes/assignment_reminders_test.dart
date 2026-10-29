import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/features/classes/assignment_pages.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

import '../test_doubles.dart';

Future<AppWidgetHarness> _pump(
  WidgetTester tester,
  Widget home, {
  Assignment? detail,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(600, 1400);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final harness = AppWidgetHarness();
  harness.api.assignmentDetail = detail;
  final controller = AppController(harness.repository);
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    AppScope(
      repository: harness.repository,
      controller: controller,
      imageCaptureService: FakeImageCaptureService(),
      exportLinkOpener: (_) async => false,
      child: MaterialApp(home: Scaffold(body: home)),
    ),
  );
  await tester.pumpAndSettle();
  return harness;
}

Assignment _detail({DateTime? due, List<int> offsets = const [24]}) =>
    Assignment(
      id: 'a1',
      title: '方程练习',
      dueAt: due,
      reminderOffsetsHours: offsets,
      progress: const AssignmentProgress(total: 3),
    );

Future<void> _openEdit(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('editReminderButton')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('创建作业：未设截止时提醒偏移禁用且不上传；设置截止后默认 24 小时', (tester) async {
    final harness = await _pump(
      tester,
      const CreateAssignmentDialog(
        schoolClass: SchoolClass(id: 'c1'),
        initialKpId: 11,
        initialKpName: '方程',
      ),
    );
    expect(find.byKey(const ValueKey('reminderDisabledHint')), findsOneWidget);
    final preset = tester.widget<ActionChip>(
      find.byKey(const ValueKey('reminderPreset_6')),
    );
    expect(preset.onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('assignmentSubmitButton')));
    await tester.pumpAndSettle();
    expect(harness.api.createdAssignment!['offsets'], isNull);
  });

  testWidgets('创建作业：设置截止后可增删偏移，最多 3 个且 1..168', (tester) async {
    final harness = await _pump(
      tester,
      const CreateAssignmentDialog(
        schoolClass: SchoolClass(id: 'c1'),
        initialKpId: 11,
        initialKpName: '方程',
      ),
    );
    await tester.tap(find.byKey(const ValueKey('assignmentDueButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('选择截止时间'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.textContaining('截止：'), findsOneWidget);
    expect(find.byKey(const ValueKey('reminderChip_24')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('reminderCustomField')),
      '169',
    );
    await tester.tap(find.byKey(const ValueKey('reminderCustomAdd')));
    await tester.pumpAndSettle();
    expect(find.text('请输入 1–168 的整数小时'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reminderPreset_6')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reminderPreset_48')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reminderPreset_72')), findsOneWidget);
    expect(
      tester
          .widget<ActionChip>(find.byKey(const ValueKey('reminderPreset_72')))
          .onPressed,
      isNull,
    );

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('reminderChip_24')),
        matching: find.byIcon(Icons.clear),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('assignmentSubmitButton')));
    await tester.pumpAndSettle();
    expect(harness.api.createdAssignment!['offsets'], [6, 48]);
    expect(harness.api.createdAssignment!['dueAt'], isNotNull);
  });

  testWidgets('编辑截止与提醒：修改偏移并 PATCH；清除截止时同时清空提醒', (tester) async {
    final due = DateTime.now().add(const Duration(days: 3));
    final harness = await _pump(
      tester,
      const AssignmentDetailPage(assignmentId: 'a1'),
      detail: _detail(due: due),
    );
    expect(find.textContaining('提醒：截止前 1 天'), findsOneWidget);

    await _openEdit(tester);
    await tester.tap(find.byKey(const ValueKey('reminderPreset_6')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('editReminderSave')));
    await tester.pumpAndSettle();
    expect(harness.api.updateCalls.single.offsets, [6, 24]);
    expect(harness.api.updateCalls.single.setDueAt, isFalse);

    await _openEdit(tester);
    await tester.tap(find.byKey(const ValueKey('editDueClear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reminderDisabledHint')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('editReminderSave')));
    await tester.pumpAndSettle();
    final cleared = harness.api.updateCalls.last;
    expect(cleared.setDueAt, isTrue);
    expect(cleared.dueAt, isNull);
    expect(cleared.offsets, isEmpty);
  });

  testWidgets('编辑截止与提醒：已撤回 409 显示文案，不关闭对话框', (tester) async {
    final harness = await _pump(
      tester,
      const AssignmentDetailPage(assignmentId: 'a1'),
      detail: _detail(due: DateTime.now().add(const Duration(days: 3))),
    );
    harness.api.updateError = const ApiHttpException(
      409,
      'ASSIGNMENT_WITHDRAWN',
      '',
    );
    await _openEdit(tester);
    await tester.tap(find.byKey(const ValueKey('editReminderSave')));
    await tester.pumpAndSettle();
    expect(find.text('该作业已撤回，无法再进行此操作'), findsOneWidget);
  });

  testWidgets('一键催交：需确认；0 人提示无未完成学生；429 显示小时数', (tester) async {
    final harness = await _pump(
      tester,
      const AssignmentDetailPage(assignmentId: 'a1'),
      detail: _detail(),
    );
    await tester.tap(find.byKey(const ValueKey('nudgeButton')));
    await tester.pumpAndSettle();
    expect(harness.api.nudgeCalls, 0);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(harness.api.nudgeCalls, 0);

    Future<void> nudge() async {
      await tester.tap(find.byKey(const ValueKey('nudgeButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirmNudgeButton')));
      await tester.pumpAndSettle();
    }

    await nudge();
    expect(find.text('已提醒 3 位学生'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    harness.api.nudgeResult = 0;
    await nudge();
    expect(find.text('没有未完成的学生'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    harness.api.nudgeError = const ApiHttpException(
      429,
      'NUDGE_TOO_SOON',
      '',
      retryAfterS: 5 * 3600 + 60,
    );
    await nudge();
    expect(find.text('6小时后可再次催交'), findsOneWidget);
  });

  test('催交错误文案：过期/归档/限流', () {
    expect(
      friendlyErrorMessage(
        const ApiHttpException(409, 'ASSIGNMENT_EXPIRED', ''),
      ),
      contains('过期超过 7 天'),
    );
    expect(
      friendlyErrorMessage(const ApiHttpException(409, 'CLASS_ARCHIVED', '')),
      contains('已归档'),
    );
    expect(nudgeTooSoonMessage(1800), '30分钟后可再次催交');
    expect(nudgeTooSoonMessage(null), '催交过于频繁，请稍后再试');
  });

  test('Assignment 解析 reminder_offsets_hours', () {
    final parsed = Assignment.fromJson({
      'id': 'a',
      'reminder_offsets_hours': [24, 2],
    });
    expect(parsed.reminderOffsetsHours, [24, 2]);
    expect(Assignment.fromJson({'id': 'a'}).reminderOffsetsHours, isEmpty);
    expect(const KnowledgePoint(id: 1).id, 1);
  });
}
