import 'package:math_mistakes/core/models/json_utils.dart';

const int maxTagsPerUser = 50;
const int maxTagsPerMistake = 10;
const int maxTagNameLength = 20;
const int maxBatchSize = 100;
const int maxSearchQueryLength = 50;

const Map<String, String> tagErrorMessages = {
  'TAG_NAME_INVALID': '标签名称需为 1–20 个字符，且不能包含控制字符或零宽字符',
  'TAG_READONLY': '系统预置标签为只读，不能修改或删除',
  'TAG_NOT_FOUND': '标签不存在或已被删除',
  'TAG_NAME_DUPLICATE': '已有同名标签（不区分大小写）',
  'TAG_LIMIT_EXCEEDED': '标签数量已达上限（50 个）',
  'TAG_LIMIT_PER_MISTAKE': '每道错题最多添加 10 个标签',
  'BATCH_TOO_LARGE': '一次最多批量操作 100 道错题',
  'VALIDATION_FAILED': '提交的内容不符合要求，请检查后重试',
};

/// Local counterpart of the backend's tag/batch error codes (SYNC_PROTOCOL §12).
class TagException implements Exception {
  const TagException(this.code, [this.message = '']);

  final String code;
  final String message;

  String get displayMessage =>
      message.isNotEmpty ? message : tagErrorMessages[code] ?? code;

  @override
  String toString() =>
      'TagException($code${message.isEmpty ? '' : ': $message'})';
}

final RegExp _forbiddenTagChars = RegExp(
  r'[\u0000-\u001F\u007F-\u009F\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\u061C\uFEFF]',
);

/// Trims and validates a tag name exactly like the server: 1..20 characters,
/// no control, zero-width or bidi-control characters.
String normalizeTagName(String name) {
  final normalized = name.trim();
  final length = normalized.runes.length;
  if (length < 1 ||
      length > maxTagNameLength ||
      _forbiddenTagChars.hasMatch(normalized)) {
    throw const TagException('TAG_NAME_INVALID');
  }
  return normalized;
}

enum BatchAction {
  addTag('add_tag'),
  removeTag('remove_tag'),
  archive('archive'),
  unarchive('unarchive'),
  delete('delete');

  const BatchAction(this.wire);

  final String wire;
}

abstract final class BatchStatus {
  static const ok = 'ok';
  static const notFound = 'not_found';
  static const error = 'error';
}

class BatchItemResult {
  const BatchItemResult({
    required this.id,
    required this.status,
    this.changed = false,
    this.code = '',
    this.message = '',
    this.syncSeq,
  });

  factory BatchItemResult.fromJson(JsonObject json) {
    return BatchItemResult(
      id: jsonString(json, 'id'),
      status: jsonString(json, 'status', BatchStatus.error),
      changed: jsonBool(json, 'changed'),
      code: jsonString(json, 'code'),
      message: jsonString(json, 'message'),
      syncSeq: tryJsonInt(json['sync_seq']),
    );
  }

  final String id;
  final String status;
  final bool changed;
  final String code;
  final String message;
  final int? syncSeq;

  bool get succeeded => status == BatchStatus.ok;
}

class BatchOutcome {
  const BatchOutcome(this.results);

  /// Parses POST /mistakes/batch; a partial success is still a 200.
  factory BatchOutcome.fromJson(JsonObject json) {
    return BatchOutcome(
      List.unmodifiable(
        jsonList(
          json,
          'results',
        ).map((value) => BatchItemResult.fromJson(asJsonObject(value))),
      ),
    );
  }

  final List<BatchItemResult> results;

  int get succeeded => results.where((item) => item.succeeded).length;
  int get failed => results.length - succeeded;
  List<String> get failedIds => [
    for (final item in results)
      if (!item.succeeded) item.id,
  ];
}
