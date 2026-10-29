import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/export.dart';

import '../features/test_doubles.dart';

void main() {
  test('空筛选为空，完整筛选保留 snake_case', () {
    const empty = ExportFilters();
    const full = ExportFilters(
      subjectId: 1,
      kpIds: [11, 11, 12],
      mastery: [ExportMastery.mastered],
      dateFrom: ' 2026-10-01 ',
      dateTo: '2026-10-26',
    );

    expect(empty.isEmpty, isTrue);
    expect(empty.toJson(), isEmpty);
    expect(full.toJson(), {
      'subject_id': 1,
      'kp_ids': [11, 12],
      'mastery': ['MASTERED'],
      'date_from': '2026-10-01',
      'date_to': '2026-10-26',
    });
  });

  test('日期和筛选输入校验覆盖非法日期及起止倒置', () {
    CreateExportRequest request({String from = '', String to = ''}) {
      return CreateExportRequest(
        type: ExportType.workbook,
        filters: ExportFilters(dateFrom: from, dateTo: to),
      );
    }

    expect(validateExportRequest(request()), isNull);
    expect(validateExportRequest(request(from: '2026-02-29')), isNotNull);
    expect(validateExportRequest(request(from: '2026-10-1')), isNotNull);
    expect(
      validateExportRequest(request(from: '2026-10-26', to: '2026-10-01')),
      isNotNull,
    );
    expect(
      validateExportRequest(request(from: '2024-02-29', to: '2024-03-01')),
      isNull,
    );
  });

  test('repository 拒绝非法请求，合法请求透传 API', () async {
    final harness = AppWidgetHarness();
    const invalid = CreateExportRequest(
      type: ExportType.workbook,
      filters: ExportFilters(dateFrom: 'not-a-date'),
    );
    const valid = CreateExportRequest(type: ExportType.retestPaper);

    await expectLater(
      harness.repository.exports.createExport(invalid),
      throwsA(isA<ArgumentError>()),
    );
    expect(harness.api.createExportCalls, 0);
    final response = await harness.repository.exports.createExport(valid);
    expect(response.exportId, 'export-1');
    expect(harness.api.createExportCalls, 1);
    expect(harness.api.lastCreateExportRequest, same(valid));
  });
}
