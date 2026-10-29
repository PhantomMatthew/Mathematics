import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/export.dart';

import '../test_doubles.dart';
import 'pdf_fixture.dart';

void main() {
  testWidgets('创建导出传递选项，提交中忽略重复点击', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    final pending = Completer<CreateExportResponse>();
    harness.api.createExportHandler = (_) => pending.future;
    await _pumpApp(tester, harness);
    await tester.tap(find.text('导出'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('createExportButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('exportShuffleSwitch')));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('submitCreateExportButton')));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('submitCreateExportButton')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(harness.api.createExportCalls, 1);
    expect(harness.api.lastCreateExportRequest?.type, ExportType.workbook);
    expect(harness.api.lastCreateExportRequest?.options.shuffle, isFalse);
    expect(harness.api.lastCreateExportRequest?.filters.isEmpty, isTrue);

    pending.complete(
      const CreateExportResponse(
        exportId: 'export-1',
        status: ExportStatus.pending,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('暂无导出记录，点击右下角新建导出'), findsOneWidget);
  });

  testWidgets('活动任务按 2.5 秒轮询，DONE 后停止并打开预签名链接', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    var calls = 0;
    harness.api.listExportsHandler = (cursor, limit) async {
      calls += 1;
      return ExportJobPage(
        items: [
          ExportJob(
            id: 'export-1',
            type: ExportType.workbook,
            status: calls == 1 ? ExportStatus.pending : ExportStatus.done,
            downloadUrl: 'https://files.test/export-1.pdf?X-Amz-Signature=abc',
            pageCount: 6,
          ),
        ],
      );
    };
    final opened = <Uri>[];
    await tester.pumpWidget(
      MathApp(
        repository: harness.repository,
        pdfPreviewServices: FakePdfPreviewServices(),
        exportLinkOpener: (uri) async {
          opened.add(uri);
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出'));
    await tester.pumpAndSettle();
    expect(calls, 1);

    await tester.pump(const Duration(milliseconds: 2600));
    await tester.pump();
    expect(calls, 2);
    expect(find.byKey(const ValueKey('openExport_export-1')), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(calls, 2);

    final pdf = await tester.runAsync(buildFixturePdf);
    harness.api.downloadExportHandler = (_) async => pdf!;
    await tester.tap(find.byKey(const ValueKey('openExport_export-1')));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    expect(harness.api.downloadedExportUris.single.queryParameters, {
      'X-Amz-Signature': 'abc',
    });
    expect(find.byKey(const ValueKey('pdfPage_0')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('pdfOpenExternalButton')));
    await tester.pump();
    expect(opened.single.scheme, 'https');
    expect(opened.single.queryParameters['X-Amz-Signature'], 'abc');
  });

  testWidgets('local-dev 文件路径仅显示文本，不调用系统打开器', (tester) async {
    _useSurface(tester);
    final harness = AppWidgetHarness();
    harness.api.exportJobPage = ExportJobPage(
      items: [
        ExportJob(
          id: 'export-local',
          type: ExportType.retestPaper,
          status: ExportStatus.done,
          downloadUrl: 'exports/local-sample.pdf',
        ),
      ],
    );
    var openCalls = 0;
    await tester.pumpWidget(
      MathApp(
        repository: harness.repository,
        exportLinkOpener: (_) async {
          openCalls += 1;
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出'));
    await tester.pumpAndSettle();

    expect(find.text('服务器本地文件：exports/local-sample.pdf'), findsOneWidget);
    expect(find.byKey(const ValueKey('openExport_export-local')), findsNothing);
    expect(openCalls, 0);
  });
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
