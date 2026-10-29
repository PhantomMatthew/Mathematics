import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/curriculum.dart';

void main() {
  test('legacy curricula infer grade spans but never imply reviewed', () {
    for (final (stage, span) in [
      ('primary', (1, 6)),
      ('junior', (7, 9)),
      ('senior', (10, 12)),
    ]) {
      final item = Curriculum.fromJson({
        'id': 1,
        'stage': stage,
        'name': '旧版本',
      });
      expect(item.gradeSpan, span);
      expect(item.reviewLabel, '未审核');
      expect(item.detailsLabel, contains('版本未注明'));
    }
    final unknown = Curriculum.fromJson({'id': 1, 'stage': 'future'});
    expect(unknown.gradeSpan, isNull);
    expect(unknown.includesGrade(12), isTrue);
    expect(unknown.reviewLabel, '未审核');
  });

  test(
    'metadata status and scope labels are explicit, draft overrides reviewed',
    () {
      for (final (scope, label) in [
        ('core', '课程框架'),
        ('required', '必修'),
        ('elective', '选修'),
        ('mixed', '含选修'),
      ]) {
        final item = Curriculum.fromJson({
          'id': 1,
          'name': '课程',
          'stage': 'senior',
          'metadata': {
            'version': '2.0.0',
            'grade_min': 11,
            'grade_max': 12,
            'course_scope': scope,
            'review_status': 'reviewed',
            'based_on': '课程标准',
            'reviewed_by': '教师组',
            'reviewed_at': '2026-10-29T00:00:00Z',
          },
        });
        expect(item.gradeSpan, (11, 12));
        expect(item.courseScopeLabel, label);
        expect(item.reviewLabel, '已审核');
        expect(item.detailsLabel, contains('版本 2.0.0'));
        expect(item.detailsLabel, contains('依据：课程标准'));
        expect(item.metadata!.reviewedAt, '2026-10-29T00:00:00Z');
      }
      for (final status in ['', 'unreviewed', 'future']) {
        expect(
          Curriculum(
            id: 1,
            metadata: CurriculumMetadata(reviewStatus: status),
          ).reviewLabel,
          '未审核',
        );
      }
      for (final item in [
        const Curriculum(
          id: 1,
          metadata: CurriculumMetadata(reviewStatus: 'draft'),
        ),
        const Curriculum(
          id: 1,
          metadata: CurriculumMetadata(
            version: '1.0.0-draft',
            reviewStatus: 'reviewed',
          ),
        ),
        const Curriculum(
          id: 1,
          code: 'primary-framework',
          metadata: CurriculumMetadata(reviewStatus: 'reviewed'),
        ),
        const Curriculum(id: 1, name: '高中课程框架（待审核）'),
      ]) {
        expect(item.reviewLabel, '草案（待审核）');
        expect(item.detailsLabel, isNot(contains('已审核')));
      }
    },
  );

  test(
    'grade filtering keeps explicit selection and all grades allow cross-grade browsing',
    () {
      const items = [
        Curriculum(id: 1, subjectId: 99, stage: 'junior', name: '旧版本'),
        Curriculum(
          id: 2,
          subjectId: 99,
          stage: 'senior',
          metadata: CurriculumMetadata(gradeMin: 10, gradeMax: 10),
        ),
        Curriculum(
          id: 3,
          subjectId: 99,
          stage: 'senior',
          metadata: CurriculumMetadata(gradeMin: 11, gradeMax: 12),
        ),
        Curriculum(id: 4, subjectId: 99, stage: 'future'),
      ];
      for (final (grade, expected) in [
        (10, [1, 2]),
        (11, [1, 3]),
        (0, [1, 2, 3]),
      ]) {
        expect(
          CurriculumStage.senior
              .options(items, subjectId: 99, selectedId: 1, grade: grade)
              .map((item) => item.id),
          expected,
        );
      }
      expect(
        CurriculumStage.all
            .options(items, subjectId: 99, selectedId: 1, grade: 1)
            .map((item) => item.id),
        [1, 4],
      );
      const invalid = Curriculum(
        id: 5,
        stage: 'primary',
        metadata: CurriculumMetadata(gradeMin: 12, gradeMax: 1),
      );
      expect(invalid.gradeSpan, (1, 6));
    },
  );
}
