import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:math_mistakes/features/export/pdf_preview_services.dart';
import 'package:pdf/widgets.dart' as pw;

/// Builds a real multi-page PDF so header/size validation runs on genuine
/// bytes instead of a hand-written stub.
Future<Uint8List> buildFixturePdf({int pages = 2}) async {
  final doc = pw.Document();
  for (var i = 0; i < pages; i++) {
    doc.addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('page $i'))));
  }
  return doc.save();
}

final Uint8List _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

class FakePdfPreviewServices implements PdfPreviewServices {
  FakePdfPreviewServices({this.pageCount = 2, this.rasterError});

  final int pageCount;
  final Object? rasterError;
  final List<Uint8List> printed = [];
  final List<String> shared = [];
  Object? printError;

  @override
  Stream<PdfPreviewPageImage> rasterize(Uint8List pdf, {double dpi = 144}) {
    final error = rasterError;
    if (error != null) {
      return Stream<PdfPreviewPageImage>.error(error);
    }
    return Stream.fromIterable([
      for (var i = 0; i < pageCount; i++)
        PdfPreviewPageImage(
          width: 595,
          height: 842,
          image: MemoryImage(_onePixelPng),
        ),
    ]);
  }

  @override
  Future<bool> printPdf(Uint8List pdf, {required String jobName}) async {
    final error = printError;
    if (error != null) {
      throw error;
    }
    printed.add(pdf);
    return true;
  }

  @override
  Future<bool> sharePdf(Uint8List pdf, {required String fileName}) async {
    shared.add(fileName);
    return true;
  }
}
