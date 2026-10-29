import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/data/api/api_client.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/repository/tag_rules.dart';

import 'stub_http_client_adapter.dart';

const _mistake = {
  'id': 'm1',
  'subject_id': 1,
  'content': {'stem_text': '题'},
  'tag_ids': ['t1'],
  'archived_at': '2026-03-01T00:00:00Z',
};

ApiClient _client(StubHttpClientAdapter adapter) => ApiClient(
  baseUrl: 'http://test',
  deviceId: 'device-1',
  dio: Dio()..httpClientAdapter = adapter,
);

void main() {
  test('listMistakes 传递新参数并解析 archived_at 与分页', () async {
    final adapter = StubHttpClientAdapter(
      (request) => jsonResponse({
        'items': [_mistake],
        'next_cursor': 'c2',
      }),
    );
    final page = await _client(adapter).listMistakes(
      query: ' 方程 ',
      tagIds: ['a', 'b'],
      createdFrom: DateTime.utc(2026, 1, 1),
      createdTo: DateTime.utc(2026, 2, 1),
      archived: 'only',
      limit: 20,
    );

    final query = adapter.requests.single.uri.queryParameters;
    expect(query['q'], '方程');
    expect(query['tag_ids'], 'a,b');
    expect(query['archived'], 'only');
    expect(query['created_from'], startsWith('2026-01-01T00:00:00'));
    expect(query['created_to'], startsWith('2026-02-01T00:00:00'));
    expect(page.nextCursor, 'c2');
    expect(page.items.single.isArchived, isTrue);
  });

  test('标签 CRUD 与错题打/去标签的路径、方法和返回值', () async {
    final adapter = StubHttpClientAdapter((request) {
      final method = request.options.method;
      final path = request.uri.path;
      if (method == 'GET' && path == '/tags') {
        return jsonResponse({
          'items': [
            {'id': 't1', 'name': '粗心', 'mistake_count': 3},
          ],
        });
      }
      if (method == 'POST' && path == '/tags') {
        return jsonResponse({'id': 't2', 'name': '新'}, status: 201);
      }
      if (method == 'PATCH' && path == '/tags/t2') {
        return jsonResponse({'id': 't2', 'name': '改', 'sort_order': 4});
      }
      if (method == 'DELETE' && path == '/tags/t2') {
        return jsonResponse({'detached_mistakes': 5});
      }
      if (path == '/mistakes/m1/tags/t1') {
        return jsonResponse(_mistake);
      }
      throw StateError('Unexpected $method ${request.uri}');
    });
    final client = _client(adapter);

    expect((await client.listTags()).single.mistakeCount, 3);
    expect((await client.createTagRemote('新', sortOrder: 2)).id, 't2');
    expect(adapter.requests[1].jsonBody, {'name': '新', 'sort_order': 2});
    final renamed = await client.updateTagRemote('t2', name: '改', sortOrder: 4);
    expect(renamed.sortOrder, 4);
    expect(await client.deleteTagRemote('t2'), 5);
    expect((await client.attachTag('m1', 't1')).tagIds, ['t1']);
    await client.detachTag('m1', 't1');
    expect(adapter.requests.last.options.method, 'DELETE');
  });

  test('batchMistakesRemote 解析部分成功，请求级错误抛出错误码', () async {
    var call = 0;
    final adapter = StubHttpClientAdapter((request) {
      call += 1;
      if (call == 1) {
        return jsonResponse({
          'succeeded': 1,
          'failed': 2,
          'results': [
            {'id': 'a', 'status': 'ok', 'changed': true, 'sync_seq': 9},
            {'id': 'b', 'status': 'not_found'},
            {
              'id': 'c',
              'status': 'error',
              'code': 'TAG_LIMIT_PER_MISTAKE',
              'message': '满了',
            },
          ],
        });
      }
      return jsonResponse({
        'code': 'BATCH_TOO_LARGE',
        'message': '太多',
      }, status: 413);
    });
    final client = _client(adapter);

    final outcome = await client.batchMistakesRemote(
      ['a', 'b', 'c'],
      BatchAction.addTag,
      tagId: 't1',
    );
    expect(adapter.requests.single.jsonBody, {
      'ids': ['a', 'b', 'c'],
      'action': 'add_tag',
      'tag_id': 't1',
    });
    expect(outcome.succeeded, 1);
    expect(outcome.failedIds, ['b', 'c']);
    expect(outcome.results.first.syncSeq, 9);
    expect(outcome.results.last.code, 'TAG_LIMIT_PER_MISTAKE');

    await expectLater(
      client.batchMistakesRemote(['a'], BatchAction.archive),
      throwsA(
        isA<ApiHttpException>()
            .having((e) => e.statusCode, 'status', 413)
            .having((e) => e.code, 'code', 'BATCH_TOO_LARGE'),
      ),
    );
  });
}
