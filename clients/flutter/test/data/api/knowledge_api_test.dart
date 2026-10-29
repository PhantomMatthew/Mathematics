import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/data/api/api_client.dart';

import 'stub_http_client_adapter.dart';

void main() {
  test('knowledge REST 路径、查询参数和真实响应契约一致', () async {
    final adapter = StubHttpClientAdapter((request) {
      switch (request.uri.path) {
        case '/knowledge/tree':
          return jsonResponse({
            'subject_id': 1,
            'version': 8,
            'nodes': [
              {
                'kp': {'id': 11, 'subject_id': 1, 'name': '方程'},
                'children': [],
                'overlay': {
                  'mistake_count': 2,
                  'unmastered_count': 1,
                  'status': 'WEAK',
                },
              },
            ],
          });
        case '/knowledge/points/11':
          return jsonResponse({
            'kp': {'id': 11, 'subject_id': 1, 'name': '方程'},
            'summary': '方程说明',
            'formulas': ['x+1=2'],
            'examples': ['x=1'],
            'prereqs': [],
            'successors': [],
            'my_stats': {
              'mistake_count': 2,
              'unmastered_count': 1,
              'status': 'HAS_MISTAKES',
            },
          });
        case '/knowledge/points/11/lineage':
          return jsonResponse({
            'root_id': 11,
            'prereq_chain': [
              {
                'kp': {'id': 10, 'subject_id': 1, 'name': '等式'},
                'depth': 1,
                'edge_type': 'PREREQUISITE',
                'my_status': 'MASTERED',
              },
            ],
            'successors': [],
          });
        case '/knowledge/points/11/diagnosis':
          return jsonResponse({
            'kp_id': 11,
            'weak_prereqs': [
              {
                'kp': {'id': 10, 'subject_id': 1, 'name': '等式'},
                'depth': 1,
                'unmastered_count': 1,
                'total_lapses': 2,
              },
            ],
            'advice': '先补等式',
          });
        default:
          throw StateError('Unexpected ${request.uri.path}');
      }
    });
    final client = ApiClient(
      baseUrl: 'http://test',
      deviceId: 'device-1',
      dio: Dio()..httpClientAdapter = adapter,
    );

    final tree = await client.getKnowledgeTree(1);
    final detail = await client.getKnowledgePoint(11);
    final lineage = await client.getKnowledgeLineage(
      11,
      direction: 'prereq',
      maxDepth: 4,
    );
    final diagnosis = await client.getKnowledgeDiagnosis(11);

    expect(tree.nodes.single.overlay.status, 'WEAK');
    expect(detail.myStats.unmasteredCount, 1);
    expect(lineage.prereqChain.single.edgeType, 'PREREQUISITE');
    expect(diagnosis.weakPrereqs.single.totalLapses, 2);
    expect(adapter.requests[0].uri.queryParameters['subject_id'], '1');
    expect(adapter.requests[2].uri.queryParameters['direction'], 'prereq');
    expect(adapter.requests[2].uri.queryParameters['max_depth'], '4');
  });
}
