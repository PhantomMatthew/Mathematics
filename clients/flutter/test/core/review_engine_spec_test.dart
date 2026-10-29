import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/json_utils.dart';
import 'package:math_mistakes/core/models/review.dart';
import 'package:math_mistakes/core/review/review_engine.dart';

void main() {
  final spec = asJsonObject(
    jsonDecode(
      File('../../review_algorithm_test_cases.json').readAsStringSync(),
    ),
  );
  final cases = spec['cases'] as List<dynamic>;

  test('loads the canonical review specification', () {
    expect(spec['spec_version'], '1.0');
    expect(cases, hasLength(8));
  });

  for (final rawCase in cases) {
    final testCase = asJsonObject(rawCase);
    final id = testCase['id'] as String;

    test(id, () {
      final steps = testCase['steps'] as List<dynamic>?;
      if (steps != null && steps.isNotEmpty) {
        var state = ReviewState.fromJson(
          asJsonObject(testCase['initial_state']),
        );
        for (var index = 0; index < steps.length; index++) {
          final step = asJsonObject(steps[index]);
          state = ReviewEngine.schedule(state, step['grade'] as String);
          expect(
            state.intervalDays,
            (step['expected_interval'] as num).toDouble(),
            reason: '$id step ${index + 1}: interval_days',
          );
          expect(
            state.mastery,
            step['expected_mastery'],
            reason: '$id step ${index + 1}: mastery',
          );
          expect(
            state.consecutiveRemembered,
            step['expected_consecutive'],
            reason: '$id step ${index + 1}: consecutive_remembered',
          );
        }
        _expectState(state, testCase['final_expected'], '$id final');
        return;
      }

      final input = asJsonObject(testCase['input']);
      final expected = asJsonObject(testCase['expected']);
      final state = ReviewEngine.schedule(
        ReviewState.fromJson(asJsonObject(input['state'])),
        input['grade'] as String,
      );
      _expectState(state, expected['state'], id);

      final nextReviewAt = ReviewEngine.nextReviewAt(
        state,
        DateTime.parse(input['reviewed_at'] as String),
      );
      expect(nextReviewAt.isUtc, isTrue, reason: id);
      expect(
        nextReviewAt,
        DateTime.parse(expected['next_review_at'] as String),
        reason: '$id: next_review_at',
      );
    });
  }

  test('initial state starts with a one-day review interval', () {
    final state = ReviewEngine.initial();
    expect(state.intervalDays, 1.0);
    expect(state.easeFactor, 2.5);
    expect(state.reviewCount, 0);
    expect(state.lapseCount, 0);
    expect(state.consecutiveRemembered, 0);
    expect(state.mastery, Mastery.unmastered);
    expect(
      ReviewEngine.nextReviewAt(
        state,
        DateTime.parse('2026-10-09T08:00:00+08:00'),
      ),
      DateTime.parse('2026-10-10T00:00:00Z'),
    );
  });

  test('unknown grades leave the identical state unchanged', () {
    const before = ReviewState(
      intervalDays: 4.2,
      reviewCount: 9,
      lapseCount: 2,
      consecutiveRemembered: 1,
      mastery: Mastery.reviewing,
    );

    for (final grade in <String>['BOGUS', '']) {
      final after = ReviewEngine.schedule(before, grade);
      expect(identical(after, before), isTrue, reason: grade);
      expect(after.toJson(), before.toJson(), reason: grade);
    }
  });
}

void _expectState(ReviewState actual, Object? expectedJson, String reason) {
  final expected = ReviewState.fromJson(asJsonObject(expectedJson));
  expect(actual.intervalDays, expected.intervalDays, reason: reason);
  expect(actual.easeFactor, expected.easeFactor, reason: reason);
  expect(actual.reviewCount, expected.reviewCount, reason: reason);
  expect(actual.lapseCount, expected.lapseCount, reason: reason);
  expect(
    actual.consecutiveRemembered,
    expected.consecutiveRemembered,
    reason: reason,
  );
  expect(actual.mastery, expected.mastery, reason: reason);
}
