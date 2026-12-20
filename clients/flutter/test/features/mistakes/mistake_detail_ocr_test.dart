import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:exercitare/core/models/catalog.dart';
import 'package:exercitare/core/models/mistake.dart';
import 'package:exercitare/core/models/sync.dart';
import 'package:exercitare/features/mistakes/mistake_detail_page.dart';
import 'package:exercitare/shared/app_controller.dart';

import '../test_doubles.dart';

void main() {
  testWidgets('OCR 完成事件自动刷新当前错题的题干答案和解析', (tester) async {
    final harness = AppWidgetHarness(sleeper: (_) async {});
    await _seedCatalog(harness);
    final uploaded = await harness.repository.createImageMistake(
      testCapturedImage(),
      subjectId: 1,
    );
    final controller = AppController(harness.repository);
    addTearDown(controller.dispose);
    addTearDown(harness.repository.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(
          controller: controller,
          repository: harness.repository,
          imageCaptureService: FakeImageCaptureService(),
          exportLinkOpener: (_) async => false,
          child: MistakeDetailPage(
            mistake: uploaded,
            subjects: const [Subject(id: 1, name: '数学')],
            knowledgePoints: const [],
            tags: const [],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('识别题干'), findsNothing);
    expect(find.text('识别答案'), findsNothing);

    harness.api.ocrResponses.add(
      Mistake(
        id: uploaded.id,
        subjectId: 1,
        content: const MistakeContent(
          stemText: '识别题干',
          answer: '识别答案',
          analysis: '识别解析',
        ),
        ocrStatus: 'DONE',
      ),
    );
    final recognition = harness.repository.recognizeImageMistake(uploaded.id);
    await tester.pump();
    await recognition;
    await tester.pump();

    expect(find.byKey(const ValueKey('mistakeDetailStem')), findsOneWidget);
    expect(find.text('识别题干'), findsOneWidget);
    expect(find.text('识别答案'), findsOneWidget);
    expect(find.text('识别解析'), findsOneWidget);
    expect(find.text('DONE'), findsOneWidget);
  });
}

Future<void> _seedCatalog(AppWidgetHarness harness) async {
  await harness.store.applyChanges(SyncScopes.catalog, [
    PullChange(
      syncSeq: 1,
      entityType: 'subject',
      entityId: '1',
      op: SyncOps.upsert,
      payload: {'id': 1, 'name': '数学'},
    ),
  ], 1);
}
