import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/db/memory_local_store.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';

import '../test_doubles.dart';

void main() {
  testWidgets('图片录入可编辑确认全部字段、知识点和学科难度', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness(sleeper: (_) async {});
    await _seedCatalog(harness.store);
    final service = FakeImageCaptureService()..results.add(testCapturedImage());
    await _pumpApp(tester, harness, service);
    await _openCapture(tester);
    await tester.tap(find.byKey(const ValueKey('captureGalleryButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('capturePreviewImage')), findsOneWidget);

    harness.api.getMistakeHandler = (id) async => _recognized(id);
    await tester.tap(find.byKey(const ValueKey('startImageCaptureButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('captureStemField')), findsOneWidget);

    await _replaceText(
      tester,
      const ValueKey('captureStemField'),
      'Widget 修正题干',
    );
    await _replaceText(
      tester,
      const ValueKey('captureAnswerField'),
      'Widget 修正答案',
    );
    await _replaceText(
      tester,
      const ValueKey('captureAnalysisField'),
      'Widget 修正解析',
    );
    await _selectDropdownItem(
      tester,
      const ValueKey('captureSubjectField'),
      '物理',
    );
    await _selectDropdownItem(
      tester,
      const ValueKey('captureDifficultyField'),
      '5',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('captureKnowledgePoint_22')),
    );
    await tester.tap(find.byKey(const ValueKey('captureKnowledgePoint_22')));
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('confirmImageCaptureButton')),
    );
    await tester.tap(find.byKey(const ValueKey('confirmImageCaptureButton')));
    await tester.pumpAndSettle();

    expect(harness.api.lastConfirmAccepted, isTrue);
    expect(harness.api.lastConfirmContent?.stemText, 'Widget 修正题干');
    expect(harness.api.lastConfirmContent?.answer, 'Widget 修正答案');
    expect(harness.api.lastConfirmContent?.analysis, 'Widget 修正解析');
    expect(harness.api.lastConfirmContent?.images, isNotEmpty);
    expect(harness.api.lastConfirmKpIds, [22]);
    final pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.single.op, SyncOps.update);
    expect(pending.single.payload?['subject_id'], 2);
    expect(pending.single.payload?['difficulty'], 5);
    expect(find.text('Widget 修正题干'), findsOneWidget);
  });

  testWidgets('确认识别结果前可放弃，页面确认后整题删除', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness(sleeper: (_) async {});
    await _seedCatalog(harness.store);
    final service = FakeImageCaptureService()..results.add(testCapturedImage());
    await _pumpApp(tester, harness, service);
    await _openCapture(tester);
    await tester.tap(find.byKey(const ValueKey('captureFileButton')));
    await tester.pumpAndSettle();
    harness.api.getMistakeHandler = (id) async => _recognized(id);
    await tester.tap(find.byKey(const ValueKey('startImageCaptureButton')));
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const ValueKey('rejectImageCaptureButton')),
    );
    await tester.tap(find.byKey(const ValueKey('rejectImageCaptureButton')));
    await tester.pumpAndSettle();
    expect(find.text('放弃识别结果？'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('confirmRejectImageCaptureButton')),
    );
    await tester.pumpAndSettle();

    expect(harness.api.lastConfirmAccepted, isFalse);
    expect(harness.api.lastConfirmContent?.images, isNotEmpty);
    expect(await harness.store.fetchMistakes(), isEmpty);
    expect(await harness.store.pendingMutations(SyncScopes.userData), isEmpty);
  });

  testWidgets('选图取消、图片错误、上传失败、识别超时和操作取消均有反馈', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness(sleeper: (_) async {});
    await _seedCatalog(harness.store);
    final service = FakeImageCaptureService();
    await _pumpApp(tester, harness, service);
    await _openCapture(tester);

    await tester.tap(find.byKey(const ValueKey('captureCameraButton')));
    await tester.pumpAndSettle();
    expect(find.text('已取消选择图片'), findsOneWidget);

    service.error = const ImageCaptureException('图片读取失败测试');
    await tester.tap(find.byKey(const ValueKey('captureGalleryButton')));
    await tester.pumpAndSettle();
    expect(find.text('图片读取失败测试'), findsOneWidget);

    service.error = null;
    service.results.add(testCapturedImage());
    harness.api.uploadError = const ApiHttpException(
      500,
      'UPLOAD_FAILED',
      '上传失败测试',
    );
    await tester.tap(find.byKey(const ValueKey('captureFileButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('startImageCaptureButton')));
    await tester.pumpAndSettle();
    expect(find.text('上传失败测试'), findsOneWidget);

    harness.api.uploadError = null;
    harness.api.getMistakeError = TimeoutException('测试超时');
    await tester.tap(find.byKey(const ValueKey('startImageCaptureButton')));
    await tester.pumpAndSettle();
    expect(find.text('图片识别超时，请重试'), findsOneWidget);

    harness.api.getMistakeError = null;
    final pendingGet = Completer<Mistake>();
    var getStarted = false;
    harness.api.getMistakeHandler = (id) {
      getStarted = true;
      return pendingGet.future;
    };
    await tester.tap(find.byKey(const ValueKey('startImageCaptureButton')));
    for (var index = 0; index < 10 && !getStarted; index += 1) {
      await tester.pump();
    }
    expect(getStarted, isTrue);
    expect(find.text('正在识别，请稍候…'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cancelCaptureProcessButton')));
    await tester.pump();
    expect(find.text('已取消当前操作'), findsOneWidget);
    pendingGet.complete(_recognized('stale', status: 'RECOGNIZING'));
    await tester.pump();
  });
}

Future<void> _pumpApp(
  WidgetTester tester,
  AppWidgetHarness harness,
  FakeImageCaptureService service,
) async {
  await tester.pumpWidget(
    MathApp(repository: harness.repository, imageCaptureService: service),
  );
  await tester.pumpAndSettle();
}

Future<void> _openCapture(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('captureMistakeButton')));
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('captureCameraButton')), findsOneWidget);
  expect(find.byKey(const ValueKey('captureGalleryButton')), findsOneWidget);
  expect(find.byKey(const ValueKey('captureFileButton')), findsOneWidget);
}

Future<void> _replaceText(
  WidgetTester tester,
  ValueKey<String> key,
  String value,
) async {
  final finder = find.byKey(key);
  await tester.ensureVisible(finder);
  await tester.enterText(finder, value);
}

Future<void> _selectDropdownItem(
  WidgetTester tester,
  ValueKey<String> key,
  String label,
) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

Future<void> _seedCatalog(InMemoryLocalStore store) async {
  await store.applyChanges(SyncScopes.catalog, [
    PullChange(
      syncSeq: 1,
      entityType: 'subject',
      entityId: '1',
      op: SyncOps.upsert,
      payload: const Subject(id: 1, name: '数学', sortOrder: 1).toJson(),
    ),
    PullChange(
      syncSeq: 2,
      entityType: 'subject',
      entityId: '2',
      op: SyncOps.upsert,
      payload: const Subject(id: 2, name: '物理', sortOrder: 2).toJson(),
    ),
    PullChange(
      syncSeq: 3,
      entityType: 'knowledge_point',
      entityId: '11',
      op: SyncOps.upsert,
      payload: const KnowledgePoint(
        id: 11,
        subjectId: 1,
        name: '一元一次方程',
      ).toJson(),
    ),
    PullChange(
      syncSeq: 4,
      entityType: 'knowledge_point',
      entityId: '22',
      op: SyncOps.upsert,
      payload: const KnowledgePoint(
        id: 22,
        subjectId: 2,
        name: '力学基础',
      ).toJson(),
    ),
  ], 4);
}

Mistake _recognized(String id, {String status = 'DONE'}) {
  return Mistake(
    id: id,
    subjectId: 1,
    content: const MistakeContent(
      stemText: 'OCR 题干',
      images: ['user-1/2026-10/image.jpg'],
      answer: 'OCR 答案',
      analysis: 'OCR 解析',
    ),
    ocrStatus: status,
    source: 'capture',
    difficulty: 3,
    kpIds: [11],
    createdAt: testNow,
    updatedAt: testNow,
  );
}

void _useSurface(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(500, 1100);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}
