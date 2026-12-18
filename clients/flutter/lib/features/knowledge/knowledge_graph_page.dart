import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:math_mistakes/core/graph/knowledge_graph.dart';
import 'package:math_mistakes/core/models/knowledge.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/knowledge/knowledge_point_detail_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

typedef GraphLayoutRunner =
    Future<Map<int, List<double>>> Function(GraphLayoutInput input);

Future<Map<int, List<double>>> _computeLayout(GraphLayoutInput input) =>
    compute(layoutKnowledgeGraph, input);

/// Replaceable so widget tests can lay out inline instead of in an isolate.
@visibleForTesting
GraphLayoutRunner knowledgeGraphLayoutRunner = _computeLayout;

const double _nodeWidth = 124;
const double _nodeHeight = 44;
const double _canvasPadding = 120;

/// Pan/zoom network view of the level-3 prerequisite graph.
///
/// Budget: at most [kMaxRenderedNodes] node widgets, one edge painter that
/// repaints only on drag, and layout in an isolate. Graphs over
/// [kFullGraphNodeLimit] nodes need a chapter or focus first.
class KnowledgeGraphPage extends StatefulWidget {
  const KnowledgeGraphPage({
    super.key,
    this.initialSubjectId,
    this.initialFocusId,
    this.layoutRunner,
    this.embedded = false,
  });

  final int? initialSubjectId;
  final int? initialFocusId;
  final GraphLayoutRunner? layoutRunner;
  final bool embedded;

  @override
  State<KnowledgeGraphPage> createState() => _KnowledgeGraphPageState();
}

class _KnowledgeGraphPageState extends State<KnowledgeGraphPage> {
  final TransformationController _transform = TransformationController();
  final ValueNotifier<int> _repaint = ValueNotifier<int>(0);
  AppRepository? _repository;
  int _loadedRevision = -1;
  int _generation = 0;
  bool _loading = true;
  Object? _error;
  AppCatalog? _catalog;
  Map<int, KnowledgeStats> _overlays = const {};
  int? _subjectId;
  int? _focusId;
  int? _chapterId;
  int _hops = 2;
  GraphDirection _direction = GraphDirection.both;
  KnowledgeGraph? _graph;
  GraphSubset? _subset;
  int? _scopeRequiredCount;
  Map<int, Offset> _positions = const {};
  Size _canvas = Size.zero;
  bool _draggingNode = false;

  @override
  void initState() {
    super.initState();
    _subjectId = widget.initialSubjectId;
    _focusId = widget.initialFocusId;
  }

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
  void dispose() {
    _generation++;
    _transform.dispose();
    _repaint.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final catalog = await repository.fetchCatalog();
      final overlays = await repository.knowledge.localOverlays();
      if (!mounted || generation != _generation) {
        return;
      }
      final subjects = [...catalog.subjects]
        ..sort((a, b) => (a.sortOrder ?? 0).compareTo(b.sortOrder ?? 0));
      if (!subjects.any((subject) => subject.id == _subjectId)) {
        final focus = catalog.knowledgePoints
            .where((point) => point.id == _focusId)
            .firstOrNull;
        _subjectId = focus?.subjectId ?? subjects.firstOrNull?.id;
      }
      _catalog = catalog;
      _overlays = overlays;
      await _rebuild(generation);
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _error = error;
          _loading = false;
        });
      }
    }
  }

  Future<void> _rebuild([int? existing]) async {
    final catalog = _catalog;
    if (catalog == null) {
      return;
    }
    final generation = existing ?? ++_generation;
    setState(() => _loading = true);
    final graph = KnowledgeGraph.build(
      points: catalog.selectableKnowledgePoints,
      edges: catalog.knowledgeEdges,
      subjectId: _subjectId,
    );
    GraphSubset? subset;
    int? required;
    try {
      subset = graph.select(
        focusId: _focusId,
        chapterId: _chapterId,
        hops: _hops,
        direction: _direction,
      );
    } on GraphScopeRequired catch (error) {
      required = error.nodeCount;
    }
    Map<int, List<double>> layout = const {};
    if (subset != null && subset.nodes.isNotEmpty) {
      layout = await (widget.layoutRunner ?? knowledgeGraphLayoutRunner)(
        GraphLayoutInput.fromSubset(subset),
      );
    }
    if (!mounted || generation != _generation) {
      return;
    }
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = -double.infinity;
    var maxY = -double.infinity;
    for (final p in layout.values) {
      minX = math.min(minX, p[0]);
      maxX = math.max(maxX, p[0]);
      minY = math.min(minY, p[1]);
      maxY = math.max(maxY, p[1]);
    }
    final hasLayout = layout.isNotEmpty;
    setState(() {
      _graph = graph;
      _subset = subset;
      _scopeRequiredCount = required;
      _positions = {
        for (final entry in layout.entries)
          entry.key: Offset(
            entry.value[0] - minX + _canvasPadding,
            entry.value[1] - minY + _canvasPadding,
          ),
      };
      _canvas = hasLayout
          ? Size(
              maxX - minX + _canvasPadding * 2,
              maxY - minY + _canvasPadding * 2,
            )
          : Size.zero;
      _transform.value = Matrix4.identity();
      _loading = false;
      _repaint.value++;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: widget.embedded ? null : AppBar(title: const Text('知识图谱')),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          _buildControls(),
          Expanded(child: _buildCanvas()),
          _buildLegend(),
        ],
      ),
    );
  }

  Widget _buildControls() {
    final catalog = _catalog;
    if (catalog == null) {
      return const SizedBox.shrink();
    }
    final graph = _graph;
    final subjects = [...catalog.subjects]
      ..sort((a, b) => (a.sortOrder ?? 0).compareTo(b.sortOrder ?? 0));
    final focus = _focusId == null ? null : graph?.nodes[_focusId];
    final chapters = graph?.chapterIds ?? const <int>[];
    final byId = {for (final p in catalog.knowledgePoints) p.id: p};
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          DropdownButton<int>(
            key: const ValueKey('graphSubjectField'),
            value: subjects.any((s) => s.id == _subjectId) ? _subjectId : null,
            hint: const Text('学科'),
            items: [
              for (final subject in subjects)
                DropdownMenuItem(value: subject.id, child: Text(subject.name)),
            ],
            onChanged: (value) {
              if (value != null && value != _subjectId) {
                _subjectId = value;
                _focusId = null;
                _chapterId = null;
                _rebuild();
              }
            },
          ),
          if (chapters.isNotEmpty)
            DropdownButton<int?>(
              key: const ValueKey('graphChapterField'),
              value: chapters.contains(_chapterId) ? _chapterId : null,
              hint: const Text('章节'),
              items: [
                const DropdownMenuItem<int?>(value: null, child: Text('全部章节')),
                for (final id in chapters)
                  DropdownMenuItem<int?>(
                    value: id,
                    child: Text(byId[id]?.name ?? '章节 $id'),
                  ),
              ],
              onChanged: (value) {
                _chapterId = value;
                _focusId = null;
                _rebuild();
              },
            ),
          if (focus != null) ...[
            InputChip(
              key: const ValueKey('graphFocusChip'),
              label: Text('聚焦：${focus.name}'),
              onDeleted: () {
                _focusId = null;
                _rebuild();
              },
            ),
            SegmentedButton<GraphDirection>(
              key: const ValueKey('graphDirection'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: GraphDirection.up, label: Text('前置')),
                ButtonSegment(value: GraphDirection.both, label: Text('双向')),
                ButtonSegment(value: GraphDirection.down, label: Text('后续')),
              ],
              selected: {_direction},
              onSelectionChanged: (value) {
                _direction = value.first;
                _rebuild();
              },
            ),
            SegmentedButton<int>(
              key: const ValueKey('graphHops'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 1, label: Text('1 跳')),
                ButtonSegment(value: 2, label: Text('2 跳')),
                ButtonSegment(value: 3, label: Text('3 跳')),
              ],
              selected: {_hops},
              onSelectionChanged: (value) {
                _hops = value.first;
                _rebuild();
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCanvas() {
    if (_error != null && _catalog == null) {
      return Center(child: Text(friendlyErrorMessage(_error!)));
    }
    final required = _scopeRequiredCount;
    if (required != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '知识点共 $required 个，过多无法整体绘制。请选择章节，或长按知识点后聚焦。',
            key: const ValueKey('graphScopeRequired'),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final subset = _subset;
    if (subset == null || subset.nodes.isEmpty) {
      return Center(
        child: Text(
          _loading ? '' : '暂无可展示的知识点关系',
          key: const ValueKey('graphEmpty'),
        ),
      );
    }
    return Column(
      children: [
        if (subset.truncated)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              '范围过大，仅显示前 $kMaxRenderedNodes 个知识点。缩小章节或跳数可查看全部。',
              key: const ValueKey('graphTruncated'),
            ),
          ),
        Expanded(
          child: ClipRect(
            child: InteractiveViewer(
              key: const ValueKey('graphViewer'),
              transformationController: _transform,
              constrained: false,
              panEnabled: !_draggingNode,
              scaleEnabled: !_draggingNode,
              minScale: 0.2,
              maxScale: 3,
              boundaryMargin: const EdgeInsets.all(400),
              child: SizedBox(
                width: _canvas.width,
                height: _canvas.height,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: _EdgePainter(
                            edges: subset.edges,
                            positions: () => _positions,
                            color: Theme.of(context).colorScheme.outline,
                            repaint: _repaint,
                          ),
                        ),
                      ),
                    ),
                    for (final node in subset.nodes)
                      if (_positions[node.id] case final center?)
                        _buildNode(node, center),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildNode(GraphNode node, Offset center) {
    final stats = _overlays[node.id];
    final status = stats?.status ?? KnowledgeOverlayStatus.untouched;
    final focused = node.id == _focusId;
    final scheme = Theme.of(context).colorScheme;
    final label = StringBuffer('知识点 ${node.name}，${_statusLabel(status)}');
    if (stats != null) {
      label.write('，错题 ${stats.mistakeCount}，未掌握 ${stats.unmasteredCount}');
    }
    return Positioned(
      key: ValueKey('graphNodePos_${node.id}'),
      left: center.dx - _nodeWidth / 2,
      top: center.dy - _nodeHeight / 2,
      width: _nodeWidth,
      height: _nodeHeight,
      child: Semantics(
        label: label.toString(),
        hint: '点击查看详情，长按聚焦，拖动调整位置',
        button: true,
        excludeSemantics: true,
        onTap: () => _open(node.id),
        onLongPress: () => _focus(node.id),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => setState(() => _draggingNode = true),
          onPointerMove: (event) => _dragNode(node.id, event.delta),
          onPointerUp: (_) => setState(() => _draggingNode = false),
          onPointerCancel: (_) => setState(() => _draggingNode = false),
          child: GestureDetector(
            key: ValueKey('graphNode_${node.id}'),
            behavior: HitTestBehavior.opaque,
            onTap: () => _open(node.id),
            onLongPress: () => _focus(node.id),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: _statusColor(status),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: focused ? scheme.primary : scheme.outlineVariant,
                  width: focused ? 3 : 1,
                ),
              ),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    node.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12, color: Colors.black87),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _dragNode(int id, Offset screenDelta) {
    final current = _positions[id];
    if (current == null) {
      return;
    }
    final scale = _transform.value.getMaxScaleOnAxis();
    _positions = {..._positions, id: current + screenDelta / scale};
    setState(() => _repaint.value++);
  }

  Widget _buildLegend() {
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Wrap(
        key: const ValueKey('graphLegend'),
        spacing: 12,
        children: [
          for (final status in const [
            KnowledgeOverlayStatus.weak,
            KnowledgeOverlayStatus.hasMistakes,
            KnowledgeOverlayStatus.mastered,
            KnowledgeOverlayStatus.untouched,
          ])
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(width: 12, height: 12, color: _statusColor(status)),
                const SizedBox(width: 4),
                Text(
                  _statusLabel(status),
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          const Text('本地近似染色', style: TextStyle(fontSize: 12)),
        ],
      ),
    );
  }

  void _focus(int id) {
    _focusId = id;
    _chapterId = null;
    _rebuild();
  }

  Future<void> _open(int id) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => KnowledgePointDetailPage(pointId: id)),
    );
  }

  static String _statusLabel(String status) => switch (status) {
    KnowledgeOverlayStatus.weak => '薄弱',
    KnowledgeOverlayStatus.hasMistakes => '有错题',
    KnowledgeOverlayStatus.mastered => '已掌握',
    _ => '未涉及',
  };

  static Color _statusColor(String status) => switch (status) {
    KnowledgeOverlayStatus.weak => const Color(0xFFEF9A9A),
    KnowledgeOverlayStatus.hasMistakes => const Color(0xFFFFCC80),
    KnowledgeOverlayStatus.mastered => const Color(0xFFA5D6A7),
    _ => const Color(0xFFE0E0E0),
  };
}

class _EdgePainter extends CustomPainter {
  _EdgePainter({
    required this.edges,
    required this.positions,
    required this.color,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final List<GraphEdge> edges;
  final Map<int, Offset> Function() positions;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final points = positions();
    for (final edge in edges) {
      final from = points[edge.from];
      final to = points[edge.to];
      if (from == null || to == null) {
        continue;
      }
      final paint = Paint()
        ..color = edge.type == GraphEdgeType.extendsType
            ? Colors.indigo.shade300
            : color
        ..strokeWidth = edge.type == GraphEdgeType.prerequisite ? 2 : 1.4
        ..style = PaintingStyle.stroke;
      final start = _anchor(from, to);
      final end = _anchor(to, from);
      if (edge.type == GraphEdgeType.related) {
        _dashed(canvas, start, end, paint);
      } else {
        canvas.drawLine(start, end, paint);
        _arrow(canvas, start, end, paint);
      }
    }
  }

  Offset _anchor(Offset center, Offset toward) {
    final delta = toward - center;
    if (delta == Offset.zero) {
      return center;
    }
    final scale = math.min(
      delta.dx == 0 ? double.infinity : (_nodeWidth / 2) / delta.dx.abs(),
      delta.dy == 0 ? double.infinity : (_nodeHeight / 2) / delta.dy.abs(),
    );
    return center + delta * scale;
  }

  void _arrow(Canvas canvas, Offset start, Offset end, Paint paint) {
    final angle = (end - start).direction;
    for (final side in const [-0.4, 0.4]) {
      canvas.drawLine(end, end - Offset.fromDirection(angle + side, 9), paint);
    }
  }

  void _dashed(Canvas canvas, Offset start, Offset end, Paint paint) {
    final length = (end - start).distance;
    if (length == 0) {
      return;
    }
    final direction = (end - start) / length;
    for (var d = 0.0; d < length; d += 12) {
      canvas.drawLine(
        start + direction * d,
        start + direction * math.min(d + 6, length),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_EdgePainter old) =>
      old.edges != edges || old.color != color;
}
