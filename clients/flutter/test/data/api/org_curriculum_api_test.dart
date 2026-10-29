import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/data/api/api_client.dart';
import 'package:math_mistakes/data/api/api_models.dart';

import 'stub_http_client_adapter.dart';

ApiClient _client(StubHttpClientAdapter adapter) => ApiClient(
  baseUrl: 'http://test',
  deviceId: 'device-1',
  dio: Dio()..httpClientAdapter = adapter,
);

void main() {
  test('curricula、选择、映射与带 curriculum_id 的知识树', () async {
    final adapter = StubHttpClientAdapter((request) {
      switch ('${request.options.method} ${request.uri.path}') {
        case 'GET /knowledge/curricula':
          return jsonResponse({
            'curricula': [
              {'id': 1, 'subject_id': 2, 'name': '人教版', 'code': 'pep'},
            ],
            'selections': [
              {'subject_id': 2, 'curriculum_id': 1},
            ],
          });
        case 'PUT /knowledge/curricula/selection':
          return jsonResponse({
            'selections': [
              {'subject_id': 2, 'curriculum_id': 3},
            ],
          });
        case 'GET /knowledge/points/11/mappings':
          return jsonResponse({
            'mappings': [
              {
                'kp': {'id': 21, 'subject_id': 2, 'name': '一元一次方程'},
                'relation': 'EQUIVALENT',
                'weight': 0.9,
              },
            ],
          });
        case 'GET /knowledge/tree':
          return jsonResponse({'subject_id': 2, 'version': 1, 'nodes': []});
      }
      throw StateError('Unexpected ${request.uri}');
    });
    final client = _client(adapter);

    final overview = await client.getCurricula();
    final selections = await client.setCurriculumSelection(
      subjectId: 2,
      curriculumId: 3,
    );
    final mappings = await client.getKnowledgeMappings(11);
    await client.getKnowledgeTree(2, curriculumId: 3);
    await client.getKnowledgeTree(2);

    expect(overview.curricula.single.name, '人教版');
    expect(overview.selectedFor(2), 1);
    expect(selections.single.curriculumId, 3);
    expect(adapter.requests[1].jsonBody, {'subject_id': 2, 'curriculum_id': 3});
    expect(mappings.single.kp.name, '一元一次方程');
    expect(adapter.requests[3].uri.queryParameters['curriculum_id'], '3');
    expect(
      adapter.requests[4].uri.queryParameters.containsKey('curriculum_id'),
      isFalse,
    );
  });

  test('邀请预览、加入、我的作业与错误码解析', () async {
    final adapter = StubHttpClientAdapter((request) {
      switch ('${request.options.method} ${request.uri.path}') {
        case 'GET /invites/ABC123':
          return jsonResponse({
            'class_name': '七年级一班',
            'requires_consent': true,
            'shared_with_teacher': ['学习统计'],
          });
        case 'POST /invites/join':
          return jsonResponse({
            'code': 'INVITE_EXPIRED',
            'message': 'expired',
          }, status: 410);
        case 'GET /me/assignments':
          return jsonResponse({
            'items': [
              {
                'id': 'a1',
                'title': '方程练习',
                'students': [
                  {
                    'status': 'ASSIGNED',
                    'practice_set_id': 'ps-1',
                    'practice_status': 'READY',
                  },
                ],
              },
            ],
          });
      }
      throw StateError('Unexpected ${request.uri}');
    });
    final client = _client(adapter);

    final preview = await client.previewInvite('ABC123');
    final mine = await client.listMyAssignments();

    expect(preview.requiresConsent, isTrue);
    expect(preview.sharedWithTeacher, ['学习统计']);
    expect(mine.single.mine?.practiceSetId, 'ps-1');
    await expectLater(
      client.joinByInvite('ABC123', consent: true),
      throwsA(
        isA<ApiHttpException>().having((e) => e.code, 'code', 'INVITE_EXPIRED'),
      ),
    );
    expect(adapter.requests[2].jsonBody['consent'], isTrue);
    expect(adapter.requests[2].jsonBody['code'], 'ABC123');
  });
}
