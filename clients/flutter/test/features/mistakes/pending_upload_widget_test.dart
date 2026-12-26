import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:exercitare/app.dart';
import 'package:exercitare/core/models/sync.dart';
import 'package:exercitare/core/upload/pending_upload.dart';

import '../test_doubles.dart';

void main() {
  testWidgets('错题列表显示待上传/失败可重试状态，可重试和取消', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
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
    final first = await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    final second = await harness.repository.enqueueImageUpload(
      testCapturedImage(),
      subjectId: 1,
    );
    final failed = (await harness.repository.fetchPendingUploads()).firstWhere(
      (item) => item.id == second.id,
    );
    await harness.store.savePendingUpload(
      failed.copyWith(state: PendingUploadState.failed, lastError: '网络异常'),
    );

    await tester.pumpWidget(ExercitareApp(repository: harness.repository));
    await tester.pumpAndSettle();
    await openExercitareSection(tester, 'mistakes');

    expect(
      tester
          .widget<Text>(find.byKey(ValueKey('pendingUploadStatus_${first.id}')))
          .data,
      '待上传',
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(ValueKey('pendingUploadStatus_${second.id}')),
          )
          .data,
      '失败可重试',
    );
    expect(find.text('网络异常'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics && widget.properties.label == '图片上传状态：失败可重试',
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(ValueKey('retryPendingUpload_${second.id}')));
    await tester.pumpAndSettle();
    final retried = (await harness.repository.fetchPendingUploads()).firstWhere(
      (item) => item.id == second.id,
    );
    expect(retried.state, PendingUploadState.queued);

    await tester.tap(find.byKey(ValueKey('cancelPendingUpload_${first.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirmCancelPendingUpload')));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('mistakeCard_${first.id}')), findsNothing);
    expect(await harness.repository.fetchPendingUploads(), hasLength(1));
    expect(harness.uploadFiles.files, hasLength(1));
  });
}
