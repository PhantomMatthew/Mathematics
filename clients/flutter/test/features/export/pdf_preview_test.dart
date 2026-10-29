import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/core/models/export.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/repository/export_repository.dart';

import '../test_doubles.dart';
import 'pdf_fixture.dart';

ExportJob _job({
  String url = 'https://files.test/export-1.pdf?X-Amz-Signature=a',
}) => ExportJob(
  id: 'export-1',
  type: ExportType.workbook,
  status: ExportStatus.done,
  downloadUrl: url,
  pageCount: 2,
);

void main() {
  group('ExportRepository.downloadPdf', () {
    test('returns real PDF bytes', () async {
      final pdf = await buildFixturePdf();
      final harness = AppWidgetHarness();
      harness.api.downloadExportHandler = (_) async => pdf;
      final bytes = await harness.repository.exports.downloadPdf(_job());
      expect(bytes, pdf);
      expect(harness.api.downloadedExportUris.single.host, 'files.test');
    });

    test('expired link is refreshed once through getExport', () async {
      final pdf = await buildFixturePdf();
      final harness = AppWidgetHarness();
      harness.api.downloadExportHandler = (uri) async {
        if (uri.queryParameters['X-Amz-Signature'] == 'a') {
          throw const ApiHttpException(403, '', 'expired');
        }
        return pdf;
      };
      harness.api.getExportHandler = (id) async =>
          _job(url: 'https://files.test/export-1.pdf?X-Amz-Signature=b');
      final bytes = await harness.repository.exports.downloadPdf(_job());
      expect(bytes, pdf);
      expect(harness.api.getExportCalls, 1);
      expect(harness.api.downloadedExportUris, hasLength(2));
    });

    test('a second rejection is surfaced, not looped', () async {
      final harness = AppWidgetHarness();
      harness.api.downloadExportHandler = (_) async =>
          throw const ApiHttpException(403, '', 'expired');
      harness.api.getExportHandler = (id) async => _job();
      await expectLater(
        harness.repository.exports.downloadPdf(_job()),
        throwsA(isA<ApiHttpException>()),
      );
      expect(harness.api.downloadedExportUris, hasLength(2));
    });

    test(
      'non-link errors are not refreshed; non-PDF bodies are rejected',
      () async {
        final harness = AppWidgetHarness();
        harness.api.downloadExportHandler = (_) async =>
            throw const ApiHttpException(500, '', 'boom');
        await expectLater(
          harness.repository.exports.downloadPdf(_job()),
          throwsA(isA<ApiHttpException>()),
        );
        expect(harness.api.getExportCalls, 0);

        harness.api.downloadExportHandler = (_) async =>
            Uint8List.fromList('<html>login</html>'.codeUnits);
        await expectLater(
          harness.repository.exports.downloadPdf(_job()),
          throwsA(isA<ExportDownloadException>()),
        );
      },
    );
  });

  group('PdfPreviewPage', () {
    Future<(AppWidgetHarness, FakePdfPreviewServices, List<Uri>)> pump(
      WidgetTester tester, {
      FakePdfPreviewServices? services,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 1000);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final harness = AppWidgetHarness();
      harness.api.exportJobPage = ExportJobPage(items: [_job()]);
      final fake = services ?? FakePdfPreviewServices();
      final opened = <Uri>[];
      await tester.pumpWidget(
        MathApp(
          repository: harness.repository,
          pdfPreviewServices: fake,
          exportLinkOpener: (uri) async {
            opened.add(uri);
            return true;
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();
      return (harness, fake, opened);
    }

    testWidgets('下载后渲染页面，缩放、分享、打印、外部打开', (tester) async {
      final pdf = await tester.runAsync(buildFixturePdf);
      final (harness, fake, opened) = await pump(tester);
      harness.api.downloadExportHandler = (_) async => pdf!;

      await tester.tap(find.byKey(const ValueKey('openExport_export-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pdfPage_0')), findsOneWidget);
      expect(find.byKey(const ValueKey('pdfPage_1')), findsOneWidget);
      expect(find.text('共 2 页'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('pdfZoomInButton')));
      await tester.pump();
      final viewer = tester.widget<InteractiveViewer>(
        find.byKey(const ValueKey('pdfViewer')),
      );
      expect(viewer.transformationController!.value.getMaxScaleOnAxis(), 1.25);

      await tester.tap(find.byKey(const ValueKey('pdfShareButton')));
      await tester.pump();
      expect(fake.shared, ['export-export-1.pdf']);

      await tester.tap(find.byKey(const ValueKey('pdfPrintButton')));
      await tester.pump();
      expect(fake.printed.single, pdf);

      await tester.tap(find.byKey(const ValueKey('pdfOpenExternalButton')));
      await tester.pump();
      expect(opened.single.host, 'files.test');
    });

    testWidgets('下载失败显示错误并可重试', (tester) async {
      final pdf = await tester.runAsync(buildFixturePdf);
      final (harness, _, _) = await pump(tester);
      var attempts = 0;
      harness.api.downloadExportHandler = (_) async {
        attempts += 1;
        if (attempts == 1) {
          throw const ApiHttpException(500, '', 'boom');
        }
        return pdf!;
      };
      harness.api.getExportHandler = (_) async => _job();

      await tester.tap(find.byKey(const ValueKey('openExport_export-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pdfDownloadError')), findsOneWidget);
      expect(find.byKey(const ValueKey('pdfShareButton')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('pdfRetryButton')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pdfPage_0')), findsOneWidget);
    });

    testWidgets('打印失败给出提示而不崩溃', (tester) async {
      final pdf = await tester.runAsync(buildFixturePdf);
      final fake = FakePdfPreviewServices()
        ..printError = StateError('no printer');
      final (harness, _, _) = await pump(tester, services: fake);
      harness.api.downloadExportHandler = (_) async => pdf!;
      await tester.tap(find.byKey(const ValueKey('openExport_export-1')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('pdfPrintButton')));
      await tester.pump();
      expect(find.textContaining('无法打印'), findsOneWidget);
    });
  });
}
