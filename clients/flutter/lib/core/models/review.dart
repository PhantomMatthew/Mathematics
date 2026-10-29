import 'json_utils.dart';

abstract final class Grade {
  static const String forgot = 'FORGOT';
  static const String fuzzy = 'FUZZY';
  static const String remembered = 'REMEMBERED';

  static const List<String> values = <String>[forgot, fuzzy, remembered];
}

abstract final class Mastery {
  static const String unmastered = 'UNMASTERED';
  static const String reviewing = 'REVIEWING';
  static const String mastered = 'MASTERED';

  static const List<String> values = <String>[unmastered, reviewing, mastered];
}

class ReviewPlan {
  ReviewPlan({
    required this.id,
    required this.mistakeId,
    DateTime? nextReviewAt,
    this.intervalDays = 1.0,
    this.easeFactor = 2.5,
    this.reviewCount = 0,
    this.lapseCount = 0,
    this.consecutiveRemembered = 0,
    this.mastery = '',
  }) : nextReviewAt = nextReviewAt?.toUtc();

  factory ReviewPlan.fromJson(JsonObject json) {
    return ReviewPlan(
      id: json['id'] as String,
      mistakeId: json['mistake_id'] as String,
      nextReviewAt: parseRfc3339(json['next_review_at']),
      intervalDays: jsonDouble(json, 'interval_days', 1.0),
      easeFactor: jsonDouble(json, 'ease_factor', 2.5),
      reviewCount: jsonInt(json, 'review_count'),
      lapseCount: jsonInt(json, 'lapse_count'),
      consecutiveRemembered: jsonInt(json, 'consecutive_remembered'),
      mastery: jsonString(json, 'mastery'),
    );
  }

  final String id;
  final String mistakeId;
  final DateTime? nextReviewAt;
  final double intervalDays;
  final double easeFactor;
  final int reviewCount;
  final int lapseCount;
  final int consecutiveRemembered;
  final String mastery;

  ReviewPlan copyWith({
    String? id,
    String? mistakeId,
    DateTime? nextReviewAt,
    double? intervalDays,
    double? easeFactor,
    int? reviewCount,
    int? lapseCount,
    int? consecutiveRemembered,
    String? mastery,
  }) {
    return ReviewPlan(
      id: id ?? this.id,
      mistakeId: mistakeId ?? this.mistakeId,
      nextReviewAt: nextReviewAt ?? this.nextReviewAt,
      intervalDays: intervalDays ?? this.intervalDays,
      easeFactor: easeFactor ?? this.easeFactor,
      reviewCount: reviewCount ?? this.reviewCount,
      lapseCount: lapseCount ?? this.lapseCount,
      consecutiveRemembered:
          consecutiveRemembered ?? this.consecutiveRemembered,
      mastery: mastery ?? this.mastery,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'id': id,
      'mistake_id': mistakeId,
      'next_review_at': formatRfc3339(nextReviewAt),
      'interval_days': intervalDays,
      'ease_factor': easeFactor,
      'review_count': reviewCount,
      'lapse_count': lapseCount,
      'consecutive_remembered': consecutiveRemembered,
      'mastery': mastery,
    };
  }
}

class ReviewLog {
  ReviewLog({
    required this.id,
    required this.planId,
    required this.mistakeId,
    required this.grade,
    this.durationMs = 0,
    DateTime? reviewedAt,
  }) : reviewedAt = reviewedAt?.toUtc();

  factory ReviewLog.fromJson(JsonObject json) {
    return ReviewLog(
      id: json['id'] as String,
      planId: json['plan_id'] as String,
      mistakeId: json['mistake_id'] as String,
      grade: json['grade'] as String,
      durationMs: jsonInt(json, 'duration_ms'),
      reviewedAt: parseRfc3339(json['reviewed_at']),
    );
  }

  final String id;
  final String planId;
  final String mistakeId;
  final String grade;
  final int durationMs;
  final DateTime? reviewedAt;

  ReviewLog copyWith({
    String? id,
    String? planId,
    String? mistakeId,
    String? grade,
    int? durationMs,
    DateTime? reviewedAt,
  }) {
    return ReviewLog(
      id: id ?? this.id,
      planId: planId ?? this.planId,
      mistakeId: mistakeId ?? this.mistakeId,
      grade: grade ?? this.grade,
      durationMs: durationMs ?? this.durationMs,
      reviewedAt: reviewedAt ?? this.reviewedAt,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'id': id,
      'plan_id': planId,
      'mistake_id': mistakeId,
      'grade': grade,
      'duration_ms': durationMs,
      'reviewed_at': formatRfc3339(reviewedAt),
    };
  }
}

class ReviewState {
  const ReviewState({
    this.intervalDays = 1.0,
    this.easeFactor = 2.5,
    this.reviewCount = 0,
    this.lapseCount = 0,
    this.consecutiveRemembered = 0,
    this.mastery = Mastery.unmastered,
  });

  factory ReviewState.fromJson(JsonObject json) {
    return ReviewState(
      intervalDays: jsonDouble(json, 'interval_days', 1.0),
      easeFactor: jsonDouble(json, 'ease_factor', 2.5),
      reviewCount: jsonInt(json, 'review_count'),
      lapseCount: jsonInt(json, 'lapse_count'),
      consecutiveRemembered: jsonInt(json, 'consecutive_remembered'),
      mastery: jsonString(json, 'mastery', Mastery.unmastered),
    );
  }

  final double intervalDays;
  final double easeFactor;
  final int reviewCount;
  final int lapseCount;
  final int consecutiveRemembered;
  final String mastery;

  ReviewState copyWith({
    double? intervalDays,
    double? easeFactor,
    int? reviewCount,
    int? lapseCount,
    int? consecutiveRemembered,
    String? mastery,
  }) {
    return ReviewState(
      intervalDays: intervalDays ?? this.intervalDays,
      easeFactor: easeFactor ?? this.easeFactor,
      reviewCount: reviewCount ?? this.reviewCount,
      lapseCount: lapseCount ?? this.lapseCount,
      consecutiveRemembered:
          consecutiveRemembered ?? this.consecutiveRemembered,
      mastery: mastery ?? this.mastery,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'interval_days': intervalDays,
      'ease_factor': easeFactor,
      'review_count': reviewCount,
      'lapse_count': lapseCount,
      'consecutive_remembered': consecutiveRemembered,
      'mastery': mastery,
    };
  }
}
