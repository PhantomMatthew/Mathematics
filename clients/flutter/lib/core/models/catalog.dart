import 'json_utils.dart';

class CatalogSelectionException extends StateError {
  CatalogSelectionException(super.message);
}

class Subject {
  const Subject({required this.id, this.name = '', this.sortOrder});

  factory Subject.fromJson(JsonObject json) {
    return Subject(
      id: (json['id'] as num).toInt(),
      name: jsonString(json, 'name'),
      sortOrder: (json['sort_order'] as num?)?.toInt(),
    );
  }

  final int id;
  final String name;
  final int? sortOrder;

  Subject copyWith({int? id, String? name, int? sortOrder}) {
    return Subject(
      id: id ?? this.id,
      name: name ?? this.name,
      sortOrder: sortOrder ?? this.sortOrder,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{'id': id, 'name': name, 'sort_order': sortOrder};
  }
}

class KnowledgePoint {
  const KnowledgePoint({
    required this.id,
    this.code,
    this.subjectId,
    this.parentId,
    this.name = '',
    this.level,
    this.gradeRange,
    this.sortOrder,
    this.curriculumId,
  });

  factory KnowledgePoint.fromJson(JsonObject json) {
    return KnowledgePoint(
      id: (json['id'] as num).toInt(),
      code: json['code'] as String?,
      subjectId: (json['subject_id'] as num?)?.toInt(),
      parentId: (json['parent_id'] as num?)?.toInt(),
      name: jsonString(json, 'name'),
      level: (json['level'] as num?)?.toInt(),
      gradeRange: _gradeRangeFromJson(json['grade_range']),
      sortOrder: (json['sort_order'] as num?)?.toInt(),
      curriculumId: tryJsonInt(json['curriculum_id']),
    );
  }

  static List<int>? _gradeRangeFromJson(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is List<dynamic>) {
      return value.map((item) => (item as num).toInt()).toList(growable: false);
    }
    if (value is Map<String, dynamic>) {
      if (value['Valid'] == false || value['valid'] == false) {
        return null;
      }
      final lower = value['Lower'] ?? value['lower'];
      final upper = value['Upper'] ?? value['upper'];
      return <int>[
        if (lower is num) lower.toInt(),
        if (upper is num) upper.toInt() - 1,
      ];
    }
    throw const FormatException(
      'grade_range must be a list or a range object.',
    );
  }

  final int id;
  final String? code;
  final int? subjectId;
  final int? parentId;
  final String name;
  final int? level;
  final List<int>? gradeRange;
  final int? sortOrder;
  final int? curriculumId;

  KnowledgePoint copyWith({
    int? id,
    String? code,
    int? subjectId,
    int? parentId,
    String? name,
    int? level,
    List<int>? gradeRange,
    int? sortOrder,
    int? curriculumId,
  }) {
    return KnowledgePoint(
      id: id ?? this.id,
      code: code ?? this.code,
      subjectId: subjectId ?? this.subjectId,
      parentId: parentId ?? this.parentId,
      name: name ?? this.name,
      level: level ?? this.level,
      gradeRange: gradeRange ?? this.gradeRange,
      sortOrder: sortOrder ?? this.sortOrder,
      curriculumId: curriculumId ?? this.curriculumId,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'id': id,
      'code': code,
      'subject_id': subjectId,
      'parent_id': parentId,
      'name': name,
      'level': level,
      'grade_range': gradeRange,
      'sort_order': sortOrder,
      'curriculum_id': curriculumId,
    };
  }
}

class KnowledgeEdge {
  const KnowledgeEdge({
    required this.id,
    this.fromKp,
    this.toKp,
    this.type,
    this.weight,
  });

  factory KnowledgeEdge.fromJson(JsonObject json) {
    return KnowledgeEdge(
      id: (json['id'] as num).toInt(),
      fromKp: (json['from_kp'] as num?)?.toInt(),
      toKp: (json['to_kp'] as num?)?.toInt(),
      type: json['type'] as String?,
      weight: (json['weight'] as num?)?.toDouble(),
    );
  }

  final int id;
  final int? fromKp;
  final int? toKp;
  final String? type;
  final double? weight;

  KnowledgeEdge copyWith({
    int? id,
    int? fromKp,
    int? toKp,
    String? type,
    double? weight,
  }) {
    return KnowledgeEdge(
      id: id ?? this.id,
      fromKp: fromKp ?? this.fromKp,
      toKp: toKp ?? this.toKp,
      type: type ?? this.type,
      weight: weight ?? this.weight,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'id': id,
      'from_kp': fromKp,
      'to_kp': toKp,
      'type': type,
      'weight': weight,
    };
  }
}
