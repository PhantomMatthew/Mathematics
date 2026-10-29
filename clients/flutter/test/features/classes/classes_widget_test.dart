import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/curriculum.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/data/repository/org_repository.dart';
import 'package:math_mistakes/features/classes/assignment_pages.dart';
import 'package:math_mistakes/features/practice/practice_answer_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

import '../test_doubles.dart';

void main() {
  test('学段默认值覆盖 K12，非法年级回退全部', () {
    for (var grade = 1; grade <= 12; grade++) {
      expect(
        CurriculumStage.forGrade(grade),
        grade <= 6
            ? CurriculumStage.primary
            : grade <= 9
            ? CurriculumStage.junior
            : CurriculumStage.senior,
      );
    }
    for (final grade in <int?>[null, -1, 0, 13]) {
      expect(CurriculumStage.forGrade(grade), CurriculumStage.all);
    }
  });

  testWidgets('学段切换保留初中选择，框架与未知学段可见', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.curriculumOverview = const CurriculumOverview(
      curricula: [
        Curriculum(
          id: 10,
          subjectId: 1,
          name: '旧初中',
          stage: 'junior',
          code: 'junior-rjb',
        ),
        Curriculum(
          id: 20,
          subjectId: 1,
          name: '小学待审核',
          stage: 'primary',
          code: 'primary-framework',
        ),
        Curriculum(
          id: 30,
          subjectId: 1,
          name: '高中待审核',
          stage: 'senior',
          code: 'senior-framework',
        ),
        Curriculum(id: 40, subjectId: 1, name: '未知版本', stage: 'future'),
      ],
      selections: [CurriculumSelection(subjectId: 1, curriculumId: 10)],
    );
    await _seedSubject(harness);
    await _openSettingsTile(tester, harness, 'curriculumTile');
    for (final label in ['小学', '初中', '高中', '全部']) {
      await tester.tap(find.byKey(const ValueKey('curriculumStage')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
      expect(find.text('旧初中'), findsOneWidget);
      expect(harness.api.curriculumSelectionCalls, isEmpty);
      expect(
        find.byKey(const ValueKey('curriculumOption_20')),
        label == '小学' || label == '全部' ? findsOneWidget : findsNothing,
      );
      expect(
        find.byKey(const ValueKey('curriculumOption_30')),
        label == '高中' || label == '全部' ? findsOneWidget : findsNothing,
      );
      expect(
        find.byKey(const ValueKey('curriculumOption_40')),
        label == '全部' ? findsOneWidget : findsNothing,
      );
    }
    final option = find.byKey(const ValueKey('curriculumOption_20'));
    await tester.ensureVisible(option);
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(harness.api.curriculumSelectionCalls, [(1, 20)]);
  });

  test('教材筛选：无选择或所选教材无本地知识点时回退到全部', () {
    const points = [
      KnowledgePoint(id: 1, subjectId: 1, name: 'A', curriculumId: 10),
      KnowledgePoint(id: 2, subjectId: 1, name: 'B', curriculumId: 20),
      KnowledgePoint(id: 3, subjectId: 2, name: 'C'),
    ];
    expect(
      filterKnowledgePointsByCurriculum(points, const {1: 10}).map((e) => e.id),
      [1, 3],
    );
    expect(filterKnowledgePointsByCurriculum(points, const {}).length, 3);
    expect(filterKnowledgePointsByCurriculum(points, const {1: 99}).length, 3);
  });

  test('框架教材选择器保留已有初中错题关联', () {
    const points = [
      KnowledgePoint(
        id: 1,
        subjectId: 1,
        name: '旧初中',
        code: 'math.junior.7.1.1',
        curriculumId: 10,
      ),
      KnowledgePoint(
        id: 2,
        subjectId: 1,
        name: '小学框架',
        code: 'math.primary.framework.1.1',
        curriculumId: 20,
      ),
      KnowledgePoint(
        id: 3,
        subjectId: 1,
        name: '高中框架',
        code: 'math.senior.framework.1.1',
        curriculumId: 30,
      ),
    ];
    for (final selected in [10, 20, 30]) {
      final catalog = AppCatalog(
        subjects: const [Subject(id: 1, name: '数学')],
        knowledgePoints: points,
        knowledgeEdges: const [],
        curriculumSelections: {1: selected},
      );
      expect(
        catalog.selectableKnowledgePoints.map((point) => point.curriculumId),
        [selected],
      );
      expect(
        catalog.selectableKnowledgePointsWith([1]).map((point) => point.id),
        selected == 10 ? [1] : [selected == 20 ? 2 : 3, 1],
      );
    }
  });

  testWidgets('教材版本页按学科列出并保存选择', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.curriculumOverview = const CurriculumOverview(
      curricula: [
        Curriculum(id: 10, subjectId: 1, name: '人教版'),
        Curriculum(id: 20, subjectId: 1, name: '北师大版'),
      ],
    );
    await _seedSubject(harness);
    await _openSettingsTile(tester, harness, 'curriculumTile');

    expect(find.text('人教版'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('curriculumOption_20')));
    await tester.pumpAndSettle();

    expect(harness.api.curriculumSelectionCalls, [(1, 20)]);
  });

  testWidgets('年级筛选呈现动态音乐学科与草案信息，不丢失旧选择', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.curriculumOverview = const CurriculumOverview(
      curricula: [
        Curriculum(id: 10, subjectId: 99, name: '旧初中音乐', stage: 'junior'),
        Curriculum(
          id: 20,
          subjectId: 99,
          name: '音乐基础（待审核）',
          stage: 'primary',
          metadata: CurriculumMetadata(
            version: '1.0.0-draft',
            gradeMin: 1,
            gradeMax: 3,
            courseScope: 'core',
            reviewStatus: 'draft',
            basedOn: '课程标准',
          ),
        ),
        Curriculum(
          id: 30,
          subjectId: 99,
          name: '音乐高年级',
          stage: 'primary',
          metadata: CurriculumMetadata(
            gradeMin: 4,
            gradeMax: 6,
            courseScope: 'mixed',
            reviewStatus: 'unreviewed',
          ),
        ),
      ],
      selections: [CurriculumSelection(subjectId: 99, curriculumId: 10)],
    );
    await harness.store.applyChanges(SyncScopes.catalog, [
      PullChange(
        syncSeq: 1,
        entityType: 'subject',
        entityId: '99',
        op: SyncOps.upsert,
        payload: const Subject(id: 99, name: '音乐').toJson(),
      ),
    ], 1);
    await _openSettingsTile(tester, harness, 'curriculumTile');
    expect(find.text('音乐'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('curriculumStage')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小学').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('curriculumGrade')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2 年级').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('curriculumOption_10')), findsOneWidget);
    expect(find.byKey(const ValueKey('curriculumOption_20')), findsOneWidget);
    expect(find.byKey(const ValueKey('curriculumOption_30')), findsNothing);
    expect(find.textContaining('已选 · 不在当前年级'), findsOneWidget);
    expect(find.textContaining('草案（待审核）'), findsOneWidget);
    expect(find.textContaining('课程框架'), findsOneWidget);
    expect(find.textContaining('版本 1.0.0-draft'), findsOneWidget);
    expect(find.textContaining('依据：课程标准'), findsOneWidget);
    expect(harness.api.curriculumSelectionCalls, isEmpty);
    await tester.tap(find.byKey(const ValueKey('curriculumGrade')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全年级').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('curriculumOption_30')), findsOneWidget);
    expect(harness.api.curriculumSelectionCalls, isEmpty);
  });

  testWidgets('加入班级需预览并勾选同意，错误码显示中文提示', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.invitePreview = const InvitePreview(
      orgName: '实验中学',
      className: '七年级一班',
      role: OrgRole.student,
      status: 'ACTIVE',
      requiresConsent: true,
      sharedWithTeacher: ['薄弱知识点汇总'],
    );
    harness.api.joinError = const ApiHttpException(
      410,
      'INVITE_EXPIRED',
      'expired',
    );
    await _openSettingsTile(tester, harness, 'classesTile');
    await tester.tap(find.byKey(const ValueKey('joinClassTile')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('inviteCodeField')),
      'ABC123',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('previewInviteButton')));
    await tester.pumpAndSettle();
    expect(find.textContaining('薄弱知识点汇总'), findsOneWidget);

    final joinButton = find.byKey(const ValueKey('joinClassButton'));
    await tester.ensureVisible(joinButton);
    expect(tester.widget<FilledButton>(joinButton).onPressed, isNull);
    final checkbox = find.byKey(const ValueKey('joinConsentCheckbox'));
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    await tester.tap(joinButton);
    await tester.pumpAndSettle();

    expect(harness.api.joinCalls, [('ABC123', true)]);
    expect(find.byKey(const ValueKey('joinError')), findsOneWidget);
    expect(find.textContaining('过期'), findsWidgets);
  });

  testWidgets('我的作业开始按钮打开练习作答页', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.myAssignments = const [
      Assignment(
        id: 'a1',
        title: '方程练习',
        students: [
          AssignmentStudent(
            status: 'ASSIGNED',
            practiceSetId: 'ps-1',
            practiceStatus: 'READY',
          ),
        ],
      ),
    ];
    await _openSettingsTile(tester, harness, 'classesTile');
    await tester.tap(find.byKey(const ValueKey('myAssignmentsTile')));
    await tester.pumpAndSettle();

    expect(find.text('方程练习'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('startAssignment_a1')));
    await tester.pumpAndSettle();
    final page = tester.widget<PracticeAnswerPage>(
      find.byType(PracticeAnswerPage),
    );
    expect(page.setId, 'ps-1');
  });

  testWidgets('教师可见创建入口与班级统计，学生看不到', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.orgs = const [
      Org(id: 'o1', name: '实验中学', myRole: OrgRole.orgAdmin),
    ];
    harness.api.myClasses = const [
      SchoolClass(
        id: 'c1',
        orgId: 'o1',
        name: '七年级一班',
        myRole: OrgRole.teacher,
        studentCount: 3,
      ),
    ];
    harness.api.classStats = const ClassStats(
      studentCount: 3,
      reviewsDone: 6,
      reviewParticipationRate: 0.5,
      aggregateOnly: true,
      weakKps: [ClassKpWeakness(kpId: 11, kpName: '方程', studentsAffected: 2)],
    );
    await _openSettingsTile(tester, harness, 'classesTile');
    expect(find.byKey(const ValueKey('createClassButton')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('classTile_c1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tabStats')));
    await tester.pumpAndSettle();
    expect(find.textContaining('参与率 50%'), findsOneWidget);
    expect(find.byKey(const ValueKey('aggregateOnlyNote')), findsOneWidget);
    expect(find.text('方程'), findsOneWidget);
    expect(find.byKey(const ValueKey('assignFromKp_11')), findsOneWidget);
  });

  test('ORG_ARCHIVED 有中文提示，归档机构不可创建班级', () {
    expect(backendErrorMessage('ORG_ARCHIVED'), contains('归档'));
    const home = ClassHome(
      orgs: [
        Org(id: 'o1', myRole: OrgRole.orgAdmin, archived: true),
        Org(id: 'o2', myRole: OrgRole.teacher),
      ],
    );
    expect(home.manageableOrgs.map((e) => e.id), ['o2']);
    expect(home.isOrgArchived('o1'), isTrue);
  });

  testWidgets('统计被抑制时显示隐私提示，归档机构显示徽标并禁用邀请', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.orgs = const [
      Org(id: 'o1', name: '旧校', myRole: OrgRole.orgAdmin, archived: true),
    ];
    harness.api.myClasses = const [
      SchoolClass(id: 'c1', orgId: 'o1', name: '一班', myRole: OrgRole.teacher),
    ];
    harness.api.classStats = const ClassStats(
      studentCount: 3,
      suppressed: true,
      minCohort: 5,
    );
    await _openSettingsTile(tester, harness, 'classesTile');
    expect(find.byKey(const ValueKey('createClassButton')), findsNothing);
    expect(find.byKey(const ValueKey('archivedOrg_o1')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('classTile_c1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('orgArchivedBadge')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tabInvites')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ButtonStyleButton>(
            find.byKey(const ValueKey('createInviteButton')),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const ValueKey('tabStats')));
    await tester.pumpAndSettle();
    expect(find.textContaining('不足 5 人'), findsOneWidget);
    expect(find.text('薄弱知识点'), findsNothing);
  });

  testWidgets('学生共享开关由班级对象初始化，且不调用成员列表', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.myClasses = const [
      SchoolClass(
        id: 'c1',
        name: '一班',
        myRole: OrgRole.student,
        myShareMistakeDetail: true,
      ),
    ];
    harness.api.classMembersError = const ApiHttpException(
      403,
      'FORBIDDEN',
      'no',
    );
    await _openSettingsTile(tester, harness, 'classesTile');
    await tester.tap(find.byKey(const ValueKey('classTile_c1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('asyncSectionError')), findsNothing);
    expect(harness.api.classMembersCalls, 0);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('shareDetailSwitch')),
          )
          .value,
      isTrue,
    );
  });

  testWidgets('知识点详情展示其他教材的对应知识点', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    await _seedSubject(harness);
    harness.api.kpMappings = const [
      KpMapping(
        kp: KnowledgePoint(id: 21, subjectId: 1, name: '北师大方程'),
        weight: 0.9,
      ),
    ];
    await tester.pumpWidget(MathApp(repository: harness.repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('知识'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('knowledgePoint_11')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('knowledgeMappingsSection')),
      findsOneWidget,
    );
    expect(find.text('北师大方程'), findsOneWidget);
  });

  testWidgets('统计展示快照时间、入班天数门槛与近似人数说明', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.myClasses = const [
      SchoolClass(id: 'c1', orgId: 'o1', name: '一班', myRole: OrgRole.teacher),
    ];
    harness.api.classStats = ClassStats(
      studentCount: 10,
      snapshotAt: DateTime.utc(2026, 10, 28, 16),
      minTenureDays: 7,
      countsRounded: true,
      roundingStep: 5,
    );
    await _openSettingsTile(tester, harness, 'classesTile');
    await tester.tap(find.byKey(const ValueKey('classTile_c1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tabStats')));
    await tester.pumpAndSettle();

    final note = tester
        .widget<Text>(find.byKey(const ValueKey('statsPrivacyNote')))
        .data!;
    expect(note, contains('数据截至 2026-10-'));
    expect(note, contains('仅统计入班满 7 天的成员'));
    expect(note, contains('人数为近似值（按 5 取整）'));
    expect(find.text('学生 约 10 人'), findsOneWidget);
  });

  testWidgets('教师可撤回作业并显示已撤回，之后不再提供撤回/重派', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.assignmentDetail = const Assignment(
      id: 'a1',
      title: '方程练习',
      progress: AssignmentProgress(total: 3, failed: 1),
    );
    final controller = AppController(harness.repository);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: harness.repository,
        controller: controller,
        imageCaptureService: FakeImageCaptureService(),
        exportLinkOpener: (_) async => false,
        child: const MaterialApp(
          home: AssignmentDetailPage(assignmentId: 'a1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('redispatchButton')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('withdrawButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirmWithdrawButton')));
    await tester.pumpAndSettle();

    expect(harness.api.withdrawnIds, ['a1']);
    expect(
      find.byKey(const ValueKey('assignmentWithdrawnChip')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('withdrawButton')), findsNothing);
    expect(find.byKey(const ValueKey('redispatchButton')), findsNothing);
  });

  testWidgets('学生端已撤回且未完成的作业不再提供开始入口', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.myAssignments = const [
      Assignment(
        id: 'a1',
        title: '已撤回作业',
        withdrawn: true,
        students: [AssignmentStudent(practiceSetId: 'ps-1')],
      ),
      Assignment(
        id: 'a2',
        title: '已撤回但已完成',
        withdrawn: true,
        students: [
          AssignmentStudent(practiceSetId: 'ps-2', practiceStatus: 'FINISHED'),
        ],
      ),
    ];
    await _openSettingsTile(tester, harness, 'classesTile');
    await tester.tap(find.byKey(const ValueKey('myAssignmentsTile')));
    await tester.pumpAndSettle();

    expect(find.text('老师已撤回该作业'), findsNWidgets(2));
    expect(find.byKey(const ValueKey('startAssignment_a1')), findsNothing);
    expect(find.byKey(const ValueKey('startAssignment_a2')), findsOneWidget);
  });

  test('Assignment.withdrawn 与 REJOIN_COOLDOWN 提示', () {
    expect(Assignment.fromJson({'id': 'a'}).withdrawn, isFalse);
    expect(
      Assignment.fromJson({'id': 'a', 'withdrawn': true}).withdrawn,
      isTrue,
    );
    expect(backendErrorMessage('ASSIGNMENT_WITHDRAWN'), contains('撤回'));
    expect(
      friendlyErrorMessage(
        const ApiHttpException(409, 'REJOIN_COOLDOWN', '', retryAfterS: 172800),
      ),
      contains('2 天'),
    );
  });
}

Future<void> _seedSubject(AppWidgetHarness harness) async {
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
}

Future<void> _openSettingsTile(
  WidgetTester tester,
  AppWidgetHarness harness,
  String key,
) async {
  await tester.pumpWidget(MathApp(repository: harness.repository));
  await tester.pumpAndSettle();
  await tester.tap(find.text('设置'));
  await tester.pumpAndSettle();
  final tile = find.byKey(ValueKey(key));
  await tester.ensureVisible(tile);
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

void _useSurface(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(500, 1100);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}
