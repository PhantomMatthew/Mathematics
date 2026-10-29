import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/features/capture/image_capture_controller.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';

import '../test_doubles.dart';

Future<(AppWidgetHarness, ImageCaptureController)> _ready() async {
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
  final controller = ImageCaptureController(
    repository: harness.repository,
    captureService: FakeImageCaptureService()..results.add(testCapturedImage()),
  );
  addTearDown(controller.dispose);
  await controller.loadCatalog();
  await controller.chooseImage(ImageCaptureSource.gallery);
  return (harness, controller);
}

void main() {
  test('上传时断网自动转入离线队列，不丢失图片', () async {
    final (harness, controller) = await _ready();
    harness.api.requestStsError = DioException(
      requestOptions: RequestOptions(path: '/sts'),
      type: DioExceptionType.connectionError,
    );

    await controller.uploadAndRecognize();

    expect(controller.stage, ImageCaptureStage.queued);
    expect(controller.noticeText, contains('上传队列'));
    expect(controller.queuedMistake?.ocrStatus, 'PENDING_UPLOAD');
    expect(await harness.repository.fetchPendingUploads(), hasLength(1));
    expect(harness.uploadFiles.files, hasLength(1));
  });

  test('可手动选择稍后上传；服务端业务错误不会入队', () async {
    final (harness, controller) = await _ready();
    await controller.queueForLater();
    expect(controller.stage, ImageCaptureStage.queued);
    expect(harness.api.requestStsCalls, 0);

    final (second, other) = await _ready();
    second.api.requestStsError = DioException(
      requestOptions: RequestOptions(path: '/sts'),
      type: DioExceptionType.badResponse,
      response: Response(
        requestOptions: RequestOptions(path: '/sts'),
        statusCode: 500,
      ),
    );
    await other.uploadAndRecognize();
    expect(other.stage, ImageCaptureStage.preview);
    expect(await second.repository.fetchPendingUploads(), isEmpty);
  });
}
