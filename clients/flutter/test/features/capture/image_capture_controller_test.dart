import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/data/db/memory_local_store.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/capture/image_capture_controller.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';

import '../test_doubles.dart';

void main() {
  test('识别后学科删除仍可放弃错题，但不能确认并创建修改', () async {
    final harness = AppWidgetHarness();
    await harness.store.applyChanges(SyncScopes.catalog, [
      PullChange(
        syncSeq: 1,
        entityType: 'subject',
        entityId: '1',
        op: SyncOps.upsert,
        payload: {'id': 1, 'name': '数学'},
      ),
    ], 1);
    harness.api.getMistakeHandler = (id) async => _recognized(id, '题干');
    final controller = ImageCaptureController(
      repository: harness.repository,
      captureService: FakeImageCaptureService()
        ..results.add(testCapturedImage()),
    );
    addTearDown(controller.dispose);
    await controller.loadCatalog();
    await controller.chooseImage(ImageCaptureSource.gallery);
    await controller.uploadAndRecognize();
    await harness.store.clearScope(SyncScopes.catalog);
    await controller.loadCatalog();
    expect(
      await controller.confirmRecognition(
        accepted: true,
        stemText: '题干',
        answer: '答案',
        analysis: '',
      ),
      isFalse,
    );
    expect(controller.errorText, contains('学科'));
    expect(harness.api.confirmOcrCalls, 0);
    expect(
      await controller.confirmRecognition(
        accepted: false,
        stemText: '题干',
        answer: '答案',
        analysis: '',
      ),
      isTrue,
    );
    expect(harness.api.lastConfirmAccepted, isFalse);
  });

  test('默认使用目录首个英语学科，切换清理知识点，删除选择后不回退数学', () async {
    final harness = AppWidgetHarness();
    await harness.store.applyChanges(SyncScopes.catalog, [
      for (final entry in [(42, '英语', 0), (1, '数学', 1)])
        PullChange(
          syncSeq: entry.$1,
          entityType: 'subject',
          entityId: '${entry.$1}',
          op: SyncOps.upsert,
          payload: {'id': entry.$1, 'name': entry.$2, 'sort_order': entry.$3},
        ),
      PullChange(
        syncSeq: 43,
        entityType: 'knowledge_point',
        entityId: '77',
        op: SyncOps.upsert,
        payload: {'id': 77, 'subject_id': 42, 'name': '语法'},
      ),
    ], 43);
    final controller = ImageCaptureController(
      repository: harness.repository,
      captureService: FakeImageCaptureService()
        ..results.add(testCapturedImage()),
    );
    addTearDown(controller.dispose);
    await controller.loadCatalog();
    expect(controller.subjectId, 42);
    controller.setKnowledgePoint(77, true);
    controller.setSubject(1);
    expect(controller.selectedKpIds, isEmpty);
    controller.setSubject(42);
    await harness.store.applyChanges(SyncScopes.catalog, [
      PullChange(
        syncSeq: 44,
        entityType: 'subject',
        entityId: '42',
        op: SyncOps.delete,
      ),
    ], 44);
    await controller.loadCatalog();
    expect(controller.subjectId, isNull);
    await controller.loadCatalog();
    expect(controller.subjectId, isNull);
    await controller.chooseImage(ImageCaptureSource.gallery);
    await controller.uploadAndRecognize();
    expect(harness.api.requestStsCalls, 0);
    expect(controller.errorText, contains('学科'));
  });

  test('旧选图回调不能覆盖新一轮图片', () async {
    final service = FakeImageCaptureService();
    final requests = <Completer<CapturedImage?>>[];
    service.captureHandler = (_) {
      final completer = Completer<CapturedImage?>();
      requests.add(completer);
      return completer.future;
    };
    final harness = AppWidgetHarness();
    final controller = ImageCaptureController(
      repository: harness.repository,
      captureService: service,
    );
    addTearDown(controller.dispose);

    final first = controller.chooseImage(ImageCaptureSource.camera);
    final second = controller.chooseImage(ImageCaptureSource.gallery);
    expect(requests, hasLength(2));
    requests[1].complete(testCapturedImage(name: 'new.jpg'));
    await second;
    requests[0].complete(testCapturedImage(name: 'old.jpg'));
    await first;

    expect(controller.image?.fileName, 'new.jpg');
    expect(controller.stage, ImageCaptureStage.preview);
  });

  test('取消旧识别后，迟到 DONE 回调不能污染新一轮录入', () async {
    final store = InMemoryLocalStore(clock: () => testNow);
    final api = FakeAppApi(tokens: testTokens());
    var nextId = 0;
    final repository = _DelayedRecognitionRepository(
      api: api,
      store: store,
      idGenerator: () => 'capture-id-${nextId++}',
    );
    final service = FakeImageCaptureService()
      ..results.addAll([
        testCapturedImage(name: 'first.jpg'),
        testCapturedImage(name: 'second.jpg'),
      ]);
    final controller = ImageCaptureController(
      repository: repository,
      captureService: service,
    );
    addTearDown(controller.dispose);
    await store.applyChanges(SyncScopes.catalog, [
      PullChange(
        syncSeq: 1,
        entityType: 'subject',
        entityId: '1',
        op: SyncOps.upsert,
        payload: {'id': 1, 'name': '数学'},
      ),
    ], 1);
    await controller.loadCatalog();

    await controller.chooseImage(ImageCaptureSource.camera);
    final firstUpload = controller.uploadAndRecognize();
    await _flushAsync();
    expect(repository.recognitionRequests, hasLength(1));
    final firstId = controller.uploadedMistake!.id;

    controller.startOver();
    await controller.chooseImage(ImageCaptureSource.gallery);
    final secondUpload = controller.uploadAndRecognize();
    await _flushAsync();
    expect(repository.recognitionRequests, hasLength(2));
    final secondId = controller.uploadedMistake!.id;

    repository.recognitionRequests[1].complete(_recognized(secondId, '第二轮回回调'));
    await secondUpload;
    expect(controller.stage, ImageCaptureStage.confirming);
    expect(controller.recognizedMistake?.id, secondId);

    repository.recognitionRequests[0].complete(_recognized(firstId, '第一轮迟到回调'));
    await firstUpload;

    expect(controller.recognizedMistake?.id, secondId);
    expect(controller.recognizedMistake?.content.stemText, '第二轮回回调');
    expect(controller.image?.fileName, 'second.jpg');
  });
}

Future<void> _flushAsync() async {
  for (var index = 0; index < 10; index += 1) {
    await Future<void>.delayed(Duration.zero);
  }
}

Mistake _recognized(String id, String stem) {
  return Mistake(
    id: id,
    subjectId: 1,
    content: MistakeContent(stemText: stem, answer: '答案'),
    ocrStatus: 'DONE',
    source: 'capture',
    difficulty: 3,
  );
}

class _DelayedRecognitionRepository extends AppRepository {
  _DelayedRecognitionRepository({
    required super.api,
    required super.store,
    required String Function() idGenerator,
  }) : super(clock: () => testNow, idGenerator: idGenerator);

  final List<Completer<Mistake>> recognitionRequests = [];

  @override
  Future<Mistake> recognizeImageMistake(
    String mistakeId, {
    Duration timeout = const Duration(seconds: 60),
    Duration pollInterval = const Duration(seconds: 1),
    CancelToken? cancelToken,
  }) {
    final completer = Completer<Mistake>();
    recognitionRequests.add(completer);
    return completer.future;
  }
}
