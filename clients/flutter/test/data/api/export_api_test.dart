import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/export.dart';
import 'package:math_mistakes/data/api/api_client.dart';
import 'package:math_mistakes/data/api/api_models.dart';

import 'stub_http_client_adapter.dart';

ApiClient _client(StubHttpClientAdapter adapter, {List<Duration>? sleeps}) {
  return ApiClient(
    baseUrl: 'http://test',
    deviceId: 'device-1',
    dio: Dio()..httpClientAdapter = adapter,
    maxRetries: 5,
    sleeper: (delay) async => sleeps?.add(delay),
    randomDouble: () => 0.5,
  );
}

void main() {
  test('export REST 按契约创建、分页并读取任务', () async {
    final adapter = StubHttpClientAdapter((request) {
      final path = request.uri.path;
      if (path == '/exports' && request.options.method == 'POST') {
        return jsonResponse({
          'export_id': 'export-1',
          'status': 'PENDING',
        }, status: 202);
      }
      if (path == '/exports') {
        return jsonResponse({
          'items': [
            {
              'id': 'export-1',
              'type': 'WORKBOOK',
              'status': 'DONE',
              'download_url':
                  'https://files.test/export-1.pdf?X-Amz-Signature=abc',
              'page_count': 6,
              'created_at': '2026-10-26T08:00:00Z',
            },
          ],
          'next_cursor': 'next-page',
          'has_more': true,
        });
      }
      if (path == '/exports/export-1') {
        return jsonResponse({
          'id': 'export-1',
          'type': 'WORKBOOK',
          'status': 'RENDERING',
        });
      }
      throw StateError('Unexpected ${request.options.method} $path');
    });
    final client = _client(adapter);

    final created = await client.createExport(
      const CreateExportRequest(
        type: ExportType.workbook,
        filters: ExportFilters(
          subjectId: 1,
          kpIds: [11, 11, 12],
          mastery: [ExportMastery.unmastered],
          dateFrom: '2026-10-01',
          dateTo: '2026-10-26',
        ),
        options: ExportOptions(includeAnswers: true, shuffle: false),
      ),
    );
    final page = await client.listExports(cursor: 'old-page', limit: 10);
    final job = await client.getExport('export-1');

    expect(created.exportId, 'export-1');
    expect(page.items.single.downloadUrl, contains('X-Amz-Signature'));
    expect(page.items.single.pageCount, 6);
    expect(page.nextCursor, 'next-page');
    expect(page.hasMore, isTrue);
    expect(job.status, ExportStatus.rendering);
    expect(adapter.requests[0].jsonBody, {
      'type': 'WORKBOOK',
      'filters': {
        'subject_id': 1,
        'kp_ids': [11, 12],
        'mastery': ['UNMASTERED'],
        'date_from': '2026-10-01',
        'date_to': '2026-10-26',
      },
      'options': {'include_answers': true, 'shuffle': false},
    });
    expect(adapter.requests[1].uri.queryParameters['cursor'], 'old-page');
    expect(adapter.requests[1].uri.queryParameters['limit'], '10');
  });

  test('空筛选省略 filters，非幂等创建不使用长重试预算', () async {
    final sleeps = <Duration>[];
    var calls = 0;
    final adapter = StubHttpClientAdapter((request) {
      calls += 1;
      if (calls == 1) {
        return jsonResponse({
          'export_id': 'export-empty',
          'status': 'PENDING',
        }, status: 202);
      }
      return jsonResponse({
        'code': 'UNAVAILABLE',
        'message': 'down',
      }, status: 503);
    });
    final client = _client(adapter, sleeps: sleeps);

    await client.createExport(
      const CreateExportRequest(type: ExportType.retestPaper),
    );
    expect(adapter.requests.single.jsonBody, {
      'type': 'RETEST_PAPER',
      'options': {'include_answers': false, 'shuffle': true},
    });

    await expectLater(
      client.createExport(const CreateExportRequest(type: ExportType.workbook)),
      throwsA(isA<ApiHttpException>()),
    );
    expect(calls, 2);
    expect(sleeps, isEmpty);
  });
}
