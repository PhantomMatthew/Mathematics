import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/zhiyue/zhiyue_shell_widgets.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/review.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/data/db/local_store.dart';
import 'package:math_mistakes/data/db/memory_local_store.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';

import 'test_doubles.dart';

void main() {
  testWidgets('登录页校验手机号和验证码，并可确认恢复冷却账号', (tester) async {
    _useSurface(tester, const Size(390, 844));
    final harness = AppWidgetHarness(authenticated: false);
    harness.api.accountCooling = true;
    await _pumpApp(tester, harness.repository);

    await tester.tap(find.byKey(const ValueKey('loginButton')));
    await tester.pump();
    expect(find.text('请输入正确的 11 位手机号'), findsOneWidget);
    expect(find.text('请输入 6 位数字验证码'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField).at(0), '13800138000');
    await tester.enterText(find.byType(TextFormField).at(1), '123456');
    await tester.tap(find.byKey(const ValueKey('loginButton')));
    await tester.pump();
    expect(find.text('恢复账号数据？'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('confirmRestoreButton')));
    await tester.pumpAndSettle();
    expect(harness.api.lastConfirmRestore, isTrue);
    expect(find.text('继续学习'), findsOneWidget);
    await tester.tap(find.text('错题'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('addMistakeButton')), findsOneWidget);
  });

  testWidgets('离线新建错题写入本地并显示 PENDING', (tester) async {
    _useSurface(tester, const Size(390, 844));
    final harness = AppWidgetHarness();
    await _seedSubject(harness.store);
    await _pumpApp(tester, harness.repository);

    await tester.tap(find.text('错题'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('addMistakeButton')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mistakeStemField')),
      '计算 1 + 1',
    );
    await tester.enterText(
      find.byKey(const ValueKey('mistakeAnswerField')),
      '2',
    );
    await tester.enterText(
      find.byKey(const ValueKey('mistakeAnalysisField')),
      '加法口算',
    );
    await tester.tap(find.byKey(const ValueKey('saveMistakeButton')));
    await tester.pumpAndSettle();

    expect(find.text('计算 1 + 1'), findsOneWidget);
    expect(find.text(LocalSyncStatus.pending), findsOneWidget);
    final pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending, hasLength(1));
    expect(pending.single.entityType, 'mistake');
    expect(pending.single.op, SyncOps.create);
    expect(harness.api.pullScopes, isNot(contains(SyncScopes.userData)));
  });

  testWidgets('复习评分提交中禁用按钮并忽略重复点击', (tester) async {
    _useSurface(tester, const Size(390, 844));
    final store = InMemoryLocalStore(clock: () => testNow);
    final api = FakeAppApi(tokens: testTokens());
    var nextId = 0;
    final repository = _DelayedReviewRepository(
      api: api,
      store: store,
      idGenerator: () => 'review-id-${nextId++}',
    );
    await _seedDueReview(store);
    await _pumpApp(tester, repository);

    await tester.tap(find.text('复习'));
    await tester.pumpAndSettle();
    expect(find.text('计算 2 + 2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('revealAnswerButton')));
    await tester.pump();
    expect(find.byKey(const ValueKey('revealedAnswer')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('gradeRememberedButton')));
    await tester.pump();
    expect(repository.submitCalls, 1);
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('gradeRememberedButton')),
    );
    expect(button.onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('gradeRememberedButton')));
    await tester.pump();
    expect(repository.submitCalls, 1);
    repository.releaseReview();
    await tester.pumpAndSettle();

    expect(find.text('今日没有到期复习'), findsOneWidget);
    final pending = await store.pendingMutations(SyncScopes.reviewData);
    expect(pending, hasLength(1));
    expect(pending.single.entityType, 'review_log');
    expect(pending.single.payload?['grade'], Grade.remembered);
  });

  testWidgets('窄屏使用 NavigationBar，宽屏使用悬浮侧栏', (tester) async {
    _useSurface(tester, const Size(390, 844));
    final harness = AppWidgetHarness();
    await _pumpApp(tester, harness.repository);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(ZhiyueSidebar), findsNothing);

    tester.view.physicalSize = const Size(1100, 900);
    await tester.pump();
    expect(find.byType(ZhiyueSidebar), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets('个人资料：加载、校验并保存昵称与年级', (tester) async {
    _useSurface(tester, const Size(390, 844));
    final harness = AppWidgetHarness();
    await _seedSubject(harness.store);
    await _pumpApp(tester, harness.repository);
    await _openSettings(tester);
    await tester.tap(find.byKey(const ValueKey('profileTile')));
    await tester.pumpAndSettle();
    expect(find.text('小明'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('profileNicknameField')),
      ' ',
    );
    await tester.enterText(
      find.byKey(const ValueKey('profileGradeField')),
      '13',
    );
    await tester.tap(find.byKey(const ValueKey('profileSaveButton')));
    await tester.pump();
    expect(find.text('请输入昵称'), findsOneWidget);
    expect(find.text('年级须为 1–12 的整数'), findsOneWidget);
    expect(harness.api.lastProfileUpdate, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('profileNicknameField')),
      '小红',
    );
    await tester.enterText(
      find.byKey(const ValueKey('profileGradeField')),
      '8',
    );
    await tester.tap(find.byKey(const ValueKey('profileSaveButton')));
    await tester.pumpAndSettle();
    expect(harness.api.lastProfileUpdate, {'nickname': '小红', 'grade': 8});
    expect(harness.repository.currentUser?.nickname, '小红');
  });

  testWidgets('注销需确认，取消或服务端失败保留数据，重试成功后清场', (tester) async {
    _useSurface(tester, const Size(390, 844));
    final harness = AppWidgetHarness();
    await _seedSubject(harness.store);
    await _pumpApp(tester, harness.repository);
    await _openSettings(tester);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('deleteAccountButton')),
      150,
    );
    await tester.tap(find.byKey(const ValueKey('deleteAccountButton')));
    await tester.pumpAndSettle();
    expect(find.textContaining('服务端冷静期规则'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(harness.api.deleteAccountCalls, 0);
    expect(harness.repository.isAuthenticated, isTrue);
    expect(await harness.store.fetchSubjects(), isNotEmpty);

    harness.api.deleteAccountError = StateError('offline');
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('deleteAccountButton')),
      150,
    );
    await tester.tap(find.byKey(const ValueKey('deleteAccountButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirmDeleteAccountButton')));
    await tester.pumpAndSettle();
    expect(find.textContaining('注销失败，请重试'), findsOneWidget);
    expect(harness.api.tokens, isNotNull);
    expect(harness.repository.isAuthenticated, isTrue);
    expect(await harness.store.fetchSubjects(), isNotEmpty);
    expect(harness.api.clearCredentialsCalls, 0);
    expect(harness.api.logoutCalls, 0);

    harness.api.deleteAccountError = null;
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('deleteAccountButton')),
      150,
    );
    await tester.tap(find.byKey(const ValueKey('deleteAccountButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirmDeleteAccountButton')));
    await tester.pumpAndSettle();
    expect(harness.api.deleteAccountCalls, 2);
    expect(find.byKey(const ValueKey('loginButton')), findsOneWidget);
    expect(harness.api.tokens, isNull);
    expect(await harness.store.fetchSubjects(), isEmpty);
    expect(harness.repository.currentUser, isNull);
    expect(harness.api.logoutCalls, 0);
  });

  testWidgets('登出清空本地数据并返回登录页', (tester) async {
    _useSurface(tester, const Size(390, 844));
    var pushTokenCleanupCalls = 0;
    final harness = AppWidgetHarness(
      onBeforeLogout: () async => pushTokenCleanupCalls += 1,
    );
    await _seedSubject(harness.store);
    await _pumpApp(tester, harness.repository);
    expect(await harness.store.fetchSubjects(), isNotEmpty);

    await _openSettings(tester);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('logoutButton')),
      150,
    );
    await tester.tap(find.byKey(const ValueKey('logoutButton')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('loginButton')), findsOneWidget);
    expect(harness.api.tokens, isNull);
    expect(pushTokenCleanupCalls, 1);
    expect(harness.api.logoutCalls, 1);
    expect(await harness.store.fetchSubjects(), isEmpty);
    expect(harness.repository.currentUser, isNull);
    expect(harness.repository.isAuthenticated, isFalse);
  });
}

Future<void> _pumpApp(WidgetTester tester, AppRepository repository) async {
  await tester.pumpWidget(MathApp(repository: repository));
  await tester.pumpAndSettle();
}

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.byTooltip('更多页面'));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    find.byKey(const ValueKey('more_settings')),
    300,
    scrollable: find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(Scrollable),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('more_settings')));
  await tester.pumpAndSettle();
}

void _useSurface(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Future<void> _seedSubject(InMemoryLocalStore store) async {
  await store.applyChanges(SyncScopes.catalog, [
    PullChange(
      syncSeq: 1,
      entityType: 'subject',
      entityId: '1',
      op: SyncOps.upsert,
      payload: const Subject(id: 1, name: '数学', sortOrder: 1).toJson(),
    ),
  ], 1);
}

Future<void> _seedDueReview(InMemoryLocalStore store) async {
  final mistake = Mistake(
    id: 'mistake-1',
    subjectId: 1,
    content: const MistakeContent(
      stemText: '计算 2 + 2',
      answer: '4',
      analysis: '基础加法',
    ),
    difficulty: 2,
    createdAt: testNow,
    updatedAt: testNow,
  );
  await store.applyChanges(SyncScopes.userData, [
    PullChange(
      syncSeq: 1,
      entityType: 'mistake',
      entityId: mistake.id,
      op: SyncOps.upsert,
      payload: mistake.toJson(),
    ),
  ], 1);
  final plan = ReviewPlan(
    id: 'plan-1',
    mistakeId: mistake.id,
    nextReviewAt: DateTime.utc(2026, 1, 1),
    mastery: Mastery.reviewing,
  );
  await store.applyChanges(SyncScopes.reviewData, [
    PullChange(
      syncSeq: 1,
      entityType: 'review_plan',
      entityId: plan.id,
      op: SyncOps.upsert,
      payload: plan.toJson(),
    ),
  ], 1);
}

class _DelayedReviewRepository extends AppRepository {
  _DelayedReviewRepository({
    required super.api,
    required super.store,
    required String Function() idGenerator,
  }) : super(clock: () => testNow, idGenerator: idGenerator);

  final Completer<void> _release = Completer<void>();
  int submitCalls = 0;

  void releaseReview() => _release.complete();

  @override
  Future<ReviewLog> submitReview(
    ReviewPlan plan,
    String grade, {
    int durationMs = 0,
    DateTime? reviewedAt,
  }) async {
    submitCalls += 1;
    await _release.future;
    return super.submitReview(
      plan,
      grade,
      durationMs: durationMs,
      reviewedAt: reviewedAt,
    );
  }
}
