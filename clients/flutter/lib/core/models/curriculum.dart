import 'catalog.dart';
import 'json_utils.dart';

enum CurriculumStage {
  all('', '全部'),
  primary('primary', '小学'),
  junior('junior', '初中'),
  senior('senior', '高中');

  const CurriculumStage(this.code, this.label);
  final String code;
  final String label;

  static CurriculumStage forGrade(int? grade) => switch (grade ?? 0) {
    >= 1 && <= 6 => primary,
    >= 7 && <= 9 => junior,
    >= 10 && <= 12 => senior,
    _ => all,
  };

  bool matches(Curriculum item) => this == all || item.stage == code;

  List<Curriculum> options(
    Iterable<Curriculum> curricula, {
    required int subjectId,
    required int selectedId,
    int? grade,
  }) =>
      curricula
          .where(
            (item) =>
                item.subjectId == subjectId &&
                ((matches(item) && item.includesGrade(grade)) ||
                    item.id == selectedId),
          )
          .toList()
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
}

class CurriculumMetadata {
  const CurriculumMetadata({
    this.version = '',
    this.gradeMin = 0,
    this.gradeMax = 0,
    this.courseScope = '',
    this.reviewStatus = '',
    this.basedOn = '',
    this.reviewedBy = '',
    this.reviewedAt = '',
  });

  factory CurriculumMetadata.fromJson(JsonObject json) => CurriculumMetadata(
    version: jsonString(json, 'version'),
    gradeMin: jsonInt(json, 'grade_min'),
    gradeMax: jsonInt(json, 'grade_max'),
    courseScope: jsonString(json, 'course_scope'),
    reviewStatus: jsonString(json, 'review_status'),
    basedOn: jsonString(json, 'based_on'),
    reviewedBy: jsonString(json, 'reviewed_by'),
    reviewedAt: jsonString(json, 'reviewed_at'),
  );

  final String version;
  final int gradeMin;
  final int gradeMax;
  final String courseScope;
  final String reviewStatus;
  final String basedOn;
  final String reviewedBy;
  final String reviewedAt;
}

class Curriculum {
  const Curriculum({
    required this.id,
    this.subjectId = 0,
    this.code = '',
    this.name = '',
    this.publisher = '',
    this.stage = '',
    this.sortOrder = 0,
    this.deprecated = false,
    this.metadata,
  });

  factory Curriculum.fromJson(JsonObject json) {
    return Curriculum(
      id: jsonInt(json, 'id'),
      subjectId: jsonInt(json, 'subject_id'),
      code: jsonString(json, 'code'),
      name: jsonString(json, 'name'),
      publisher: jsonString(json, 'publisher'),
      stage: jsonString(json, 'stage'),
      sortOrder: jsonInt(json, 'sort_order'),
      deprecated: jsonBool(json, 'deprecated'),
      metadata: json['metadata'] is Map
          ? CurriculumMetadata.fromJson(asJsonObject(json['metadata']))
          : null,
    );
  }

  final int id;
  final int subjectId;
  final String code;
  final String name;
  final String publisher;
  final String stage;
  final int sortOrder;
  final bool deprecated;
  final CurriculumMetadata? metadata;

  (int, int)? get gradeSpan {
    final min = metadata?.gradeMin ?? 0;
    final max = metadata?.gradeMax ?? 0;
    if (min >= 1 && max <= 12 && min <= max) return (min, max);
    return switch (stage) {
      'primary' => (1, 6),
      'junior' => (7, 9),
      'senior' => (10, 12),
      _ => null,
    };
  }

  bool includesGrade(int? grade) {
    final span = gradeSpan;
    return grade == null ||
        grade < 1 ||
        grade > 12 ||
        span == null ||
        (grade >= span.$1 && grade <= span.$2);
  }

  String get gradeLabel {
    final span = gradeSpan;
    return span == null ? '年级范围未知' : '${span.$1}–${span.$2} 年级';
  }

  String get courseScopeLabel => switch (metadata?.courseScope) {
    'core' => '课程框架',
    'required' => '必修',
    'elective' => '选修',
    'mixed' => '含选修',
    _ => '课程范围未注明',
  };

  bool get isDraft =>
      metadata?.reviewStatus == 'draft' ||
      (metadata?.version.toLowerCase().contains('-draft') ?? false) ||
      code.contains('-framework') ||
      name.contains('框架') ||
      name.contains('待审核') ||
      name.contains('草案') ||
      name.contains('草稿');

  String get reviewLabel => isDraft
      ? '草案（待审核）'
      : metadata?.reviewStatus == 'reviewed'
      ? '已审核'
      : '未审核';

  String get detailsLabel => [
    publisher,
    stageLabel,
    gradeLabel,
    courseScopeLabel,
    reviewLabel,
    metadata?.version.isNotEmpty == true ? '版本 ${metadata!.version}' : '版本未注明',
    if (metadata?.basedOn.isNotEmpty == true) '依据：${metadata!.basedOn}',
    if (metadata?.reviewedBy.isNotEmpty == true) '审核标注：${metadata!.reviewedBy}',
    if (metadata?.reviewedAt.isNotEmpty == true) '审核时间：${metadata!.reviewedAt}',
  ].where((part) => part.isNotEmpty).join(' · ');

  String get stageLabel => switch (stage) {
    'primary' => '小学',
    'junior' => '初中',
    'senior' => '高中',
    _ => '学段未知',
  };
}

class CurriculumSelection {
  const CurriculumSelection({
    required this.subjectId,
    required this.curriculumId,
  });

  factory CurriculumSelection.fromJson(JsonObject json) {
    return CurriculumSelection(
      subjectId: jsonInt(json, 'subject_id'),
      curriculumId: jsonInt(json, 'curriculum_id'),
    );
  }

  final int subjectId;
  final int curriculumId;
}

class CurriculumOverview {
  const CurriculumOverview({
    this.curricula = const <Curriculum>[],
    this.selections = const <CurriculumSelection>[],
    this.fromCache = false,
  });

  factory CurriculumOverview.fromJson(JsonObject json) {
    return CurriculumOverview(
      curricula: jsonList(json, 'curricula')
          .map((value) => Curriculum.fromJson(asJsonObject(value)))
          .toList(growable: false),
      selections: selectionsFromJson(json),
    );
  }

  static List<CurriculumSelection> selectionsFromJson(JsonObject json) {
    return jsonList(json, 'selections')
        .map((value) => CurriculumSelection.fromJson(asJsonObject(value)))
        .toList(growable: false);
  }

  final List<Curriculum> curricula;
  final List<CurriculumSelection> selections;
  final bool fromCache;

  /// Selected curriculum id for a subject; 0 means none (show everything).
  int selectedFor(int subjectId) {
    for (final selection in selections) {
      if (selection.subjectId == subjectId) {
        return selection.curriculumId;
      }
    }
    return 0;
  }
}

abstract final class KpMappingRelation {
  static const String equivalent = 'EQUIVALENT';
  static const String partial = 'PARTIAL';
}

class KpMapping {
  const KpMapping({
    required this.kp,
    this.relation = KpMappingRelation.equivalent,
    this.weight = 0,
  });

  factory KpMapping.fromJson(JsonObject json) {
    return KpMapping(
      kp: KnowledgePoint.fromJson(asJsonObject(json['kp'])),
      relation: jsonString(json, 'relation', KpMappingRelation.equivalent),
      weight: jsonDouble(json, 'weight'),
    );
  }

  final KnowledgePoint kp;
  final String relation;
  final double weight;
}

/// Synced catalog row; each pair is stored once and treated symmetrically.
class KpMappingRecord {
  const KpMappingRecord({
    required this.fromKp,
    required this.toKp,
    this.relation = KpMappingRelation.equivalent,
    this.weight = 0,
  });

  factory KpMappingRecord.fromJson(JsonObject json) {
    return KpMappingRecord(
      fromKp: jsonInt(json, 'from_kp'),
      toKp: jsonInt(json, 'to_kp'),
      relation: jsonString(json, 'relation', KpMappingRelation.equivalent),
      weight: jsonDouble(json, 'weight'),
    );
  }

  final int fromKp;
  final int toKp;
  final String relation;
  final double weight;
}
