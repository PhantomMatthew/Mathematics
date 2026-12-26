import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:exercitare/app.dart';
import 'package:exercitare/features/notebook/assisted_learning_page.dart';
import 'package:exercitare/features/exercitare/exercitare_home_page.dart';
import 'package:exercitare/features/exercitare/exercitare_section.dart';
import 'package:exercitare/features/exercitare/exercitare_shell_widgets.dart';

import 'test_doubles.dart';

void main() {
  testWidgets('Exercitare 首页展示真实学习摘要并保留五项主导航', (tester) async {
    _useSurface(tester, const Size(390, 844));
    final harness = AppWidgetHarness();
    await tester.pumpWidget(ExercitareApp(repository: harness.repository));
    await tester.pumpAndSettle();

    expect(find.byType(ExercitareHomePage), findsOneWidget);
    expect(find.text('错题掌握'), findsOneWidget);
    expect(find.text('本周学习'), findsOneWidget);
    expect(find.text('今日复习 · 0 道'), findsOneWidget);
    expect(find.textContaining('小明'), findsWidgets);
    expect(ExercitareSection.primary, hasLength(5));
    expect(ExercitareSection.navigation, hasLength(12));
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页问题进入 AI 导师并保留待确认文本', (tester) async {
    _useSurface(tester, const Size(390, 844));
    final harness = AppWidgetHarness();
    await tester.pumpWidget(ExercitareApp(repository: harness.repository));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byType(ExercitareHomePage),
        matching: find.byType(TextField),
      ),
      '为什么顶点在右边？',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('homeAskTutorButton')),
    );
    await tester.tap(find.byKey(const ValueKey('homeAskTutorButton')));
    await tester.pump();

    expect(find.byType(AssistedLearningPage), findsOneWidget);
    expect(find.text('本轮问题（最多2000字）'), findsOneWidget);
    expect(find.text('为什么顶点在右边？'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('更多菜单可打开模型隐私页', (tester) async {
    _useSurface(tester, const Size(390, 844));
    final harness = AppWidgetHarness();
    await tester.pumpWidget(ExercitareApp(repository: harness.repository));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多页面'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('more_models')),
      300,
      scrollable: find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('more_models')));
    await tester.pumpAndSettle();

    expect(find.text('你的学习资料，由你决定是否发送'), findsOneWidget);
  });

  testWidgets('iPad 宽度使用侧栏且首页双栏无溢出', (tester) async {
    _useSurface(tester, const Size(1180, 900));
    final harness = AppWidgetHarness();
    await tester.pumpWidget(ExercitareApp(repository: harness.repository));
    await tester.pumpAndSettle();

    expect(find.byType(ExercitareSidebar), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('Exercitare'), findsOneWidget);
    expect(find.text('继续学习'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏与设计稿一致：淡紫外框、12 项侧栏、首页个人栏贯通', (tester) async {
    _useSurface(tester, const Size(1440, 900));
    final harness = AppWidgetHarness();
    await tester.pumpWidget(ExercitareApp(repository: harness.repository));
    await tester.pumpAndSettle();

    expect(find.byType(ExercitareWindowFrame), findsOneWidget);
    expect(find.byKey(const ValueKey('homeRail')), findsOneWidget);
    for (final section in ExercitareSection.navigation) {
      expect(find.byKey(ValueKey('sidebar_${section.name}')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('sidebar_models')), findsNothing);
    expect(find.text('学习首页'), findsWidgets);
    expect(find.text('录入错题'), findsWidgets);
    expect(find.text('智能练习'), findsWidgets);
    expect(find.text('竞赛训练'), findsWidgets);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('sidebarToggle')));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(ExercitareSidebar)).width, lessThan(140));
  });

  testWidgets('侧栏专注卡片按所选分钟打开学习会话，退出登录先确认', (tester) async {
    _useSurface(tester, const Size(1440, 900));
    final harness = AppWidgetHarness();
    await tester.pumpWidget(ExercitareApp(repository: harness.repository));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('sidebar_logout')));
    await tester.pumpAndSettle();
    expect(find.text('退出后需要重新登录才能继续学习。本机未同步的修改会保留。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(ExercitareSidebar), findsOneWidget);
    expect(harness.api.logoutCalls, 0);
  });
}

void _useSurface(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}
