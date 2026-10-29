import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/practice.dart';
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
  test('practice REST 按 gateway 契约创建、分页、答题、交卷、结果和反馈', () async {
    final adapter = StubHttpClientAdapter((request) {
      final path = request.uri.path;
      if (path == '/practice/sets' && request.options.method == 'POST') {
        return jsonResponse({
          'set_id': 'set-1',
          'status': 'GENERATING',
        }, status: 202);
      }
      if (path == '/practice/sets') {
        return jsonResponse({
          'items': [
            {'id': 'set-1', 'source': 'MANUAL', 'status': 'READY'},
          ],
          'next_cursor': 'next-page',
        });
      }
      if (path == '/practice/sets/set-1/answers') {
        return jsonResponse({
          'graded_auto': 1,
          'pending_llm': 2,
          'preliminary_score': 50,
        });
      }
      if (path == '/practice/sets/set-1/result') {
        return jsonResponse({
          'set': {'id': 'set-1', 'status': 'IN_PROGRESS'},
          'items': [
            {
              'item_id': 'item-1',
              'seq': 1,
              'problem': {
                'mistake_id': 'mistake-1',
                'content': {'stem_text': '题干', 'answer': '答案'},
                'ai_generated': true,
              },
              'user_answer': '',
              'is_correct': null,
              'graded_by': 'REVIEW',
              'duration_ms': 0,
            },
          ],
        });
      }
      if (path == '/practice/sets/set-1') {
        return jsonResponse({
          'set': {'id': 'set-1', 'status': 'READY', 'total_count': 1},
          'items': [
            {
              'item_id': 'item-1',
              'seq': 1,
              'problem': {
                'id': 'problem-1',
                'stem_text': '题干',
                'options': [
                  {'key': 'A', 'text': '甲'},
                ],
                'answer': '服务端不会下发此字段',
                'analysis': '服务端不会下发此字段',
              },
            },
          ],
        });
      }
      if (path == '/practice/items/item-1/to-mistake') {
        return jsonResponse({
          'id': 'mistake-new',
          'subject_id': 1,
          'content': {'stem_text': '转错题'},
        }, status: 201);
      }
      if (path == '/practice/problems/problem-1/report') {
        return emptyResponse();
      }
      throw StateError('Unexpected ${request.options.method} $path');
    });
    final client = _client(adapter);

    final created = await client.createPracticeSet(
      const CreatePracticeSetRequest(
        source: PracticeSource.manual,
        mistakeIds: ['mistake-1'],
        perMistake: 2,
        timeLimitS: 60,
      ),
    );
    final page = await client.listPracticeSets(
      status: 'READY',
      cursor: 'old-page',
      limit: 10,
    );
    final detail = await client.getPracticeSet('set-1');
    final submission = await client.submitPracticeAnswers('set-1', const [
      PracticeAnswer(
        itemId: 'item-1',
        userAnswer: 'A',
        durationMs: 900,
        attemptId: 'attempt-1',
      ),
      PracticeAnswer(itemId: 'item-2'),
    ]);
    final result = await client.getPracticeResult('set-1');
    final converted = await client.convertPracticeItemToMistake('item-1');
    await client.reportPracticeProblem(
      'problem-1',
      reason: '题目有误',
      categories: ['WRONG_ANSWER', 'OTHER'],
    );

    expect(created.setId, 'set-1');
    expect(page.nextCursor, 'next-page');
    expect(page.hasMore, isFalse);
    expect(detail.items.single.problem.id, 'problem-1');
    expect(detail.items.single.problem.options.single.key, 'A');
    expect(submission.pendingLlm, 2);
    expect(result.items.single.problem.id, isEmpty);
    expect(result.items.single.isCorrect, isNull);
    expect(result.items.single.gradedBy, 'REVIEW');
    expect(converted.id, 'mistake-new');

    expect(adapter.requests[0].jsonBody, {
      'source': 'MANUAL',
      'mistake_ids': ['mistake-1'],
      'per_mistake': 2,
      'time_limit_s': 60,
    });
    expect(adapter.requests[1].uri.queryParameters['status'], 'READY');
    expect(adapter.requests[1].uri.queryParameters['cursor'], 'old-page');
    expect(adapter.requests[1].uri.queryParameters['limit'], '10');
    expect(adapter.requests[3].jsonBody['answers'], [
      {
        'item_id': 'item-1',
        'user_answer': 'A',
        'duration_ms': 900,
        'attempt_id': 'attempt-1',
      },
      {'item_id': 'item-2', 'user_answer': '', 'duration_ms': 0},
    ]);
    expect(adapter.requests[6].jsonBody, {
      'reason': '题目有误',
      'categories': ['WRONG_ANSWER', 'OTHER'],
    });
  });

  test('非幂等创建套卷不使用长重试预算', () async {
    final sleeps = <Duration>[];
    var calls = 0;
    final adapter = StubHttpClientAdapter((request) {
      calls += 1;
      return jsonResponse({
        'code': 'UNAVAILABLE',
        'message': 'down',
      }, status: 503);
    });
    final client = _client(adapter, sleeps: sleeps);

    await expectLater(
      client.createPracticeSet(
        const CreatePracticeSetRequest(source: PracticeSource.smart),
      ),
      throwsA(isA<ApiHttpException>()),
    );

    expect(calls, 1);
    expect(sleeps, isEmpty);
  });
}
