import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:printing/printing.dart';

class PdfPreviewPageImage {
  const PdfPreviewPageImage({
    required this.width,
    required this.height,
    required this.image,
  });

  final int width;
  final int height;
  final ImageProvider image;

  double get aspectRatio => height == 0 ? 1 : width / height;
}

/// Platform seam for rasterising, printing and sharing PDFs so the preview
/// page stays testable without native plugins.
abstract interface class PdfPreviewServices {
  /// Rasterises pages in order; pages stream in so the first one shows early.
  Stream<PdfPreviewPageImage> rasterize(Uint8List pdf, {double dpi});

  /// Opens the platform print dialog. Returns false if the user cancelled.
  Future<bool> printPdf(Uint8List pdf, {required String jobName});

  /// Opens the platform share/save sheet.
  Future<bool> sharePdf(Uint8List pdf, {required String fileName});
}

class PlatformPdfPreviewServices implements PdfPreviewServices {
  const PlatformPdfPreviewServices();

  @override
  Stream<PdfPreviewPageImage> rasterize(Uint8List pdf, {double dpi = 144}) {
    return Printing.raster(pdf, dpi: dpi).map(
      (raster) => PdfPreviewPageImage(
        width: raster.width,
        height: raster.height,
        image: PdfRasterImage(raster),
      ),
    );
  }

  @override
  Future<bool> printPdf(Uint8List pdf, {required String jobName}) {
    return Printing.layoutPdf(onLayout: (_) async => pdf, name: jobName);
  }

  @override
  Future<bool> sharePdf(Uint8List pdf, {required String fileName}) {
    return Printing.sharePdf(bytes: pdf, filename: fileName);
  }
}
