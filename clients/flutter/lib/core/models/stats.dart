import 'catalog.dart';
import 'json_utils.dart';

abstract final class StatsRange {
  static const String week = 'week';
  static const String month = 'month';
  static const String quarter = 'quarter';

  static const List<String> values = [week, month, quarter];
}

class StatsFilter {
  const StatsFilter({this.subjectId = 0, this.range = StatsRange.week});

  final int subjectId;
  final String range;
}

class StatsOverview {
  const StatsOverview({
    this.totalMistakes = 0,
    this.masteredCount = 0,
    this.masteryRate = 0,
    this.streakDays = 0,
    this.weekNewCount = 0,
    this.weekReviewCount = 0,
  });

  factory StatsOverview.fromJson(JsonObject json) {
    return StatsOverview(
      totalMistakes: jsonInt(json, 'total_mistakes'),
      masteredCount: jsonInt(json, 'mastered_count'),
      masteryRate: jsonDouble(json, 'mastery_rate'),
      streakDays: jsonInt(json, 'streak_days'),
      weekNewCount: jsonInt(json, 'week_new_count'),
      weekReviewCount: jsonInt(json, 'week_review_count'),
    );
  }

  final int totalMistakes;
  final int masteredCount;
  final double masteryRate;
  final int streakDays;
  final int weekNewCount;
  final int weekReviewCount;
}

class WeaknessItem {
  const WeaknessItem({
    required this.kp,
    this.mistakeCount = 0,
    this.unmasteredCount = 0,
    this.totalLapses = 0,
    this.weaknessScore = 0,
  });

  factory WeaknessItem.fromJson(JsonObject json) {
    return WeaknessItem(
      kp: KnowledgePoint.fromJson(asJsonObject(json['kp'])),
      mistakeCount: jsonInt(json, 'mistake_count'),
      unmasteredCount: jsonInt(json, 'unmastered_count'),
      totalLapses: jsonInt(json, 'total_lapses'),
      weaknessScore: jsonDouble(json, 'weakness_score'),
    );
  }

  final KnowledgePoint kp;
  final int mistakeCount;
  final int unmasteredCount;
  final int totalLapses;
  final double weaknessScore;
}

class TrendPoint {
  const TrendPoint({
    this.date = '',
    this.newMistakes = 0,
    this.reviewed = 0,
    this.mastered = 0,
  });

  factory TrendPoint.fromJson(JsonObject json) {
    return TrendPoint(
      date: jsonString(json, 'date'),
      newMistakes: jsonInt(json, 'new_mistakes'),
      reviewed: jsonInt(json, 'reviewed'),
      mastered: jsonInt(json, 'mastered'),
    );
  }

  final String date;
  final int newMistakes;
  final int reviewed;
  final int mastered;
}

class StatsSnapshot {
  const StatsSnapshot({
    required this.overview,
    this.weakness = const <WeaknessItem>[],
    this.trend = const <TrendPoint>[],
  });

  final StatsOverview overview;
  final List<WeaknessItem> weakness;
  final List<TrendPoint> trend;
}
