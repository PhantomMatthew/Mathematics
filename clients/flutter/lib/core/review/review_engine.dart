import '../models/review.dart';

abstract final class ReviewEngine {
  static const double initialIntervalDays = 1.0;
  static const double initialEaseFactor = 2.5;
  static const double fuzzyFactor = 1.2;
  static const double fuzzyCapDays = 7.0;
  static const double forgotIntervalDays = 1.0;
  static const int masteredThreshold = 3;
  static const int secondsPerDay = 86400;

  static ReviewState initial() {
    return const ReviewState(
      intervalDays: initialIntervalDays,
      easeFactor: initialEaseFactor,
      mastery: Mastery.unmastered,
    );
  }

  static double roundTenth(double value) {
    final scaled = value * 10;
    final rounded = scaled.isNegative
        ? (scaled - 0.5).ceil()
        : (scaled + 0.5).floor();
    return rounded / 10;
  }

  static ReviewState schedule(ReviewState state, String grade) {
    switch (grade) {
      case Grade.remembered:
        final consecutive = state.consecutiveRemembered + 1;
        return state.copyWith(
          intervalDays: roundTenth(state.intervalDays * state.easeFactor),
          reviewCount: state.reviewCount + 1,
          consecutiveRemembered: consecutive,
          mastery: consecutive >= masteredThreshold
              ? Mastery.mastered
              : Mastery.reviewing,
        );
      case Grade.fuzzy:
        final interval = roundTenth(state.intervalDays * fuzzyFactor);
        return state.copyWith(
          intervalDays: interval > fuzzyCapDays ? fuzzyCapDays : interval,
          reviewCount: state.reviewCount + 1,
          consecutiveRemembered: 0,
        );
      case Grade.forgot:
        return state.copyWith(
          intervalDays: forgotIntervalDays,
          reviewCount: state.reviewCount + 1,
          lapseCount: state.lapseCount + 1,
          consecutiveRemembered: 0,
          mastery: _demote(state.mastery),
        );
      default:
        return state;
    }
  }

  static DateTime nextReviewAt(ReviewState state, DateTime reviewedAt) {
    final offsetSeconds = (state.intervalDays * secondsPerDay).round();
    return reviewedAt.toUtc().add(Duration(seconds: offsetSeconds));
  }

  static String _demote(String mastery) {
    return mastery == Mastery.mastered ? Mastery.reviewing : Mastery.unmastered;
  }
}
