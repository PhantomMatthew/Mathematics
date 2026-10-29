import 'catalog.dart';
import 'json_utils.dart';

abstract final class KnowledgeOverlayStatus {
  static const String mastered = 'MASTERED';
  static const String hasMistakes = 'HAS_MISTAKES';
  static const String weak = 'WEAK';
  static const String untouched = 'UNTOUCHED';
}

class KnowledgeStats {
  const KnowledgeStats({
    this.mistakeCount = 0,
    this.unmasteredCount = 0,
    this.status = KnowledgeOverlayStatus.untouched,
  });

  factory KnowledgeStats.fromJson(JsonObject json) {
    return KnowledgeStats(
      mistakeCount: jsonInt(json, 'mistake_count'),
      unmasteredCount: jsonInt(json, 'unmastered_count'),
      status: jsonString(json, 'status', KnowledgeOverlayStatus.untouched),
    );
  }

  final int mistakeCount;
  final int unmasteredCount;
  final String status;
}

class KnowledgeNode {
  const KnowledgeNode({
    required this.kp,
    this.children = const <KnowledgeNode>[],
    this.overlay = const KnowledgeStats(),
  });

  factory KnowledgeNode.fromJson(JsonObject json) {
    return KnowledgeNode(
      kp: KnowledgePoint.fromJson(asJsonObject(json['kp'])),
      children: jsonList(json, 'children')
          .map((value) => KnowledgeNode.fromJson(asJsonObject(value)))
          .toList(growable: false),
      overlay: KnowledgeStats.fromJson(asJsonObject(json['overlay'])),
    );
  }

  final KnowledgePoint kp;
  final List<KnowledgeNode> children;
  final KnowledgeStats overlay;
}

class KnowledgeTree {
  const KnowledgeTree({
    required this.subjectId,
    this.version = 0,
    this.nodes = const <KnowledgeNode>[],
  });

  factory KnowledgeTree.fromJson(JsonObject json) {
    return KnowledgeTree(
      subjectId: jsonInt(json, 'subject_id'),
      version: jsonInt(json, 'version'),
      nodes: jsonList(json, 'nodes')
          .map((value) => KnowledgeNode.fromJson(asJsonObject(value)))
          .toList(growable: false),
    );
  }

  final int subjectId;
  final int version;
  final List<KnowledgeNode> nodes;
}

class KnowledgePointDetail {
  const KnowledgePointDetail({
    required this.kp,
    this.summary = '',
    this.formulas = const <String>[],
    this.examples = const <String>[],
    this.prereqs = const <KnowledgePoint>[],
    this.successors = const <KnowledgePoint>[],
    this.myStats = const KnowledgeStats(),
  });

  factory KnowledgePointDetail.fromJson(JsonObject json) {
    return KnowledgePointDetail(
      kp: KnowledgePoint.fromJson(asJsonObject(json['kp'])),
      summary: jsonString(json, 'summary'),
      formulas: jsonStringList(json, 'formulas'),
      examples: jsonStringList(json, 'examples'),
      prereqs: jsonList(json, 'prereqs')
          .map((value) => KnowledgePoint.fromJson(asJsonObject(value)))
          .toList(growable: false),
      successors: jsonList(json, 'successors')
          .map((value) => KnowledgePoint.fromJson(asJsonObject(value)))
          .toList(growable: false),
      myStats: KnowledgeStats.fromJson(asJsonObject(json['my_stats'])),
    );
  }

  final KnowledgePoint kp;
  final String summary;
  final List<String> formulas;
  final List<String> examples;
  final List<KnowledgePoint> prereqs;
  final List<KnowledgePoint> successors;
  final KnowledgeStats myStats;
}

class LineageNode {
  const LineageNode({
    required this.kp,
    this.depth = 0,
    this.edgeType = '',
    this.myStatus = '',
  });

  factory LineageNode.fromJson(JsonObject json) {
    return LineageNode(
      kp: KnowledgePoint.fromJson(asJsonObject(json['kp'])),
      depth: jsonInt(json, 'depth'),
      edgeType: jsonString(json, 'edge_type'),
      myStatus: jsonString(json, 'my_status'),
    );
  }

  final KnowledgePoint kp;
  final int depth;
  final String edgeType;
  final String myStatus;
}

class KnowledgeLineage {
  const KnowledgeLineage({
    required this.rootId,
    this.prereqChain = const <LineageNode>[],
    this.successors = const <LineageNode>[],
  });

  factory KnowledgeLineage.fromJson(JsonObject json) {
    return KnowledgeLineage(
      rootId: jsonInt(json, 'root_id'),
      prereqChain: jsonList(json, 'prereq_chain')
          .map((value) => LineageNode.fromJson(asJsonObject(value)))
          .toList(growable: false),
      successors: jsonList(json, 'successors')
          .map((value) => LineageNode.fromJson(asJsonObject(value)))
          .toList(growable: false),
    );
  }

  final int rootId;
  final List<LineageNode> prereqChain;
  final List<LineageNode> successors;
}

class WeakPrereq {
  const WeakPrereq({
    required this.kp,
    this.depth = 0,
    this.unmasteredCount = 0,
    this.totalLapses = 0,
  });

  factory WeakPrereq.fromJson(JsonObject json) {
    return WeakPrereq(
      kp: KnowledgePoint.fromJson(asJsonObject(json['kp'])),
      depth: jsonInt(json, 'depth'),
      unmasteredCount: jsonInt(json, 'unmastered_count'),
      totalLapses: jsonInt(json, 'total_lapses'),
    );
  }

  final KnowledgePoint kp;
  final int depth;
  final int unmasteredCount;
  final int totalLapses;
}

class KnowledgeDiagnosis {
  const KnowledgeDiagnosis({
    required this.kpId,
    this.weakPrereqs = const <WeakPrereq>[],
    this.advice = '',
  });

  factory KnowledgeDiagnosis.fromJson(JsonObject json) {
    return KnowledgeDiagnosis(
      kpId: jsonInt(json, 'kp_id'),
      weakPrereqs: jsonList(json, 'weak_prereqs')
          .map((value) => WeakPrereq.fromJson(asJsonObject(value)))
          .toList(growable: false),
      advice: jsonString(json, 'advice'),
    );
  }

  final int kpId;
  final List<WeakPrereq> weakPrereqs;
  final String advice;
}

class KnowledgeResult<T> {
  const KnowledgeResult({required this.data, required this.authoritative});

  final T data;
  final bool authoritative;
}
