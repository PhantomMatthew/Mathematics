import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/features/practice/practice_result_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';

import '../test_doubles.dart';

void main() {
  testWidgets('判分反馈为纯文本，仅完成且已判分时显示', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    var status = PracticeSetStatus.inProgress;
    bool? correct = false;
    var comment = '<b>注意符号</b>';
    harness.api.getPracticeResultHandler = (id) async => PracticeSetResult(
      set: PracticeSet(id: id, status: status),
      items: [
        PracticeResultItem(
          itemId: 'item-1',
          problem: GeneratedProblem(),
          isCorrect: correct,
          gradingComment: comment,
        ),
      ],
    );
    final controller = AppController(harness.repository);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: harness.repository,
        controller: controller,
        imageCaptureService: FakeImageCaptureService(),
        exportLinkOpener: (_) async => false,
        child: const MaterialApp(home: PracticeResultPage(setId: 'set-1')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('判分反馈'), findsNothing);
    status = PracticeSetStatus.finished;
    await tester.tap(find.byKey(const ValueKey('refreshPracticeResultButton')));
    await tester.pumpAndSettle();
    expect(find.text('判分反馈：<b>注意符号</b>'), findsOneWidget);
    correct = null;
    await tester.tap(find.byKey(const ValueKey('refreshPracticeResultButton')));
    await tester.pumpAndSettle();
    expect(find.textContaining('判分反馈'), findsNothing);
    correct = true;
    comment = ' \n ';
    await tester.tap(find.byKey(const ValueKey('refreshPracticeResultButton')));
    await tester.pumpAndSettle();
    expect(find.textContaining('判分反馈'), findsNothing);
  });

  testWidgets('部分正确有独立样式、无障碍文案与得分点；缺字段回退', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    final handle = tester.ensureSemantics();
    harness.api.getPracticeResultHandler = (id) async => PracticeSetResult(
      set: PracticeSet(id: id, status: PracticeSetStatus.finished, score: 62.5),
      earned: 2.5,
      total: 4,
      items: [
        PracticeResultItem(
          itemId: 'p',
          seq: 1,
          problem: GeneratedProblem(),
          isCorrect: false,
          scoreRatio: 0.5,
          rubric: const [
            RubricPoint(point: '列式', awarded: true, reason: '正确'),
            RubricPoint(point: '结果', awarded: false),
          ],
        ),
        PracticeResultItem(
          itemId: 'w',
          seq: 2,
          problem: GeneratedProblem(),
          isCorrect: false,
        ),
      ],
    );
    final controller = AppController(harness.repository);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: harness.repository,
        controller: controller,
        imageCaptureService: FakeImageCaptureService(),
        exportLinkOpener: (_) async => false,
        child: const MaterialApp(home: PracticeResultPage(setId: 'set-1')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('得分比例 2.5/4'), findsOneWidget);
    expect(find.text('第 1 题 · 部分正确（得分 50%）'), findsOneWidget);
    expect(find.text('第 2 题 · 答错'), findsOneWidget);
    expect(find.text('列式（正确）'), findsOneWidget);
    expect(find.text('结果'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('第 1 题，部分正确')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^得分：列式，正确')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^未得分：结果')), findsOneWidget);
    expect(find.text('得分点'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('创建、逐题作答、交卷、成绩、转错题和举报形成真实闭环', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness(sleeper: (_) async {});
    await _seedMistake(harness);
    _configureReadyPractice(harness);
    harness.api.submitPracticeResponse = const SubmitAnswersResponse(
      gradedAuto: 1,
      pendingLlm: 1,
      preliminaryScore: 50,
    );
    harness.api.getPracticeResultHandler = (id) async => _finishedResult(id);
    await _pumpApp(tester, harness);

    await tester.tap(find.text('练习'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('createPracticeButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('practiceMistake_m1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('submitCreatePracticeButton')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('practiceProblemStem')), findsOneWidget);
    expect(find.text('参考答案：A'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('practiceOption_item-1_A')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('nextPracticeItemButton')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('practiceSubjectiveField')),
      '41',
    );
    await tester.tap(find.byKey(const ValueKey('submitPracticeAnswersButton')));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('submitPracticeAnswersButton')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();

    expect(harness.api.submitPracticeCalls, 1);
    expect(
      find.byKey(const ValueKey('practiceSubmissionSummary')),
      findsOneWidget,
    );
    expect(find.textContaining('pending_llm=1'), findsOneWidget);
    expect(find.text('参考答案：A'), findsOneWidget);
    expect(find.text('解析：第一题解析'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('convertPracticeItem_item-1')),
    );
    await tester.tap(find.byKey(const ValueKey('convertPracticeItem_item-1')));
    await tester.pumpAndSettle();
    expect(harness.api.convertPracticeCalls, 1);

    await tester.ensureVisible(
      find.byKey(const ValueKey('reportPracticeProblem_item-1')),
    );
    await tester.tap(
      find.byKey(const ValueKey('reportPracticeProblem_item-1')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('reportReasonField')),
      '答案有误',
    );
    await tester.tap(find.byKey(const ValueKey('confirmReportProblemButton')));
    await tester.pumpAndSettle();
    expect(harness.api.reportPracticeCalls, 1);
    expect(harness.api.lastReportedProblemId, 'problem-1');
    expect(harness.api.lastReportReason, '答案有误');
  });

  testWidgets('倒计时到零自动交卷并进入成绩页', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness(sleeper: (_) async {});
    _configureReadyPractice(harness, timeLimitS: 0, singleItem: true);
    harness.api.listPracticeSetsHandler = (status, cursor, limit) async {
      return PracticeSetPage(items: [_readySet('set-timer', timeLimitS: 0)]);
    };
    harness.api.getPracticeSetHandler = (id) async =>
        _readyDetail(id, timeLimitS: 0, singleItem: true);
    harness.api.getPracticeResultHandler = (id) async => _finishedResult(id);
    await _pumpApp(tester, harness);

    await tester.tap(find.text('练习'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('practiceSetCard_set-timer')));
    for (
      var index = 0;
      index < 10 &&
          find.byKey(const ValueKey('practiceCountdown')).evaluate().isEmpty;
      index += 1
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('practiceCountdown')), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    expect(harness.api.submitPracticeCalls, 1);
    expect(find.text('练习成绩'), findsOneWidget);
  });

  testWidgets('离线历史和题目只读缓存有明确标识', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness(sleeper: (_) async {});
    await _seedOfflineCache(harness);
    harness.api.listPracticeSetsHandler = (status, cursor, limit) {
      throw StateError('offline');
    };
    harness.api.getPracticeSetError = StateError('offline');
    await _pumpApp(tester, harness);

    await tester.tap(find.text('练习'));
    await tester.pumpAndSettle();
    expect(find.textContaining('离线只读缓存'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('practiceSetCard_cached-set')));
    await tester.pumpAndSettle();

    expect(find.textContaining('离线只读题目缓存'), findsOneWidget);
    expect(find.text('缓存题干'), findsOneWidget);
    expect(find.text('参考答案：42'), findsNothing);
  });
}

void _configureReadyPractice(
  AppWidgetHarness harness, {
  int? timeLimitS,
  bool singleItem = false,
}) {
  harness.api.getPracticeSetHandler = (id) async =>
      _readyDetail(id, timeLimitS: timeLimitS, singleItem: singleItem);
}

PracticeSetDetail _readyDetail(
  String id, {
  int? timeLimitS,
  bool singleItem = false,
}) {
  return PracticeSetDetail(
    set: PracticeSet(
      id: id,
      title: '测试套卷',
      source: 'MANUAL',
      subjectId: 1,
      status: 'READY',
      totalCount: singleItem ? 1 : 2,
      timeLimitS: timeLimitS,
    ),
    items: [
      const PracticeItemView(
        itemId: 'item-1',
        seq: 1,
        problem: PracticeProblemView(
          id: 'problem-1',
          stemText: '第一题',
          options: [
            ChoiceOption(key: 'A', text: '甲'),
            ChoiceOption(key: 'B', text: '乙'),
          ],
        ),
      ),
      if (!singleItem)
        const PracticeItemView(
          itemId: 'item-2',
          seq: 2,
          problem: PracticeProblemView(id: 'problem-2', stemText: '第二题'),
        ),
    ],
  );
}

PracticeSet _readySet(String id, {int? timeLimitS}) {
  return PracticeSet(
    id: id,
    title: '倒计时套卷',
    source: 'MANUAL',
    status: 'READY',
    totalCount: 1,
    timeLimitS: timeLimitS,
  );
}

PracticeSetResult _finishedResult(String id) {
  return PracticeSetResult(
    set: PracticeSet(
      id: id,
      title: '测试套卷',
      status: 'FINISHED',
      totalCount: 2,
      score: 50,
    ),
    items: [
      PracticeResultItem(
        itemId: 'item-1',
        seq: 1,
        problem: GeneratedProblem(
          content: const MistakeContent(
            stemText: '第一题',
            answer: 'A',
            analysis: '第一题解析',
          ),
        ),
        userAnswer: 'B',
        isCorrect: false,
        gradedBy: 'REVIEW',
        durationMs: 900,
      ),
      PracticeResultItem(
        itemId: 'item-2',
        seq: 2,
        problem: GeneratedProblem(
          id: 'problem-2',
          content: const MistakeContent(stemText: '第二题', answer: '41'),
        ),
        userAnswer: '41',
        isCorrect: true,
        gradedBy: 'AUTO',
      ),
    ],
  );
}

Future<void> _seedMistake(AppWidgetHarness harness) async {
  await harness.store.applyChanges(SyncScopes.catalog, [
    PullChange(
      syncSeq: 1,
      entityType: 'subject',
      entityId: '1',
      op: SyncOps.upsert,
      payload: const Subject(id: 1, name: '数学').toJson(),
    ),
    PullChange(
      syncSeq: 2,
      entityType: 'knowledge_point',
      entityId: '11',
      op: SyncOps.upsert,
      payload: const KnowledgePoint(id: 11, subjectId: 1, name: '方程').toJson(),
    ),
  ], 2);
  await harness.store.applyChanges(SyncScopes.userData, [
    PullChange(
      syncSeq: 1,
      entityType: 'mistake',
      entityId: 'm1',
      op: SyncOps.upsert,
      payload: Mistake(
        id: 'm1',
        subjectId: 1,
        content: const MistakeContent(stemText: '源错题', answer: '1'),
      ).toJson(),
    ),
  ], 1);
}

Future<void> _seedOfflineCache(AppWidgetHarness harness) async {
  final content = base64Encode(
    utf8.encode(
      jsonEncode(const MistakeContent(stemText: '缓存题干', answer: '42').toJson()),
    ),
  );
  await harness.store.applyChanges(SyncScopes.practiceData, [
    PullChange(
      syncSeq: 1,
      entityType: 'generated_problem',
      entityId: 'cached-problem',
      op: SyncOps.upsert,
      payload: {'id': 'cached-problem', 'content': content},
    ),
    PullChange(
      syncSeq: 2,
      entityType: 'practice_set',
      entityId: 'cached-set',
      op: SyncOps.upsert,
      payload: {
        'id': 'cached-set',
        'title': '离线套卷',
        'source': 'MANUAL',
        'status': 'READY',
        'total_count': 1,
      },
    ),
    PullChange(
      syncSeq: 3,
      entityType: 'practice_item',
      entityId: 'cached-item',
      op: SyncOps.upsert,
      payload: {
        'id': 'cached-item',
        'set_id': 'cached-set',
        'problem_id': 'cached-problem',
        'seq': 1,
      },
    ),
  ], 3);
}

Future<void> _pumpApp(WidgetTester tester, AppWidgetHarness harness) async {
  await tester.pumpWidget(MathApp(repository: harness.repository));
  await tester.pumpAndSettle();
}

void _useSurface(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(500, 1100);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}
