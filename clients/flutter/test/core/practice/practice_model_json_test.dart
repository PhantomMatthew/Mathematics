import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/core/models/sync.dart';

void main() {
  test('判分反馈可选，REST 和同步 attempt 兼容旧响应', () {
    for (final comment in [null, '', '步骤正确，符号有误']) {
      final payload = <String, dynamic>{
        'item_id': 'item-1',
        'id': 'attempt-1',
        if (comment != null) 'grading_comment': comment,
      };
      final item = PracticeResultItem.fromJson(payload);
      expect(item.gradingComment, comment ?? '');
      expect(item.copyWith().gradingComment, comment ?? '');
      expect(PracticeAttempt.fromJson(payload).gradingComment, comment ?? '');
    }
  });

  test('practice_data 四类实体解码 Base64、pgtype 和数字字符串', () {
    final content = const MistakeContent(
      stemText: '变式题干',
      answer: '42',
      analysis: '完整解析',
    ).toJson();
    final generated = GeneratedProblem.fromJson({
      'id': 'problem-1',
      'task_id': 'task-1',
      'mistake_id': 'mistake-1',
      'content': base64Encode(utf8.encode(jsonEncode(content))),
      'confidence_score': {'Float64': 0.9, 'Valid': true},
      'verify_method': {'String': 'CROSS_MODEL', 'Valid': true},
      'status': 'ACTIVE',
      'simhash': {'Int64': '42', 'Valid': true},
      'created_at': '2026-10-16T12:00:00Z',
      'sync_seq': '91',
    });
    final set = PracticeSet.fromJson({
      'id': 'set-1',
      'source': 'MANUAL',
      'status': 'FINISHED',
      'subject_id': 1,
      'total_count': 1,
      'sync_seq': '90',
    });
    final item = PracticeItem.fromJson({
      'id': 'item-1',
      'set_id': 'set-1',
      'problem_id': 'problem-1',
      'mistake_id': 'mistake-1',
      'seq': '1',
      'sync_seq': '92',
    });
    final attempt = PracticeAttempt.fromJson({
      'id': 'attempt-1',
      'item_id': 'item-1',
      'problem_id': 'problem-1',
      'user_answer': {'String': '41', 'Valid': true},
      'is_correct': {'Bool': false, 'Valid': true},
      'graded_by': {'String': 'REVIEW', 'Valid': true},
      'duration_ms': {'Int32': '900', 'Valid': true},
      'attempted_at': '2026-10-16T12:01:00Z',
      'sync_seq': '93',
    });

    expect(generated.content.stemText, '变式题干');
    expect(generated.content.answer, '42');
    expect(generated.confidenceScore, 0.9);
    expect(generated.verifyMethod, 'CROSS_MODEL');
    expect(generated.simhash, 42);
    expect(generated.syncSeq, 91);
    expect(set.syncSeq, 90);
    expect(set.score, isNull);
    expect(item.seq, 1);
    expect(item.syncSeq, 92);
    expect(attempt.userAnswer, '41');
    expect(attempt.isCorrect, isFalse);
    expect(attempt.gradedBy, 'REVIEW');
    expect(attempt.durationMs, 900);
    expect(attempt.syncSeq, 93);
  });

  test('result 的 problem.id 可缺省，判分中和未知 graded_by 不崩溃', () {
    final result = PracticeSetResult.fromJson({
      'set': {'id': 'set-1', 'status': 'IN_PROGRESS'},
      'items': [
        {
          'item_id': 'item-1',
          'seq': 1,
          'problem': {
            'content': {'stem_text': '题干', 'answer': '不应展示'},
            'ai_generated': true,
          },
          'user_answer': '',
          'is_correct': null,
          'graded_by': 'FUTURE_GRADER',
          'duration_ms': 0,
        },
      ],
    });

    final item = result.items.single;
    expect(item.problem.id, isEmpty);
    expect(item.isCorrect, isNull);
    expect(item.gradedBy, 'FUTURE_GRADER');
    expect(result.set.status, 'IN_PROGRESS');
  });

  test('sync pull 外层序号兼容数字字符串', () {
    final response = PullResponse.fromJson({
      'scope': 'practice_data',
      'changes': [
        {
          'sync_seq': '99',
          'entity_type': 'practice_set',
          'entity_id': 'set-1',
          'op': 'upsert',
          'payload': {'id': 'set-1', 'sync_seq': '99'},
        },
      ],
      'next_cursor': '99',
    });

    expect(response.nextCursor, 99);
    expect(response.changes.single.syncSeq, 99);
  });
}
