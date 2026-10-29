import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/notification_preferences.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/features/settings/notification_preferences_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';

import '../test_doubles.dart';

Future<AppWidgetHarness> _pump(
  WidgetTester tester, {
  NotificationPreferences? prefs,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(600, 1400);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final harness = AppWidgetHarness();
  if (prefs != null) harness.api.preferences = prefs;
  final controller = AppController(harness.repository);
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    AppScope(
      repository: harness.repository,
      controller: controller,
      imageCaptureService: FakeImageCaptureService(),
      exportLinkOpener: (_) async => false,
      child: MaterialApp(
        home: NotificationPreferencesPage(
          timeZoneProvider: () => 'Asia/Shanghai',
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return harness;
}

Future<void> _tapSave(WidgetTester tester) async {
  final save = find.byKey(const ValueKey('prefsSaveButton'));
  await tester.ensureVisible(save);
  await tester.tap(save);
  await tester.pumpAndSettle();
}

void main() {
  test('NotificationPreferences 解析与整体替换请求体', () {
    final parsed = NotificationPreferences.fromJson({
      'categories': {'review': true, 'assignment': false, 'system': true},
      'quiet_hours': {
        'start': '22:00',
        'end': '07:00',
        'timezone': 'Asia/Shanghai',
      },
      'updated_at': '2026-10-16T12:00:00Z',
    });
    expect(parsed.assignment, isFalse);
    expect(parsed.quietHours!.crossesMidnight, isTrue);
    expect(parsed.toRequestJson(), {
      'categories': {'review': true, 'assignment': false, 'system': true},
      'quiet_hours': {
        'start': '22:00',
        'end': '07:00',
        'timezone': 'Asia/Shanghai',
      },
    });
    final none = NotificationPreferences.fromJson({'categories': {}});
    expect(none.review && none.assignment && none.system, isTrue);
    expect(none.toRequestJson()['quiet_hours'], isNull);
  });

  testWidgets('展示三类开关与说明，保存时整体 PUT 且无免打扰为 null', (tester) async {
    final harness = await _pump(tester);
    expect(find.text('复习提醒'), findsOneWidget);
    expect(find.text('作业通知'), findsOneWidget);
    expect(find.text('系统通知'), findsOneWidget);
    expect(find.textContaining('系统通知会被丢弃'), findsOneWidget);
    expect(find.textContaining('延后到免打扰结束后发送'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('prefSystemSwitch')));
    await tester.pumpAndSettle();
    await _tapSave(tester);

    final sent = harness.api.putPreferences.single;
    expect(sent.system, isFalse);
    expect(sent.review && sent.assignment, isTrue);
    expect(sent.quietHours, isNull);
    expect(find.text('通知设置已保存'), findsOneWidget);
  });

  testWidgets('开启免打扰：默认 22:00–07:00 与设备时区，提示跨午夜，保存带 quiet_hours', (
    tester,
  ) async {
    final harness = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('quietHoursSwitch')));
    await tester.pumpAndSettle();

    expect(find.text('开始 22:00'), findsOneWidget);
    expect(find.text('结束 07:00'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('quietCrossMidnightHint')),
      findsOneWidget,
    );
    expect(find.text('Asia/Shanghai'), findsOneWidget);

    await _tapSave(tester);
    expect(
      harness.api.putPreferences.single.quietHours,
      const QuietHours(start: '22:00', end: '07:00', timezone: 'Asia/Shanghai'),
    );
  });

  testWidgets('已有免打扰可关闭：PUT 时 quiet_hours 为 null；起止相同被拦截', (tester) async {
    final harness = await _pump(
      tester,
      prefs: const NotificationPreferences(
        quietHours: QuietHours(
          start: '08:00',
          end: '08:00',
          timezone: 'Asia/Shanghai',
        ),
      ),
    );
    await _tapSave(tester);
    expect(find.text('免打扰的开始和结束时间不能相同'), findsOneWidget);
    expect(harness.api.putPreferences, isEmpty);

    await tester.tap(find.byKey(const ValueKey('quietHoursSwitch')));
    await tester.pumpAndSettle();
    await _tapSave(tester);
    expect(harness.api.putPreferences.single.quietHours, isNull);
  });

  testWidgets('选择起止时间并显示后端 400 错误文案', (tester) async {
    final harness = await _pump(
      tester,
      prefs: const NotificationPreferences(
        quietHours: QuietHours(
          start: '22:00',
          end: '07:00',
          timezone: 'Mars/Base',
        ),
      ),
    );
    harness.api.putPreferencesError = const ApiHttpException(
      400,
      'INVALID_TIMEZONE',
      '',
    );
    await _tapSave(tester);
    expect(find.textContaining('时区无效'), findsOneWidget);
  });

  testWidgets('加载失败可重试', (tester) async {
    tester.view.physicalSize = const Size(600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final harness = AppWidgetHarness();
    harness.api.preferencesError = const ApiHttpException(500, 'X', '服务异常');
    final controller = AppController(harness.repository);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: harness.repository,
        controller: controller,
        imageCaptureService: FakeImageCaptureService(),
        exportLinkOpener: (_) async => false,
        child: const MaterialApp(home: NotificationPreferencesPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('服务异常'), findsOneWidget);
    harness.api.preferencesError = null;
    await tester.tap(find.byKey(const ValueKey('prefsRetryButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('prefReviewSwitch')), findsOneWidget);
  });
}
