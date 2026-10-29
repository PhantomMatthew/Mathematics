import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/stats.dart';
import 'package:math_mistakes/core/models/sync.dart';

import '../test_doubles.dart';

void main() {
  testWidgets('统计界面展示薄弱知识点和趋势，并支持筛选', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final harness = AppWidgetHarness();
    harness.api.statsOverview = const StatsOverview(
      totalMistakes: 12,
      masteredCount: 6,
      masteryRate: 0.5,
      streakDays: 4,
      weekNewCount: 3,
      weekReviewCount: 8,
    );
    harness.api.statsWeaknessItems = const [
      WeaknessItem(
        kp: KnowledgePoint(id: 9, name: '一元二次方程'),
        mistakeCount: 4,
        unmasteredCount: 3,
        totalLapses: 2,
        weaknessScore: 0.75,
      ),
    ];
    harness.api.statsTrendPoints = const [
      TrendPoint(date: '2026-10-20', newMistakes: 3, reviewed: 5),
      TrendPoint(date: '2026-10-21', newMistakes: 2, reviewed: 4, mastered: 1),
    ];
    await harness.store.applyChanges(SyncScopes.catalog, [
      PullChange(
        syncSeq: 1,
        entityType: 'subject',
        entityId: '1',
        op: SyncOps.upsert,
        payload: const Subject(id: 1, name: '数学').toJson(),
      ),
    ], 1);
    await tester.pumpWidget(MathApp(repository: harness.repository));
    await tester.pumpAndSettle();

    await tester.tap(find.text('统计'));
    await tester.pumpAndSettle();

    expect(find.text('统计与薄弱分析'), findsOneWidget);
    expect(find.text('一元二次方程'), findsOneWidget);
    expect(find.text('薄弱度 0.75 · 错题 4 · 未掌握 3 · 遗忘 2'), findsOneWidget);
    expect(find.byKey(const ValueKey('trendChart')), findsOneWidget);
    expect(harness.api.lastStatsSubjectId, 0);
    expect(harness.api.lastStatsRange, StatsRange.week);

    await tester.tap(find.byKey(const ValueKey('statsRangeFilter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('近 30 天').last);
    await tester.pumpAndSettle();

    expect(harness.api.lastStatsRange, StatsRange.month);
  });

  testWidgets('统计请求失败后可重试', (tester) async {
    final harness = AppWidgetHarness();
    harness.api.statsOverviewError = StateError('offline');
    await tester.pumpWidget(MathApp(repository: harness.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('统计'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('retryStatsButton')), findsOneWidget);
    harness.api.statsOverviewError = null;
    harness.api.statsOverview = const StatsOverview(totalMistakes: 5);
    await tester.tap(find.byKey(const ValueKey('retryStatsButton')));
    await tester.pumpAndSettle();

    expect(find.text('5'), findsOneWidget);
    expect(find.byKey(const ValueKey('retryStatsButton')), findsNothing);
  });
}
