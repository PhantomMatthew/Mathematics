import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/knowledge.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/knowledge/knowledge_graph_page.dart';
import 'package:math_mistakes/features/knowledge/knowledge_point_detail_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class KnowledgePage extends StatefulWidget {
  const KnowledgePage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<KnowledgePage> createState() => _KnowledgePageState();
}

class _KnowledgePageState extends State<KnowledgePage> {
  AppRepository? _repository;
  int _loadedRevision = -1;
  int _loadGeneration = 0;
  int _treeGeneration = 0;
  bool _loading = true;
  bool _treeLoading = false;
  Object? _error;
  AppCatalog? _catalog;
  KnowledgeTree? _tree;
  bool _authoritative = false;
  int? _selectedSubjectId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context);
    final revision = AppScope.controllerOf(context).dataRevision;
    if (_repository != repository || _loadedRevision != revision) {
      _repository = repository;
      _loadedRevision = revision;
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: widget.embedded ? 48 : null,
        title: widget.embedded ? null : const Text('知识'),
        actions: [
          IconButton(
            key: const ValueKey('knowledgeGraphButton'),
            tooltip: '知识图谱',
            icon: const Icon(Icons.hub_outlined),
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) =>
                    KnowledgeGraphPage(initialSubjectId: _selectedSubjectId),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    final catalog = _catalog;
    if (catalog == null) {
      return Center(
        child: Text(_error == null ? '暂无知识目录' : friendlyErrorMessage(_error!)),
      );
    }
    if (catalog.subjects.isEmpty) {
      return const Center(child: Text('暂无知识目录'));
    }
    final subjects = [...catalog.subjects]..sort(_compareSubjects);
    final pointsById = <int, KnowledgePoint>{
      for (final point in catalog.knowledgePoints) point.id: point,
    };
    final selectedSubjectId = _selectedSubjectId ?? subjects.first.id;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        DropdownButtonFormField<int>(
          key: const ValueKey('knowledgeSubjectField'),
          initialValue: selectedSubjectId,
          decoration: const InputDecoration(labelText: '学科'),
          items: [
            for (final subject in subjects)
              DropdownMenuItem(value: subject.id, child: Text(subject.name)),
          ],
          onChanged: _selectSubject,
        ),
        if (_treeLoading) const LinearProgressIndicator(),
        if (_tree != null)
          Card(
            key: const ValueKey('knowledgeOverlaySource'),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_authoritative ? '服务端权威掌握数据' : '本地近似染色（非服务端诊断）'),
            ),
          ),
        if (_error != null && _tree == null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(friendlyErrorMessage(_error!)),
            ),
          ),
        ..._subjectChildren(
          selectedSubjectId,
          catalog.selectableKnowledgePoints,
          pointsById,
        ),
      ],
    );
  }

  List<Widget> _subjectChildren(
    int subjectId,
    List<KnowledgePoint> allPoints,
    Map<int, KnowledgePoint> pointsById,
  ) {
    final points = allPoints
        .where((point) => point.subjectId == subjectId)
        .toList();
    if (points.isEmpty) {
      return const [Padding(padding: EdgeInsets.all(16), child: Text('暂无知识点'))];
    }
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
    return [
      for (final point in roots) _buildPoint(point, children, const <int>{}),
    ];
  }

  Widget _buildPoint(
    KnowledgePoint point,
    Map<int, List<KnowledgePoint>> children,
    Set<int> path,
  ) {
    if (path.contains(point.id)) {
      return const SizedBox.shrink();
    }
    final nextPath = {...path, point.id};
    final pointChildren = children[point.id] ?? const <KnowledgePoint>[];
    final overlay = _overlayFor(point.id);
    final subtitle = overlay == null
        ? null
        : Text(
            '错题 ${overlay.mistakeCount} · 未掌握 ${overlay.unmasteredCount} · ${overlay.status}',
          );
    if (pointChildren.isEmpty) {
      return ListTile(
        key: ValueKey('knowledgePoint_${point.id}'),
        dense: true,
        leading: const Icon(Icons.circle, size: 10),
        title: Text(point.name),
        subtitle: subtitle,
        onTap: () => _openPoint(point.id),
      );
    }
    return ExpansionTile(
      key: ValueKey('knowledgePoint_${point.id}'),
      initiallyExpanded: true,
      leading: const Icon(Icons.account_tree_outlined),
      title: Text(point.name),
      subtitle: subtitle,
      trailing: IconButton(
        key: ValueKey('knowledgeDetail_${point.id}'),
        tooltip: '知识点详情',
        onPressed: () => _openPoint(point.id),
        icon: const Icon(Icons.chevron_right),
      ),
      children: [
        for (final child in pointChildren)
          _buildPoint(child, children, nextPath),
      ],
    );
  }

  static bool _hasValidParent(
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

  Future<void> _load() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    final generation = ++_loadGeneration;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final catalog = await repository.fetchCatalog();
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      final subjects = [...catalog.subjects]..sort(_compareSubjects);
      final selected =
          subjects.any((subject) => subject.id == _selectedSubjectId)
          ? _selectedSubjectId
          : subjects.isEmpty
          ? null
          : subjects.first.id;
      setState(() {
        _catalog = catalog;
        _selectedSubjectId = selected;
      });
      if (selected != null) {
        await _loadTree(selected);
      }
    } catch (error) {
      if (mounted && generation == _loadGeneration) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  void _selectSubject(int? value) {
    if (value == null || value == _selectedSubjectId) {
      return;
    }
    setState(() => _selectedSubjectId = value);
    _loadTree(value);
  }

  Future<void> _loadTree([int? subjectId]) async {
    final repository = _repository;
    final id = subjectId ?? _selectedSubjectId;
    if (repository == null || id == null) {
      return;
    }
    final generation = ++_treeGeneration;
    if (mounted) {
      setState(() {
        _treeLoading = true;
        _tree = null;
        _error = null;
      });
    }
    try {
      final result = await repository.knowledge.getKnowledgeTree(id);
      if (!mounted || generation != _treeGeneration) {
        return;
      }
      setState(() {
        _tree = result.data;
        _authoritative = result.authoritative;
      });
    } catch (error) {
      if (mounted && generation == _treeGeneration) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted && generation == _treeGeneration) {
        setState(() => _treeLoading = false);
      }
    }
  }

  KnowledgeStats? _overlayFor(int id) {
    final tree = _tree;
    if (tree == null) {
      return null;
    }
    KnowledgeStats? visit(List<KnowledgeNode> nodes) {
      for (final node in nodes) {
        if (node.kp.id == id) {
          return node.overlay;
        }
        final nested = visit(node.children);
        if (nested != null) {
          return nested;
        }
      }
      return null;
    }

    return visit(tree.nodes);
  }

  Future<void> _openPoint(int id) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => KnowledgePointDetailPage(pointId: id)),
    );
  }

  static int _compareSubjects(Subject left, Subject right) {
    final byOrder = (left.sortOrder ?? 0).compareTo(right.sortOrder ?? 0);
    if (byOrder != 0) {
      return byOrder;
    }
    final byName = left.name.compareTo(right.name);
    return byName != 0 ? byName : left.id.compareTo(right.id);
  }

  static int _comparePoints(KnowledgePoint left, KnowledgePoint right) {
    final byOrder = (left.sortOrder ?? 0).compareTo(right.sortOrder ?? 0);
    if (byOrder != 0) {
      return byOrder;
    }
    final byName = left.name.compareTo(right.name);
    return byName != 0 ? byName : left.id.compareTo(right.id);
  }
}
