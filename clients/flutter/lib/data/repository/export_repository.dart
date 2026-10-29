import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:math_mistakes/core/models/export.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/features/export/export_link_opener.dart';

abstract interface class ExportApi {
  Future<CreateExportResponse> createExport(
    CreateExportRequest request, {
    CancelToken? cancelToken,
  });

  Future<ExportJobPage> listExports({
    String cursor = '',
    int limit = 20,
    CancelToken? cancelToken,
  });

  Future<ExportJob> getExport(String id, {CancelToken? cancelToken});

  Future<Uint8List> downloadExportFile(Uri uri, {CancelToken? cancelToken});
}

class ExportDownloadException implements Exception {
  const ExportDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ExportRepository {
  const ExportRepository(this._api);

  final ExportApi _api;

  Future<CreateExportResponse> createExport(
    CreateExportRequest request, {
    CancelToken? cancelToken,
  }) async {
    final error = validateExportRequest(request);
    if (error != null) {
      throw ArgumentError(error);
    }
    return _api.createExport(request, cancelToken: cancelToken);
  }

  Future<ExportJobPage> listExports({
    String cursor = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) {
    return _api.listExports(
      cursor: cursor,
      limit: limit,
      cancelToken: cancelToken,
    );
  }

  Future<ExportJob> getExport(String id, {CancelToken? cancelToken}) {
    return _api.getExport(id, cancelToken: cancelToken);
  }

  /// Downloads the job's PDF. A rejected link (expired signature, revoked
  /// token, missing object) is refreshed once through [getExport] and retried.
  Future<Uint8List> downloadPdf(
    ExportJob job, {
    CancelToken? cancelToken,
  }) async {
    var uri = exportDownloadUri(job.downloadUrl);
    if (uri == null) {
      throw const ExportDownloadException('导出文件没有可下载的链接');
    }
    try {
      return _requirePdf(
        await _api.downloadExportFile(uri, cancelToken: cancelToken),
      );
    } on ApiHttpException catch (error) {
      if (!_linkRejected(error.statusCode)) {
        rethrow;
      }
      final fresh = await _api.getExport(job.id, cancelToken: cancelToken);
      uri = exportDownloadUri(fresh.downloadUrl);
      if (uri == null || !fresh.isDone) {
        throw const ExportDownloadException('下载链接已过期，导出文件暂不可用');
      }
      return _requirePdf(
        await _api.downloadExportFile(uri, cancelToken: cancelToken),
      );
    }
  }

  static bool _linkRejected(int status) =>
      status == 401 || status == 403 || status == 404 || status == 410;

  static Uint8List _requirePdf(Uint8List bytes) {
    final header = String.fromCharCodes(bytes.take(1024));
    if (!header.contains('%PDF-')) {
      throw const ExportDownloadException('下载内容不是有效的 PDF 文件');
    }
    return bytes;
  }
}
