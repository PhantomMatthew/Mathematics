import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:exercitare/core/models/captured_image.dart';
import 'package:exercitare/core/models/mistake.dart';
import 'package:exercitare/core/models/sync.dart';
import 'package:exercitare/data/db/local_store.dart';
import 'package:exercitare/data/api/api_models.dart';
import 'package:exercitare/data/repository/app_repository.dart';

import 'test_doubles.dart';

void main() {
  test(
    'sheet crop keeps original second and a stable retry ID avoids duplicate uploads',
    () async {
      final harness = AppWidgetHarness();
      await _seedCatalog(harness);
      final crop = testCapturedImage();
      final originalBytes = img.encodePng(img.Image(width: 4, height: 4));
      final original = CapturedImage(
        bytes: originalBytes,
        fileName: 'original.png',
        fileExtension: 'png',
        mimeType: 'image/png',
        width: 4,
        height: 4,
        originalByteLength: originalBytes.length,
      );
      harness.api.stsResponses.addAll([
        const StsResponse(
          objectKey: 'sheet-original.png',
          credential: StsCredential(url: 'https://upload.test/original.png'),
        ),
        const StsResponse(
          objectKey: 'question-crop.jpg',
          credential: StsCredential(url: 'https://upload.test/crop.jpg'),
        ),
      ]);
      final result = await harness.repository.createImageMistake(
        crop,
        subjectId: 1,
        originalImage: original,
        id: 'sheet-region-id',
      );
      expect(result.content.images, [
        'question-crop.jpg',
        'sheet-original.png',
      ]);
      final mutation = (await harness.store.pendingMutations(
        SyncScopes.userData,
      )).single;
      expect(mutation.payload?['content']?['images'], [
        'question-crop.jpg',
        'sheet-original.png',
      ]);
      expect(harness.api.uploadCalls, 2);
      expect(harness.api.lastStsFileExt, 'jpg');
      expect(harness.api.lastUploadContentType, 'image/jpeg');
      expect(harness.api.lastUploadBytes, crop.bytes);
      expect(harness.api.uploadedImages.first.contentType, 'image/png');
      expect(harness.api.uploadedImages.first.bytes, original.bytes);
      expect(harness.api.uploadedImages.last.bytes, crop.bytes);
      expect(
        img.decodeJpg(
          Uint8List.fromList(harness.api.uploadedImages.last.bytes),
        ),
        isNotNull,
      );
      final retry = await harness.repository.createImageMistake(
        crop,
        subjectId: 1,
        originalImage: original,
        id: 'sheet-region-id',
      );
      expect(retry.id, result.id);
      expect(harness.api.uploadCalls, 2);
      expect(await harness.store.fetchMistakes(), hasLength(1));
    },
  );

  test('图片上传后错题和 create mutation 同为 PENDING，同步后轮询到 DONE', () async {
    final sleeps = <Duration>[];
    final harness = AppWidgetHarness(
      sleeper: (delay) async => sleeps.add(delay),
    );
    final recognitionEvents = <Mistake>[];
    final subscription = harness.repository.recognitionChanges.listen(
      recognitionEvents.add,
    );
    addTearDown(subscription.cancel);
    await _seedCatalog(harness);

    final uploaded = await harness.repository.createImageMistake(
      _capturedImage(),
      subjectId: 1,
      difficulty: 3,
    );

    expect(harness.api.lastStsPurpose, 'mistake_image');
    expect(harness.api.lastStsFileExt, 'jpg');
    expect(harness.api.lastUploadBytes, _capturedImage().bytes);
    expect(harness.api.lastUploadContentType, 'image/jpeg');
    var local = (await harness.store.fetchMistakes()).single;
    expect(local.id, uploaded.id);
    expect(local.content.images, [harness.api.stsResponse.objectKey]);
    expect(local.ocrStatus, 'RECOGNIZING');
    var entity = await harness.store.getEntity(
      SyncScopes.userData,
      'mistake',
      uploaded.id,
    );
    expect(entity?.syncStatus, LocalSyncStatus.pending);
    final pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending.single.op, SyncOps.create);
    expect(pending.single.payload?['content']?['images'], [
      harness.api.stsResponse.objectKey,
    ]);
    expect(harness.localChangeCalls, 1);
    expect(harness.api.pushedMutations, isEmpty);

    harness.api.ocrResponses.addAll([
      _remoteMistake(uploaded.id, status: 'RECOGNIZING'),
      _remoteMistake(uploaded.id),
    ]);
    final recognized = await harness.repository.recognizeImageMistake(
      uploaded.id,
    );

    expect(recognized.content.stemText, '识别题干');
    expect(harness.api.getMistakeCalls, 2);
    expect(sleeps, [const Duration(seconds: 2)]);
    await Future<void>.delayed(Duration.zero);
    expect(recognitionEvents.single.id, uploaded.id);
    expect(recognitionEvents.single.content.stemText, '识别题干');
    expect(recognitionEvents.single.content.answer, '识别答案');
    expect(recognitionEvents.single.content.analysis, '识别解析');
    expect(harness.api.pushedMutations.single.op, SyncOps.create);
    expect(await harness.store.pendingMutations(SyncScopes.userData), isEmpty);
    entity = await harness.store.getEntity(
      SyncScopes.userData,
      'mistake',
      uploaded.id,
    );
    expect(entity?.syncStatus, LocalSyncStatus.synced);
    local = (await harness.store.fetchMistakes()).single;
    expect(local.ocrStatus, 'DONE');
    expect(local.content.stemText, '识别题干');
  });

  test('OCR FAILED 会落本地终态并返回明确错误', () async {
    final harness = AppWidgetHarness(sleeper: (_) async {});
    final uploaded = await _upload(harness);
    harness.api.ocrResponses.add(_remoteMistake(uploaded.id, status: 'FAILED'));

    await expectLater(
      harness.repository.recognizeImageMistake(uploaded.id),
      throwsA(
        isA<ImageOcrException>().having(
          (error) => error.message,
          'message',
          contains('识别失败'),
        ),
      ),
    );

    final local = (await harness.store.fetchMistakes()).single;
    expect(local.ocrStatus, 'FAILED');
    expect(harness.api.getMistakeCalls, 1);
  });

  test('OCR 轮询超时是有界的', () async {
    final harness = AppWidgetHarness(sleeper: (_) async {});
    final uploaded = await _upload(harness);

    await expectLater(
      harness.repository.recognizeImageMistake(
        uploaded.id,
        timeout: Duration.zero,
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(harness.api.getMistakeCalls, 1);
  });

  test('取消会中断 OCR 等待且不继续读取服务端', () async {
    final sleepStarted = Completer<void>();
    final unfinishedSleep = Completer<void>();
    final harness = AppWidgetHarness(
      sleeper: (_) {
        if (!sleepStarted.isCompleted) {
          sleepStarted.complete();
        }
        return unfinishedSleep.future;
      },
    );
    final uploaded = await _upload(harness);
    final cancelToken = CancelToken();

    final recognition = harness.repository.recognizeImageMistake(
      uploaded.id,
      cancelToken: cancelToken,
    );
    await sleepStarted.future;
    cancelToken.cancel('测试取消');

    await expectLater(recognition, throwsA(isA<ImageOcrException>()));
    expect(harness.api.getMistakeCalls, 1);
  });

  test('确认发送完整 content 和去重 kp_ids，学科难度通过 update mutation 收尾', () async {
    final harness = AppWidgetHarness(sleeper: (_) async {});
    final recognized = await _uploadAndRecognize(harness);
    final content = recognized.content.copyWith(
      stemText: '修正后的题干',
      answer: '42',
      analysis: '完整解析',
      myAnswer: '40',
      noteImages: ['note/1.png'],
    );

    final confirmed = await harness.repository.confirmImageMistake(
      recognized,
      content: content,
      subjectId: 2,
      difficulty: 5,
      kpIds: [21, 21, 22],
    );

    expect(harness.api.lastConfirmAccepted, isTrue);
    expect(harness.api.lastConfirmContent?.toJson(), content.toJson());
    expect(harness.api.lastConfirmContent?.images, isNotEmpty);
    expect(harness.api.lastConfirmContent?.noteImages, ['note/1.png']);
    expect(harness.api.lastConfirmKpIds, [21, 22]);
    expect(confirmed?.subjectId, 2);
    expect(confirmed?.difficulty, 5);
    expect(confirmed?.content.toJson(), content.toJson());
    final pending = await harness.store.pendingMutations(SyncScopes.userData);
    expect(pending, hasLength(1));
    expect(pending.single.op, SyncOps.update);
    expect(pending.single.payload?['subject_id'], 2);
    expect(pending.single.payload?['difficulty'], 5);
    expect(pending.single.payload?['content'], content.toJson());
    expect(pending.single.payload?['kp_ids'], [21, 22]);
  });

  test('放弃识别忽略稀疏响应，按远端删除收尾且不制造删除 mutation', () async {
    final harness = AppWidgetHarness(sleeper: (_) async {});
    final recognized = await _uploadAndRecognize(harness);
    harness.api.confirmResponse = Mistake(id: recognized.id);
    await harness.store.clearScope(SyncScopes.catalog);
    final content = recognized.content.copyWith(stemText: '不应回写稀疏内容');

    final result = await harness.repository.confirmImageMistake(
      recognized,
      content: content,
      subjectId: 1,
      difficulty: 3,
      kpIds: [11],
      accepted: false,
    );

    expect(result, isNull);
    expect(harness.api.lastConfirmAccepted, isFalse);
    expect(harness.api.lastConfirmContent?.toJson(), content.toJson());
    expect(harness.api.lastConfirmKpIds, [11]);
    expect(await harness.store.fetchMistakes(), isEmpty);
    expect(await harness.store.pendingMutations(SyncScopes.userData), isEmpty);
    expect(
      harness.api.pushedMutations.where(
        (mutation) => mutation.op == SyncOps.delete,
      ),
      isEmpty,
    );
  });

  test('OCR 命中重复题时删除候选并保留服务端既有错题', () async {
    final harness = AppWidgetHarness(sleeper: (_) async {});
    await _seedCatalog(harness);
    final existing = Mistake(
      id: 'existing-mistake',
      subjectId: 1,
      content: const MistakeContent(stemText: '既有题干', answer: '既有答案'),
      ocrStatus: 'DONE',
      source: 'MANUAL',
      difficulty: 3,
      createdAt: testNow,
      updatedAt: testNow,
    );
    await harness.store.applyChanges(SyncScopes.userData, [
      PullChange(
        syncSeq: 1,
        entityType: 'mistake',
        entityId: existing.id,
        op: SyncOps.upsert,
        updatedAt: testNow,
        payload: existing.toJson(),
      ),
    ], 1);
    final recognized = await _uploadAndRecognize(harness);
    harness.api.confirmResponse = existing;

    final result = await harness.repository.confirmImageMistake(
      recognized,
      content: recognized.content.copyWith(stemText: ' 既有\n题干 '),
      subjectId: 1,
      difficulty: 3,
    );

    expect(result?.id, existing.id);
    expect(result?.content.stemText, '既有题干');
    final stored = await harness.store.fetchMistakes();
    expect(stored.map((item) => item.id), [existing.id]);
    expect(stored.single.content.stemText, '既有题干');
    expect(await harness.store.pendingMutations(SyncScopes.userData), isEmpty);
  });

  test('图片上传失败不会留下本地错题或 mutation', () async {
    final harness = AppWidgetHarness();
    await _seedCatalog(harness);
    harness.api.uploadError = StateError('upload failed');

    await expectLater(
      harness.repository.createImageMistake(_capturedImage(), subjectId: 1),
      throwsA(isA<StateError>()),
    );

    expect(await harness.store.fetchMistakes(), isEmpty);
    expect(await harness.store.pendingMutations(SyncScopes.userData), isEmpty);
  });
}

CapturedImage _capturedImage() {
  return CapturedImage(
    bytes: Uint8List.fromList([9, 8, 7, 6]),
    fileName: 'question.jpg',
    fileExtension: 'jpg',
    mimeType: 'image/jpeg',
    width: 20,
    height: 10,
    originalByteLength: 4,
  );
}

Mistake _remoteMistake(String id, {String status = 'DONE'}) {
  return Mistake(
    id: id,
    subjectId: 1,
    content: const MistakeContent(
      stemText: '识别题干',
      stemLatex: 'x+1',
      images: ['user-1/2026-10/image.jpg'],
      answer: '识别答案',
      analysis: '识别解析',
    ),
    ocrStatus: status,
    source: 'capture',
    difficulty: 3,
    kpIds: [11],
    createdAt: testNow,
    updatedAt: testNow,
  );
}

Future<void> _seedCatalog(AppWidgetHarness harness) async {
  await harness.store.applyChanges(SyncScopes.catalog, [
    for (final id in [1, 2])
      PullChange(
        syncSeq: id,
        entityType: 'subject',
        entityId: '$id',
        op: SyncOps.upsert,
        payload: {'id': id, 'name': '学科 $id'},
      ),
    for (final id in [11, 21, 22])
      PullChange(
        syncSeq: id,
        entityType: 'knowledge_point',
        entityId: '$id',
        op: SyncOps.upsert,
        payload: {'id': id, 'subject_id': id == 11 ? 1 : 2, 'name': '知识点 $id'},
      ),
  ], 22);
}

Future<Mistake> _upload(AppWidgetHarness harness) async {
  await _seedCatalog(harness);
  return harness.repository.createImageMistake(
    _capturedImage(),
    subjectId: 1,
    difficulty: 3,
  );
}

Future<Mistake> _uploadAndRecognize(AppWidgetHarness harness) async {
  final uploaded = await _upload(harness);
  harness.api.ocrResponses.add(_remoteMistake(uploaded.id));
  return harness.repository.recognizeImageMistake(uploaded.id);
}
