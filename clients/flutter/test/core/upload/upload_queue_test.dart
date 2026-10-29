import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/core/upload/pending_upload.dart';
import 'package:math_mistakes/core/upload/upload_queue.dart';
import 'package:math_mistakes/data/api/api_models.dart';

import '../../features/test_doubles.dart';

DioException _offline() => DioException(
  requestOptions: RequestOptions(path: '/x'),
  type: DioExceptionType.connectionError,
);

Future<AppWidgetHarness> _setup({
  required DateTime Function() clock,
  UploadBackoff backoff = const UploadBackoff(),
}) async {
  final harness = AppWidgetHarness(clock: clock, uploadBackoff: backoff);
  await harness.store.applyChanges(SyncScopes.catalog, [
    PullChange(
      syncSeq: 1,
      entityType: 'subject',
      entityId: '1',
      op: SyncOps.upsert,
      payload: {'id': 1, 'name': '数学'},
    ),
  ], 1);
  await harness.repository.restoreSession();
  return harness;
}

Future<PendingUpload> _only(AppWidgetHarness harness) async =>
    (await harness.repository.fetchPendingUploads()).single;

void main() {
  late DateTime now;
  setUp(() => now = testNow);

  test('离线入队：立即在列表显示占位错题，图片复制到本地，不触发网络', () async {
    final harness = await _setup(clock: () => now);
    final placeholder = await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
      difficulty: 4,
    );

    expect(placeholder.ocrStatus, 'PENDING_UPLOAD');
    expect(harness.uploadFiles.files, hasLength(1));
    expect(harness.api.requestStsCalls, 0);
    final items = await harness.repository.fetchMistakes();
    expect(items.single.pendingUpload?.state, PendingUploadState.queued);
    expect(items.single.mistake.id, placeholder.id);
    expect(await harness.store.pendingMutations(SyncScopes.userData), isEmpty);
  });

  test('成功：STS→PUT→创建同 id 错题，清理队列和临时文件，字节与现有路径一致', () async {
    final harness = await _setup(clock: () => now);
    final image = testCapturedImage();
    final placeholder = await harness.repository.enqueueImageUpload(
      image,
      subjectId: 1,
    );

    await harness.repository.processPendingUploads();

    expect(harness.api.lastStsFileExt, 'jpg');
    expect(harness.api.lastUploadBytes, image.bytes);
    expect(harness.api.lastUploadContentType, 'image/jpeg');
    expect(await harness.repository.fetchPendingUploads(), isEmpty);
    expect(harness.uploadFiles.files, isEmpty);
    final mutations = await harness.store.pendingMutations(SyncScopes.userData);
    expect(mutations.single.entityId, placeholder.id);
    expect(mutations.single.op, SyncOps.create);
    final created = Mistake.fromJson(mutations.single.payload!);
    expect(created.content.images, [harness.api.stsResponse.objectKey]);
    expect(created.ocrStatus, 'RECOGNIZING');
    final items = await harness.repository.fetchMistakes();
    expect(items.single.pendingUpload, isNull);
  });

  test('网络失败按指数退避重试，退避未到不重试，联网后可忽略退避', () async {
    final harness = await _setup(clock: () => now);
    await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    harness.api.requestStsError = _offline();

    await harness.repository.processPendingUploads();
    var item = await _only(harness);
    expect(item.state, PendingUploadState.queued);
    expect(item.attempts, 1);
    expect(item.nextAttemptAt, now.add(const Duration(seconds: 5)));

    await harness.repository.processPendingUploads();
    expect(harness.api.requestStsCalls, 1);

    now = now.add(const Duration(seconds: 5));
    await harness.repository.processPendingUploads();
    item = await _only(harness);
    expect(harness.api.requestStsCalls, 2);
    expect(item.nextAttemptAt, now.add(const Duration(seconds: 10)));
    expect(
      await harness.repository.nextUploadAttemptAt(),
      now.add(const Duration(seconds: 10)),
    );

    harness.api.requestStsError = null;
    await harness.repository.processPendingUploads(ignoreBackoff: true);
    expect(await harness.repository.fetchPendingUploads(), isEmpty);
  });

  test('退避延迟有上限，超过最大次数转为失败并可手动重试', () async {
    const backoff = UploadBackoff(
      base: Duration(seconds: 10),
      max: Duration(seconds: 25),
      maxAttempts: 3,
    );
    expect(backoff.delayFor(1), const Duration(seconds: 10));
    expect(backoff.delayFor(2), const Duration(seconds: 20));
    expect(backoff.delayFor(3), const Duration(seconds: 25));

    final harness = await _setup(clock: () => now, backoff: backoff);
    await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    harness.api.requestStsError = _offline();
    for (var i = 0; i < 3; i++) {
      await harness.repository.processPendingUploads(ignoreBackoff: true);
    }
    var item = await _only(harness);
    expect(item.state, PendingUploadState.failed);
    expect(item.lastError, isNotEmpty);
    expect(await harness.repository.nextUploadAttemptAt(), isNull);

    harness.api.requestStsError = null;
    await harness.repository.processPendingUploads(ignoreBackoff: true);
    expect(harness.api.requestStsCalls, 3, reason: '失败项不自动重试');

    await harness.repository.retryPendingUpload((await _only(harness)).id);
    item = await _only(harness);
    expect(item.state, PendingUploadState.queued);
    expect(item.attempts, 0);
    await harness.repository.processPendingUploads();
    expect(await harness.repository.fetchPendingUploads(), isEmpty);
  });

  test('不可重试的 4xx 直接失败', () async {
    final harness = await _setup(clock: () => now);
    await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    harness.api.requestStsError = const ApiHttpException(
      422,
      'INVALID',
      '文件类型不支持',
    );
    await harness.repository.processPendingUploads();
    final item = await _only(harness);
    expect(item.state, PendingUploadState.failed);
    expect(item.lastError, '文件类型不支持');
  });

  test('断点续传：PUT 失败后复用已保存的凭证，不重新申请 STS', () async {
    final harness = await _setup(clock: () => now);
    harness.api.stsResponse = StsResponse(
      objectKey: 'k/1.jpg',
      credential: const StsCredential(url: 'https://upload.test/1.jpg'),
      expiresAt: now.add(const Duration(minutes: 15)),
    );
    await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    harness.api.uploadError = _offline();
    await harness.repository.processPendingUploads();
    var item = await _only(harness);
    expect(item.objectKey, 'k/1.jpg');
    expect(item.objectUploaded, isFalse);

    harness.api.uploadError = null;
    now = now.add(const Duration(seconds: 6));
    await harness.repository.processPendingUploads();
    expect(harness.api.requestStsCalls, 1);
    expect(harness.api.uploadCalls, 2);
    expect(await harness.repository.fetchPendingUploads(), isEmpty);
  });

  test('STS 过期后重新申请，PUT 返回 403 也会刷新凭证一次', () async {
    final harness = await _setup(clock: () => now);
    harness.api.stsResponse = StsResponse(
      objectKey: 'k/old.jpg',
      credential: const StsCredential(url: 'https://upload.test/old.jpg'),
      expiresAt: now.add(const Duration(minutes: 1)),
    );
    await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    harness.api.uploadError = _offline();
    await harness.repository.processPendingUploads();

    harness.api.uploadError = null;
    harness.api.stsResponse = const StsResponse(
      objectKey: 'k/new.jpg',
      credential: StsCredential(url: 'https://upload.test/new.jpg'),
    );
    now = now.add(const Duration(minutes: 10));
    await harness.repository.processPendingUploads();
    expect(harness.api.requestStsCalls, 2);
    expect(harness.api.lastUploadUrl, 'https://upload.test/new.jpg');
    expect(await harness.repository.fetchPendingUploads(), isEmpty);

    // 403：服务端拒绝已保存的凭证
    final second = await _setup(clock: () => now);
    await second.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    second.api.uploadError = _offline();
    await second.repository.processPendingUploads();
    second.api.uploadError = const ApiHttpException(403, 'EXPIRED', '过期');
    second.api.stsResponse = const StsResponse(
      objectKey: 'k/fresh.jpg',
      credential: StsCredential(url: 'https://upload.test/fresh.jpg'),
    );
    now = now.add(const Duration(seconds: 6));
    final done = second.repository.processPendingUploads();
    await done;
    expect(second.api.requestStsCalls, 2);
    final item = await _only(second);
    expect(item.state, PendingUploadState.failed, reason: '刷新后仍 403 则失败');
  });

  test('幂等：错题已存在时不再上传也不重复创建（崩溃于创建后、清理前）', () async {
    final harness = await _setup(clock: () => now);
    final placeholder = await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    await harness.store.applyLocalMutation(
      SyncScopes.userData,
      Mutation(
        mutationId: 'm-existing',
        entityType: 'mistake',
        entityId: placeholder.id,
        op: SyncOps.create,
        clientUpdatedAt: now,
        payload: placeholder.copyWith(ocrStatus: 'RECOGNIZING').toJson(),
      ),
    );

    await harness.repository.processPendingUploads();

    expect(harness.api.uploadCalls, 0);
    expect(await harness.repository.fetchPendingUploads(), isEmpty);
    expect(harness.uploadFiles.files, isEmpty);
    expect(
      await harness.store.pendingMutations(SyncScopes.userData),
      hasLength(1),
    );
  });

  test('并发触发合并为一次上传，不产生重复对象', () async {
    final harness = await _setup(clock: () => now);
    await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    await Future.wait([
      harness.repository.processPendingUploads(),
      harness.repository.processPendingUploads(ignoreBackoff: true),
      harness.repository.processPendingUploads(),
    ]);
    expect(harness.api.uploadCalls, 1);
    expect(
      await harness.store.pendingMutations(SyncScopes.userData),
      hasLength(1),
    );
  });

  test('取消删除队列项与本地文件，且不会创建错题；删除占位错题等同取消', () async {
    final harness = await _setup(clock: () => now);
    final first = await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    final second = await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    await harness.repository.cancelPendingUpload(first.id);
    await harness.repository.deleteMistake(second.id);

    expect(await harness.repository.fetchPendingUploads(), isEmpty);
    expect(harness.uploadFiles.files, isEmpty);
    await harness.repository.processPendingUploads();
    expect(harness.api.requestStsCalls, 0);
    expect(await harness.store.pendingMutations(SyncScopes.userData), isEmpty);
  });

  test('上传进行中取消：不创建错题，也不会复活队列项', () async {
    final harness = await _setup(clock: () => now);
    final placeholder = await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    final gate = Completer<void>();
    final reached = Completer<void>();
    final queue = UploadQueue(
      store: harness.store,
      files: harness.uploadFiles,
      requestSts: harness.api.requestSts,
      uploadToSts: (url, bytes, type, {cancelToken}) async {
        reached.complete();
        await gate.future;
      },
      mistakeExists: (_) async => false,
      createMistake: (_) async => fail('不应创建'),
      idGenerator: () => 'x',
      clock: () => now,
    );
    final run = queue.processDue();
    await reached.future;
    await queue.cancel(placeholder.id);
    gate.complete();
    await run;

    expect(await queue.list(), isEmpty);
    expect(harness.uploadFiles.files, isEmpty);
  });

  test('登出清空队列和本地图片文件，且停止后续上传', () async {
    final harness = await _setup(clock: () => now);
    await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );

    await harness.repository.logout();

    expect(await harness.repository.fetchPendingUploads(), isEmpty);
    expect(harness.uploadFiles.files, isEmpty);
    await harness.repository.processPendingUploads();
    expect(harness.api.requestStsCalls, 0);
  });

  test('本地文件丢失转为失败并给出原因', () async {
    final harness = await _setup(clock: () => now);
    await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    harness.uploadFiles.files.clear();
    await harness.repository.processPendingUploads();
    final item = await _only(harness);
    expect(item.state, PendingUploadState.failed);
    expect(item.lastError, contains('丢失'));
  });

  test('启动清理：删除没有队列记录的孤立文件', () async {
    final harness = await _setup(clock: () => now);
    await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    await harness.uploadFiles.save('orphan', 'jpg', testCapturedImage().bytes);
    await harness.repository.sweepOrphanUploads();
    expect(harness.uploadFiles.files, hasLength(1));
  });
}
