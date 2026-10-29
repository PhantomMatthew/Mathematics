import 'dart:async';

import 'package:dio/dio.dart';
import 'package:math_mistakes/core/knowledge/knowledge_tree.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/curriculum.dart';
import 'package:math_mistakes/core/models/knowledge.dart';
import 'package:math_mistakes/data/db/local_store.dart';

abstract interface class KnowledgeApi {
  Future<KnowledgeTree> getKnowledgeTree(
    int subjectId, {
    int? curriculumId,
    CancelToken? cancelToken,
  });

  Future<CurriculumOverview> getCurricula({CancelToken? cancelToken});

  Future<List<CurriculumSelection>> setCurriculumSelection({
    required int subjectId,
    required int curriculumId,
    CancelToken? cancelToken,
  });

  Future<List<KpMapping>> getKnowledgeMappings(
    int id, {
    CancelToken? cancelToken,
  });

  Future<KnowledgePointDetail> getKnowledgePoint(
    int id, {
    CancelToken? cancelToken,
  });

  Future<KnowledgeLineage> getKnowledgeLineage(
    int id, {
    String direction = 'both',
    int maxDepth = 6,
    CancelToken? cancelToken,
  });

  Future<KnowledgeDiagnosis> getKnowledgeDiagnosis(
    int id, {
    CancelToken? cancelToken,
  });
}

class KnowledgeRepository {
  KnowledgeRepository({required KnowledgeApi api, required LocalStore store})
    : _api = api,
      _store = store;

  final KnowledgeApi _api;
  final LocalStore _store;

  final _SelectionCache _cache = _SelectionCache();

  /// Last known per-subject curriculum selection; empty until loaded.
  Map<int, int> get cachedSelections => _cache.selections;

  void resetSelections() => _cache.reset();

  /// Loads selections once (bounded wait) so pickers can filter by textbook;
  /// failures fall back to "all curricula" and are retried after a cooldown.
  Future<Map<int, int>> ensureSelections({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final cache = _cache;
    final now = DateTime.now();
    if (!cache.loaded &&
        (cache.failedAt == null ||
            now.difference(cache.failedAt!) > const Duration(seconds: 60))) {
      cache.pending ??= _api
          .getCurricula()
          .then((overview) => cache.update(overview.selections))
          .catchError((Object _) {
            cache.failedAt = DateTime.now();
          })
          .whenComplete(() => cache.pending = null);
      try {
        await cache.pending!.timeout(timeout);
      } on TimeoutException {
        cache.failedAt = DateTime.now();
      }
    }
    return cache.selections;
  }

  Future<CurriculumOverview> loadCurricula({CancelToken? cancelToken}) async {
    try {
      final overview = await _api.getCurricula(cancelToken: cancelToken);
      _cache.update(overview.selections);
      return overview;
    } catch (_) {
      final cached = await _store.fetchCurricula();
      if (cached.isEmpty) {
        rethrow;
      }
      return CurriculumOverview(
        curricula: cached,
        selections: [
          for (final entry in cachedSelections.entries)
            CurriculumSelection(
              subjectId: entry.key,
              curriculumId: entry.value,
            ),
        ],
        fromCache: true,
      );
    }
  }

  Future<List<CurriculumSelection>> selectCurriculum(
    int subjectId,
    int curriculumId, {
    CancelToken? cancelToken,
  }) async {
    final selections = await _api.setCurriculumSelection(
      subjectId: subjectId,
      curriculumId: curriculumId,
      cancelToken: cancelToken,
    );
    _cache.update(selections);
    return selections;
  }

  Future<List<KpMapping>> getMappings(
    int kpId, {
    CancelToken? cancelToken,
  }) async {
    try {
      return await _api.getKnowledgeMappings(kpId, cancelToken: cancelToken);
    } catch (_) {
      return _localMappings(kpId);
    }
  }

  Future<List<KpMapping>> _localMappings(int kpId) async {
    final records = await _store.fetchKpMappings();
    final points = await _store.fetchKnowledgePoints();
    final byId = {for (final point in points) point.id: point};
    final result = <KpMapping>[];
    for (final record in records) {
      final otherId = record.fromKp == kpId
          ? record.toKp
          : record.toKp == kpId
          ? record.fromKp
          : null;
      final other = otherId == null ? null : byId[otherId];
      if (other != null) {
        result.add(
          KpMapping(
            kp: other,
            relation: record.relation,
            weight: record.weight,
          ),
        );
      }
    }
    result.sort((left, right) {
      final byRelation = (left.relation == KpMappingRelation.equivalent ? 0 : 1)
          .compareTo(right.relation == KpMappingRelation.equivalent ? 0 : 1);
      return byRelation != 0 ? byRelation : right.weight.compareTo(left.weight);
    });
    return result;
  }

  Future<KnowledgeResult<KnowledgeTree>> getKnowledgeTree(
    int subjectId, {
    int? curriculumId,
    CancelToken? cancelToken,
  }) async {
    try {
      final tree = await _api.getKnowledgeTree(
        subjectId,
        curriculumId: curriculumId,
        cancelToken: cancelToken,
      );
      return KnowledgeResult(data: tree, authoritative: true);
    } catch (_) {
      final subjects = await _store.fetchSubjects();
      if (subjects.every((subject) => subject.id != subjectId)) {
        rethrow;
      }
      final points = await _store.fetchKnowledgePoints();
      final overlays = await _approximateOverlays();
      return KnowledgeResult(
        data: KnowledgeTree(
          subjectId: subjectId,
          nodes: buildKnowledgeSubjectTree(
            subjectId,
            points,
            overlays: overlays,
          ),
        ),
        authoritative: false,
      );
    }
  }

  Future<KnowledgeResult<KnowledgePointDetail>> getKnowledgePointDetail(
    int id, {
    CancelToken? cancelToken,
  }) async {
    try {
      final detail = await _api.getKnowledgePoint(id, cancelToken: cancelToken);
      return KnowledgeResult(data: detail, authoritative: true);
    } catch (_) {
      final point = await _localPoint(id);
      final overlays = await _approximateOverlays();
      final edges = await _store.fetchKnowledgeEdges();
      final points = await _store.fetchKnowledgePoints();
      final prereqs = <KnowledgePoint>[];
      final successors = <KnowledgePoint>[];
      for (final edge in edges) {
        if (edge.toKp == id && edge.fromKp != null) {
          final prereq = _pointById(points, edge.fromKp!);
          if (prereq != null) {
            prereqs.add(prereq);
          }
        }
        if (edge.fromKp == id && edge.toKp != null) {
          final successor = _pointById(points, edge.toKp!);
          if (successor != null) {
            successors.add(successor);
          }
        }
      }
      return KnowledgeResult(
        data: KnowledgePointDetail(
          kp: point,
          prereqs: prereqs,
          successors: successors,
          myStats: overlays[id] ?? const KnowledgeStats(),
        ),
        authoritative: false,
      );
    }
  }

  Future<KnowledgeResult<KnowledgeLineage>> getKnowledgeLineage(
    int id, {
    String direction = 'both',
    int maxDepth = 6,
    CancelToken? cancelToken,
  }) async {
    try {
      final lineage = await _api.getKnowledgeLineage(
        id,
        direction: direction,
        maxDepth: maxDepth,
        cancelToken: cancelToken,
      );
      return KnowledgeResult(data: lineage, authoritative: true);
    } catch (_) {
      await _localPoint(id);
      return KnowledgeResult(
        data: await _localLineage(id, direction, maxDepth),
        authoritative: false,
      );
    }
  }

  Future<KnowledgeResult<KnowledgeDiagnosis>> getKnowledgeDiagnosis(
    int id, {
    CancelToken? cancelToken,
  }) async {
    try {
      final diagnosis = await _api.getKnowledgeDiagnosis(
        id,
        cancelToken: cancelToken,
      );
      return KnowledgeResult(data: diagnosis, authoritative: true);
    } catch (_) {
      await _localPoint(id);
      final overlays = await _approximateOverlays();
      final lineage = await _localLineage(id, 'prereq', 6);
      final weak = lineage.prereqChain
          .where((node) => (overlays[node.kp.id]?.unmasteredCount ?? 0) > 0)
          .map(
            (node) => WeakPrereq(
              kp: node.kp,
              depth: node.depth,
              unmasteredCount: overlays[node.kp.id]!.unmasteredCount,
            ),
          )
          .toList(growable: false);
      return KnowledgeResult(
        data: KnowledgeDiagnosis(
          kpId: id,
          weakPrereqs: weak,
          advice: '本地近似：优先复习未掌握的前置知识点；这不是服务端诊断。',
        ),
        authoritative: false,
      );
    }
  }

  Future<KnowledgeLineage> _localLineage(
    int id,
    String direction,
    int maxDepth,
  ) async {
    final overlays = await _approximateOverlays();
    final edges = await _store.fetchKnowledgeEdges();
    final points = await _store.fetchKnowledgePoints();
    return KnowledgeLineage(
      rootId: id,
      prereqChain: direction == 'successors'
          ? const []
          : _walkLineage(id, edges, points, overlays, true, maxDepth),
      successors: direction == 'prereq'
          ? const []
          : _walkLineage(id, edges, points, overlays, false, maxDepth),
    );
  }

  /// Mastery overlay derived from local mistakes (not a server diagnosis).
  Future<Map<int, KnowledgeStats>> localOverlays() => _approximateOverlays();

  Future<Map<int, KnowledgeStats>> _approximateOverlays() async {
    final mistakes = await _store.fetchMistakes();
    final counts = <int, List<int>>{};
    for (final mistake in mistakes) {
      if (mistake.isArchived) {
        continue;
      }
      for (final kpId in mistake.kpIds.toSet()) {
        final current = counts.putIfAbsent(kpId, () => [0, 0]);
        current[0] += 1;
        if (mistake.mastery != 'MASTERED') {
          current[1] += 1;
        }
      }
    }
    return {
      for (final entry in counts.entries)
        entry.key: KnowledgeStats(
          mistakeCount: entry.value[0],
          unmasteredCount: entry.value[1],
          status: entry.value[1] == 0
              ? KnowledgeOverlayStatus.mastered
              : KnowledgeOverlayStatus.hasMistakes,
        ),
    };
  }

  Future<KnowledgePoint> _localPoint(int id) async {
    final points = await _store.fetchKnowledgePoints();
    final point = _pointById(points, id);
    if (point == null) {
      throw StateError('Knowledge point $id is unavailable offline.');
    }
    return point;
  }

  List<LineageNode> _walkLineage(
    int rootId,
    List<KnowledgeEdge> edges,
    List<KnowledgePoint> points,
    Map<int, KnowledgeStats> overlays,
    bool prereq,
    int maxDepth,
  ) {
    final result = <LineageNode>[];
    final visited = <int>{rootId};
    var frontier = <int>[rootId];
    var depth = 1;
    while (frontier.isNotEmpty && depth <= maxDepth) {
      final next = <int>[];
      for (final current in frontier) {
        for (final edge in edges) {
          final candidate = prereq
              ? (edge.toKp == current ? edge.fromKp : null)
              : (edge.fromKp == current ? edge.toKp : null);
          if (candidate == null || !visited.add(candidate)) {
            continue;
          }
          next.add(candidate);
          result.add(
            LineageNode(
              kp:
                  _pointById(points, candidate) ??
                  KnowledgePoint(id: candidate),
              depth: depth,
              edgeType: edge.type ?? '',
              myStatus:
                  overlays[candidate]?.status ??
                  KnowledgeOverlayStatus.untouched,
            ),
          );
        }
      }
      frontier = next;
      depth += 1;
    }
    return result;
  }

  static KnowledgePoint? _pointById(List<KnowledgePoint> points, int id) {
    for (final point in points) {
      if (point.id == id) {
        return point;
      }
    }
    return null;
  }
}

class _SelectionCache {
  Map<int, int> selections = const <int, int>{};
  bool loaded = false;
  DateTime? failedAt;
  Future<void>? pending;

  void reset() {
    selections = const <int, int>{};
    loaded = false;
    failedAt = null;
  }

  void update(List<CurriculumSelection> list) {
    selections = Map.unmodifiable({
      for (final selection in list)
        if (selection.curriculumId > 0)
          selection.subjectId: selection.curriculumId,
    });
    loaded = true;
    failedAt = null;
  }
}
