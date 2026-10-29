import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/knowledge.dart';

List<KnowledgeNode> buildKnowledgeSubjectTree(
  int subjectId,
  Iterable<KnowledgePoint> allPoints, {
  Map<int, KnowledgeStats> overlays = const <int, KnowledgeStats>{},
}) {
  final pointsById = <int, KnowledgePoint>{
    for (final point in allPoints) point.id: point,
  };
  final points = allPoints
      .where((point) => point.subjectId == subjectId)
      .toList();
  final children = <int, List<KnowledgePoint>>{};
  final roots = <KnowledgePoint>[];
  for (final point in points) {
    if (_hasValidParent(point, pointsById)) {
      children.putIfAbsent(point.parentId!, () => []).add(point);
    } else {
      roots.add(point);
    }
  }
  for (final siblings in children.values) {
    siblings.sort(_comparePoints);
  }
  roots.sort(_comparePoints);
  return roots
      .map((point) => _buildNode(point, children, const <int>{}, overlays))
      .toList(growable: false);
}

KnowledgeNode _buildNode(
  KnowledgePoint point,
  Map<int, List<KnowledgePoint>> children,
  Set<int> path,
  Map<int, KnowledgeStats> overlays,
) {
  if (path.contains(point.id)) {
    return KnowledgeNode(
      kp: point,
      overlay: overlays[point.id] ?? const KnowledgeStats(),
    );
  }
  final nextPath = {...path, point.id};
  final pointChildren = children[point.id] ?? const <KnowledgePoint>[];
  return KnowledgeNode(
    kp: point,
    overlay: overlays[point.id] ?? const KnowledgeStats(),
    children: pointChildren
        .map((child) => _buildNode(child, children, nextPath, overlays))
        .toList(growable: false),
  );
}

bool _hasValidParent(
  KnowledgePoint point,
  Map<int, KnowledgePoint> pointsById,
) {
  final parentId = point.parentId;
  if (parentId == null || parentId == point.id) {
    return false;
  }
  final parent = pointsById[parentId];
  if (parent == null || parent.subjectId != point.subjectId) {
    return false;
  }
  final visited = <int>{};
  int? currentId = point.id;
  while (currentId != null) {
    if (!visited.add(currentId)) {
      return false;
    }
    final current = pointsById[currentId];
    if (current == null || current.subjectId != point.subjectId) {
      return false;
    }
    currentId = current.parentId;
  }
  return true;
}

int _comparePoints(KnowledgePoint left, KnowledgePoint right) {
  final byOrder = (left.sortOrder ?? 0).compareTo(right.sortOrder ?? 0);
  if (byOrder != 0) {
    return byOrder;
  }
  final byName = left.name.compareTo(right.name);
  return byName != 0 ? byName : left.id.compareTo(right.id);
}
