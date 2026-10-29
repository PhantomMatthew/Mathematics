import 'catalog.dart';
import 'json_utils.dart';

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
