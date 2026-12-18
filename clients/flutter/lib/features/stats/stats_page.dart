import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/stats.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/knowledge/knowledge_point_detail_page.dart';
import 'package:math_mistakes/features/stats/trend_chart.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class StatsPage extends StatefulWidget {
  const StatsPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends State<StatsPage> {
  AppRepository? _repository;
  int _loadedRevision = -1;
  int _loadGeneration = 0;
  AppCatalog? _catalog;
  StatsSnapshot? _snapshot;
  StatsFilter _filter = const StatsFilter();
  bool _loading = true;
  Object? _error;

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
    final snapshot = _snapshot;
    return Scaffold(
      appBar: widget.embedded ? null : AppBar(title: const Text('统计与薄弱分析')),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          _buildFilters(),
          if (_error != null && snapshot != null)
            Card(
              margin: const EdgeInsets.symmetric(horizontal: 12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(friendlyErrorMessage(_error!)),
              ),
            ),
          Expanded(
            child: snapshot == null
                ? _buildEmptyOrError()
                : _buildSnapshot(snapshot),
          ),
        ],
      ),
    );
  }

  Widget _buildFilters() {
    final subjects = _catalog?.subjects ?? const <Subject>[];
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          SizedBox(
            width: 170,
            child: DropdownButtonFormField<int>(
              key: const ValueKey('statsSubjectFilter'),
              initialValue: _filter.subjectId,
              decoration: const InputDecoration(labelText: '学科'),
              items: [
                const DropdownMenuItem(value: 0, child: Text('全部学科')),
                for (final subject in subjects)
                  DropdownMenuItem(
                    value: subject.id,
                    child: Text(subject.name),
                  ),
              ],
              onChanged: (value) => _changeFilter(
                StatsFilter(subjectId: value ?? 0, range: _filter.range),
              ),
            ),
          ),
          SizedBox(
            width: 170,
            child: DropdownButtonFormField<String>(
              key: const ValueKey('statsRangeFilter'),
              initialValue: _filter.range,
              decoration: const InputDecoration(labelText: '趋势范围'),
              items: const [
                DropdownMenuItem(value: 'week', child: Text('近 7 天')),
                DropdownMenuItem(value: 'month', child: Text('近 30 天')),
                DropdownMenuItem(value: 'quarter', child: Text('近 90 天')),
              ],
              onChanged: (value) => _changeFilter(
                StatsFilter(
                  subjectId: _filter.subjectId,
                  range: value ?? StatsRange.week,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyOrError() {
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(friendlyErrorMessage(_error!)),
            const SizedBox(height: 12),
            FilledButton(
              key: const ValueKey('retryStatsButton'),
              onPressed: _load,
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return const Center(child: Text('暂无统计数据'));
  }

  Widget _buildSnapshot(StatsSnapshot snapshot) {
    final overview = snapshot.overview;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _MetricCard(label: '总错题', value: '${overview.totalMistakes}'),
            _MetricCard(label: '已掌握', value: '${overview.masteredCount}'),
            _MetricCard(
              label: '掌握率',
              value: '${(overview.masteryRate * 100).toStringAsFixed(1)}%',
            ),
            _MetricCard(label: '连续复习', value: '${overview.streakDays} 天'),
            _MetricCard(label: '本周新增', value: '${overview.weekNewCount}'),
            _MetricCard(label: '本周复习', value: '${overview.weekReviewCount}'),
          ],
        ),
        const SizedBox(height: 16),
        Text('薄弱知识点', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        if (snapshot.weakness.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('当前筛选下没有薄弱知识点'),
            ),
          )
        else
          ..._buildWeakness(snapshot.weakness),
        const SizedBox(height: 16),
        Text('新增 / 复习 / 掌握趋势', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        if (snapshot.trend.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('当前筛选下没有趋势数据'),
            ),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: TrendChart(points: snapshot.trend),
            ),
          ),
      ],
    );
  }

  List<Widget> _buildWeakness(List<WeaknessItem> items) {
    final maxScore = items.fold<double>(
      0,
      (max, item) => math.max(max, item.weaknessScore),
    );
    return [
      for (final item in items)
        Card(
          key: ValueKey('weaknessItem_${item.kp.id}'),
          child: InkWell(
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => KnowledgePointDetailPage(pointId: item.kp.id),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.kp.name),
                  const SizedBox(height: 8),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final ratio = maxScore <= 0
                          ? 0.0
                          : (item.weaknessScore / maxScore).clamp(0.0, 1.0);
                      return Stack(
                        children: [
                          Container(
                            height: 8,
                            width: constraints.maxWidth,
                            decoration: BoxDecoration(
                              color: Theme.of(
                                context,
                              ).colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          Container(
                            height: 8,
                            width: constraints.maxWidth * ratio,
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.error,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '薄弱度 ${item.weaknessScore.toStringAsFixed(2)} · '
                    '错题 ${item.mistakeCount} · 未掌握 ${item.unmasteredCount} · '
                    '遗忘 ${item.totalLapses}',
                  ),
                ],
              ),
            ),
          ),
        ),
    ];
  }

  void _changeFilter(StatsFilter filter) {
    setState(() => _filter = filter);
    _load();
  }

  Future<void> _load() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    final generation = ++_loadGeneration;
    final filter = _filter;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final catalog = await repository.fetchCatalog();
      final snapshot = await repository.stats.getStatsSnapshot(filter);
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _catalog = catalog;
        _snapshot = snapshot;
      });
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
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 112,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Text(label, style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 4),
              Text(value, style: Theme.of(context).textTheme.titleLarge),
            ],
          ),
        ),
      ),
    );
  }
}
