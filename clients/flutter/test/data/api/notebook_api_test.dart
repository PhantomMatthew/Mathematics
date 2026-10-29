import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/data/api/api_client.dart';
import 'package:math_mistakes/core/models/auth.dart';
import 'package:math_mistakes/data/auth/token_store_base.dart';
import 'package:math_mistakes/features/notebook/notebook_workspace.dart';
import 'stub_http_client_adapter.dart';

void main() {
  test(
    'scoped replay rejects a replacement account before sending HTTP',
    () async {
      final adapter = StubHttpClientAdapter((request) => jsonResponse({}));
      final tokens = MemoryTokenStore(
        TokenPair(
          accessToken: 'bob',
          refreshToken: 'refresh',
          user: User(id: 'bob'),
        ),
      );
      final client = ApiClient(
        baseUrl: 'http://test',
        deviceId: 'device',
        tokenStore: tokens,
        dio: Dio()..httpClientAdapter = adapter,
      );
      await expectLater(
        client.notebookRequest(
          '/learning/works',
          method: 'POST',
          expectedScope: 'http://test|alice',
          body: {'id': 'stable'},
        ),
        throwsStateError,
      );
      expect(adapter.requests, isEmpty);
      await client.notebookRequest(
        '/learning/works',
        method: 'POST',
        expectedScope: 'http://test|bob',
        body: {'id': 'stable'},
      );
      expect(adapter.requests, hasLength(1));
    },
  );
  test(
    'online mutation does not silently retry and keeps supplied attempt ID',
    () async {
      final adapter = StubHttpClientAdapter(
        (request) => jsonResponse({
          'code': 'UNAVAILABLE',
          'message': 'try later',
        }, status: 503),
      );
      final client = ApiClient(
        baseUrl: 'http://test',
        deviceId: 'device',
        dio: Dio()..httpClientAdapter = adapter,
        sleeper: (_) async {},
      );
      final body = {
        'id': '11f11111-1111-4111-8111-111111111111',
        'kind': 'redo',
        'answer': 'draft',
        'is_correct': null,
        'independent': true,
        'hints_used': false,
        'duration_seconds': 0,
      };
      for (var i = 0; i < 2; i++) {
        await expectLater(
          client.notebookRequest(
            '/mistakes/m1/attempts',
            method: 'POST',
            body: body,
          ),
          throwsA(isA<Exception>()),
        );
      }
      expect(adapter.requests, hasLength(2));
      expect(adapter.requests[0].jsonBody, body);
      expect(adapter.requests[1].jsonBody['id'], body['id']);
    },
  );

  test(
    'online request preserves snake case, query and empty membership response',
    () async {
      final adapter = StubHttpClientAdapter(
        (request) => request.options.method == 'DELETE'
            ? emptyResponse()
            : jsonResponse({'mastery_evidence': 'self_reported'}),
      );
      final client = ApiClient(
        baseUrl: 'http://test',
        deviceId: 'device',
        dio: Dio()..httpClientAdapter = adapter,
      );
      final report = await client.notebookRequest(
        '/study/report?days=30&subject_id=2',
      );
      expect(adapter.requests.single.uri.queryParameters, {
        'days': '30',
        'subject_id': '2',
      });
      expect(report['mastery_evidence'], 'self_reported');
      expect(
        await client.notebookRequest(
          '/notebooks/n1/mistakes/m1',
          method: 'DELETE',
        ),
        isEmpty,
      );
    },
  );

  test(
    'smart filters use UUID tags, OR knowledge IDs and explicit archive policy',
    () {
      expect(
        notebookFilters({
          'subject_id': '2',
          'kp_id': '12, 13',
          'tag_ids': 'tag-a,tag-b',
          'mastery': 'REVIEWING',
          'archived': 'include',
          'q': ' 三角形 ',
        }),
        {
          'subject_id': 2,
          'kp_ids': [12, 13],
          'tag_ids': ['tag-a', 'tag-b'],
          'mastery': 'REVIEWING',
          'archived': 'include',
          'q': '三角形',
        },
      );
      expect(
        () => notebookFilters({'archived': 'true'}),
        throwsFormatException,
      );
      expect(() => notebookFilters({'mastery': '4'}), throwsFormatException);
    },
  );
}
