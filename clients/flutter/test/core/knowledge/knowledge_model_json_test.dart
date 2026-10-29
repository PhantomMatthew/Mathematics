import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/knowledge/knowledge_tree.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/knowledge.dart';

void main() {
  test('tree、详情、lineage、diagnosis 按真实 my_stats 契约解码', () {
    final tree = KnowledgeTree.fromJson({
      'subject_id': 1,
      'version': '12',
      'nodes': [
        {
          'kp': {'id': 11, 'subject_id': 1, 'name': '方程'},
          'children': [],
          'overlay': {
            'mistake_count': 3,
            'unmastered_count': 2,
            'status': 'WEAK',
          },
        },
      ],
    });
    final detail = KnowledgePointDetail.fromJson({
      'kp': {'id': 11, 'subject_id': 1, 'name': '方程'},
      'summary': '一元一次方程',
      'formulas': ['ax+b=0'],
      'examples': ['2x+2=4'],
      'prereqs': [],
      'successors': [],
      'my_stats': {
        'mistake_count': 3,
        'unmastered_count': 2,
        'status': 'HAS_MISTAKES',
      },
    });
    final lineage = KnowledgeLineage.fromJson({
      'root_id': '11',
      'prereq_chain': [
        {
          'kp': {'id': 10, 'subject_id': 1, 'name': '等式'},
          'depth': 1,
          'edge_type': 'PREREQUISITE',
          'my_status': 'UNTOUCHED',
        },
      ],
      'successors': [],
    });
    final diagnosis = KnowledgeDiagnosis.fromJson({
      'kp_id': '11',
      'weak_prereqs': [
        {
          'kp': {'id': 10, 'subject_id': 1, 'name': '等式'},
          'depth': 1,
          'unmastered_count': 2,
          'total_lapses': '4',
        },
      ],
      'advice': '先复习等式',
    });

    expect(tree.version, 12);
    expect(tree.nodes.single.overlay.unmasteredCount, 2);
    expect(detail.myStats.mistakeCount, 3);
    expect(detail.myStats.status, 'HAS_MISTAKES');
    expect(lineage.prereqChain.single.myStatus, 'UNTOUCHED');
    expect(diagnosis.weakPrereqs.single.totalLapses, 4);
  });

  test('本地防环树遇到互相依赖仍完整返回且保留 overlay', () {
    final nodes = buildKnowledgeSubjectTree(
      1,
      [
        const KnowledgePoint(id: 1, subjectId: 1, parentId: 2, name: '甲'),
        const KnowledgePoint(id: 2, subjectId: 1, parentId: 1, name: '乙'),
        const KnowledgePoint(id: 3, subjectId: 1, name: '丙'),
      ],
      overlays: {1: const KnowledgeStats(mistakeCount: 2, unmasteredCount: 1)},
    );

    expect(nodes.map((node) => node.kp.id).toSet(), {1, 2, 3});
    expect(nodes.every((node) => node.children.isEmpty), isTrue);
    expect(
      nodes.singleWhere((node) => node.kp.id == 1).overlay.mistakeCount,
      2,
    );
  });
}
