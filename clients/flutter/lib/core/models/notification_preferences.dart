import 'json_utils.dart';

class QuietHours {
  const QuietHours({
    required this.start,
    required this.end,
    required this.timezone,
  });

  factory QuietHours.fromJson(JsonObject json) {
    return QuietHours(
      start: jsonString(json, 'start'),
      end: jsonString(json, 'end'),
      timezone: jsonString(json, 'timezone'),
    );
  }

  /// "HH:MM" in [timezone].
  final String start;
  final String end;
  final String timezone;

  /// True when the window wraps past midnight (end earlier than start).
  bool get crossesMidnight => end.compareTo(start) < 0;

  JsonObject toJson() => <String, dynamic>{
    'start': start,
    'end': end,
    'timezone': timezone,
  };

  @override
  bool operator ==(Object other) =>
      other is QuietHours &&
      other.start == start &&
      other.end == end &&
      other.timezone == timezone;

  @override
  int get hashCode => Object.hash(start, end, timezone);
}

class NotificationPreferences {
  const NotificationPreferences({
    this.review = true,
    this.assignment = true,
    this.system = true,
    this.quietHours,
    this.updatedAt,
  });

  factory NotificationPreferences.fromJson(JsonObject json) {
    final categories = asJsonObject(json['categories']);
    final quiet = json['quiet_hours'];
    return NotificationPreferences(
      review: jsonBool(categories, 'review', true),
      assignment: jsonBool(categories, 'assignment', true),
      system: jsonBool(categories, 'system', true),
      quietHours: quiet == null
          ? null
          : QuietHours.fromJson(asJsonObject(quiet)),
      updatedAt: parseRfc3339(json['updated_at']),
    );
  }

  final bool review;
  final bool assignment;
  final bool system;
  final QuietHours? quietHours;
  final DateTime? updatedAt;

  NotificationPreferences copyWith({
    bool? review,
    bool? assignment,
    bool? system,
    QuietHours? quietHours,
    bool clearQuietHours = false,
  }) {
    return NotificationPreferences(
      review: review ?? this.review,
      assignment: assignment ?? this.assignment,
      system: system ?? this.system,
      quietHours: clearQuietHours ? null : quietHours ?? this.quietHours,
      updatedAt: updatedAt,
    );
  }

  /// PUT replaces the whole object, so every field is always sent.
  JsonObject toRequestJson() => <String, dynamic>{
    'categories': <String, dynamic>{
      'review': review,
      'assignment': assignment,
      'system': system,
    },
    'quiet_hours': quietHours?.toJson(),
  };
}
