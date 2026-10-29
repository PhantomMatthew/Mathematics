import 'json_utils.dart';

abstract final class ExportType {
  static const String workbook = 'WORKBOOK';
  static const String retestPaper = 'RETEST_PAPER';

  static const List<String> values = [workbook, retestPaper];
}

abstract final class ExportStatus {
  static const String pending = 'PENDING';
  static const String rendering = 'RENDERING';
  static const String done = 'DONE';
  static const String failed = 'FAILED';
}

abstract final class ExportMastery {
  static const String unmastered = 'UNMASTERED';
  static const String reviewing = 'REVIEWING';
  static const String mastered = 'MASTERED';

  static const List<String> values = [unmastered, reviewing, mastered];
}

class ExportFilters {
  const ExportFilters({
    this.subjectId,
    this.kpIds = const <int>[],
    this.mastery = const <String>[],
    this.dateFrom = '',
    this.dateTo = '',
  });

  final int? subjectId;
  final List<int> kpIds;
  final List<String> mastery;
  final String dateFrom;
  final String dateTo;

  bool get isEmpty {
    return subjectId == null &&
        kpIds.isEmpty &&
        mastery.isEmpty &&
        dateFrom.trim().isEmpty &&
        dateTo.trim().isEmpty;
  }

  JsonObject toJson() {
    return <String, dynamic>{
      if (subjectId != null) 'subject_id': subjectId,
      if (kpIds.isNotEmpty) 'kp_ids': kpIds.toSet().toList(growable: false),
      if (mastery.isNotEmpty)
        'mastery': mastery.toSet().toList(growable: false),
      if (dateFrom.trim().isNotEmpty) 'date_from': dateFrom.trim(),
      if (dateTo.trim().isNotEmpty) 'date_to': dateTo.trim(),
    };
  }
}

class ExportOptions {
  const ExportOptions({this.includeAnswers = false, this.shuffle = true});

  final bool includeAnswers;
  final bool shuffle;

  JsonObject toJson() => <String, dynamic>{
    'include_answers': includeAnswers,
    'shuffle': shuffle,
  };
}

class CreateExportRequest {
  const CreateExportRequest({
    required this.type,
    this.filters = const ExportFilters(),
    this.options = const ExportOptions(),
  });

  final String type;
  final ExportFilters filters;
  final ExportOptions options;

  JsonObject toJson() => <String, dynamic>{
    'type': type,
    if (!filters.isEmpty) 'filters': filters.toJson(),
    'options': options.toJson(),
  };
}

class CreateExportResponse {
  const CreateExportResponse({required this.exportId, this.status = ''});

  factory CreateExportResponse.fromJson(JsonObject json) {
    return CreateExportResponse(
      exportId: jsonString(json, 'export_id'),
      status: jsonString(json, 'status'),
    );
  }

  final String exportId;
  final String status;
}

class ExportJob {
  ExportJob({
    required this.id,
    this.type = '',
    this.status = '',
    this.downloadUrl,
    this.pageCount,
    DateTime? createdAt,
  }) : createdAt = createdAt?.toUtc();

  factory ExportJob.fromJson(JsonObject json) {
    return ExportJob(
      id: jsonString(json, 'id'),
      type: jsonString(json, 'type'),
      status: jsonString(json, 'status'),
      downloadUrl: json['download_url'] as String?,
      pageCount: tryJsonInt(json['page_count']),
      createdAt: parseRfc3339(json['created_at']),
    );
  }

  final String id;
  final String type;
  final String status;
  final String? downloadUrl;
  final int? pageCount;
  final DateTime? createdAt;

  bool get isActive {
    return status == ExportStatus.pending || status == ExportStatus.rendering;
  }

  bool get isDone => status == ExportStatus.done;
}

class ExportJobPage {
  const ExportJobPage({
    this.items = const <ExportJob>[],
    this.nextCursor = '',
    this.hasMore = false,
  });

  factory ExportJobPage.fromJson(JsonObject json) {
    return ExportJobPage(
      items: jsonList(json, 'items')
          .map((value) => ExportJob.fromJson(asJsonObject(value)))
          .toList(growable: false),
      nextCursor: jsonString(json, 'next_cursor'),
      hasMore: jsonBool(json, 'has_more'),
    );
  }

  final List<ExportJob> items;
  final String nextCursor;
  final bool hasMore;
}

String? validateExportRequest(CreateExportRequest request) {
  if (!ExportType.values.contains(request.type)) {
    return '请选择有效的导出类型';
  }
  final filters = request.filters;
  if (filters.subjectId != null && filters.subjectId! <= 0) {
    return '请选择有效的学科';
  }
  if (filters.kpIds.any((id) => id <= 0)) {
    return '请选择有效的知识点';
  }
  if (filters.mastery.any((value) => !ExportMastery.values.contains(value))) {
    return '请选择有效的掌握度';
  }
  final from = _exportDate(filters.dateFrom);
  final to = _exportDate(filters.dateTo);
  if (filters.dateFrom.trim().isNotEmpty && from == null ||
      filters.dateTo.trim().isNotEmpty && to == null) {
    return '日期格式须为 yyyy-MM-dd';
  }
  if (from != null && to != null && from.isAfter(to)) {
    return '开始日期不能晚于结束日期';
  }
  return null;
}

DateTime? _exportDate(String value) {
  final text = value.trim();
  if (text.isEmpty) {
    return null;
  }
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(text);
  if (match == null) {
    return null;
  }
  final parsed = DateTime.tryParse(text);
  if (parsed == null) {
    return null;
  }
  final valid =
      parsed.year.toString().padLeft(4, '0') == match.group(1) &&
      parsed.month.toString().padLeft(2, '0') == match.group(2) &&
      parsed.day.toString().padLeft(2, '0') == match.group(3);
  return valid ? parsed : null;
}
