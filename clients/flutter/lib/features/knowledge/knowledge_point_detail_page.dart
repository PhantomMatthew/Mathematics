import 'dart:async';

import 'package:flutter/material.dart';
import 'package:exercitare/core/models/catalog.dart';
import 'package:exercitare/core/models/curriculum.dart';
import 'package:exercitare/core/models/knowledge.dart';
import 'package:exercitare/core/models/practice.dart';
import 'package:exercitare/data/repository/knowledge_repository.dart';
import 'package:exercitare/features/knowledge/knowledge_diagnosis_page.dart';
import 'package:exercitare/features/knowledge/knowledge_lineage_page.dart';
import 'package:exercitare/features/knowledge/mnemonic_page.dart';
import 'package:exercitare/features/mistakes/mistakes_page.dart';
import 'package:exercitare/features/practice/practice_create_page.dart';
import 'package:exercitare/shared/app_controller.dart';
import 'package:exercitare/shared/error_message.dart';
import 'package:exercitare/shared/math_formula.dart';

class KnowledgePointDetailPage extends StatefulWidget {
  const KnowledgePointDetailPage({super.key, required this.pointId});

  final int pointId;

  @override
  State<KnowledgePointDetailPage> createState() =>
      _KnowledgePointDetailPageState();
}

class _KnowledgePointDetailPageState extends State<KnowledgePointDetailPage> {
  KnowledgeRepository? _repository;
  KnowledgeResult<KnowledgePointDetail>? _result;
  bool _loading = true;
  Object? _error;
  List<KpMapping> _mappings = const [];
  Map<int, String> _curriculumNames = const {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context).knowledge;
    if (_repository != repository) {
      _repository = repository;
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('知识点详情')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : result == null
          ? _buildError()
          : _buildDetail(result),
    );
  }

  Widget _buildError() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(friendlyErrorMessage(_error ?? '知识点加载失败')),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('retryKnowledgePointButton'),
            onPressed: _load,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildDetail(KnowledgeResult<KnowledgePointDetail> result) {
    final detail = result.data;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (!result.authoritative)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: Text('本地目录与近似统计（非服务端诊断）'),
            ),
          )
        else
          const Card(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: Text('服务端权威知识点详情与统计'),
            ),
          ),
        Text(detail.kp.name, style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 12),
        Card(
          child: ListTile(
            title: const Text('我的统计'),
            subtitle: Text(
              '错题 ${detail.myStats.mistakeCount} · '
              '未掌握 ${detail.myStats.unmasteredCount} · ${detail.myStats.status}',
            ),
          ),
        ),
        _Section(
          title: '摘要',
          values: [detail.summary.isEmpty ? '本地目录未提供摘要' : detail.summary],
        ),
        _Section(
          title: '公式',
          values: detail.formulas.isEmpty ? const ['暂无公式'] : detail.formulas,
          isMath: detail.formulas.isNotEmpty,
        ),
        _Section(
          title: '示例',
          values: detail.examples.isEmpty ? const ['暂无示例'] : detail.examples,
        ),
        _PointLinks(title: '前置', points: detail.prereqs, onOpen: _openPoint),
        _PointLinks(title: '后继', points: detail.successors, onOpen: _openPoint),
        _MappingSection(
          mappings: _mappings,
          curriculumNames: _curriculumNames,
          onOpen: _openPoint,
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const ValueKey('knowledgeLineageButton'),
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => KnowledgeLineagePage(pointId: widget.pointId),
            ),
          ),
          icon: const Icon(Icons.account_tree_outlined),
          label: const Text('查看前后置脉络'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('knowledgeDiagnosisButton'),
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => KnowledgeDiagnosisPage(pointId: widget.pointId),
            ),
          ),
          icon: const Icon(Icons.medical_information_outlined),
          label: const Text('查看薄弱诊断'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('knowledgeMistakesButton'),
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) =>
                  MistakesPage(initialKnowledgePointId: widget.pointId),
            ),
          ),
          icon: const Icon(Icons.error_outline),
          label: const Text('查看关联错题'),
        ),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          key: const ValueKey('knowledgeMnemonicButton'),
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => MnemonicPage(pointId: widget.pointId),
            ),
          ),
          icon: const Icon(Icons.psychology_outlined),
          label: const Text('知识点助记'),
        ),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          key: const ValueKey('knowledgePracticeButton'),
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => PracticeCreatePage(
                initialSource: PracticeSource.kp,
                initialKpId: widget.pointId,
              ),
            ),
          ),
          icon: const Icon(Icons.quiz_outlined),
          label: const Text('按此知识点组卷'),
        ),
      ],
    );
  }

  Future<void> _load() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await repository.getKnowledgePointDetail(widget.pointId);
      if (mounted) {
        setState(() => _result = result);
      }
      unawaited(_loadMappings(repository));
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _loadMappings(KnowledgeRepository repository) async {
    try {
      final mappings = await repository.getMappings(widget.pointId);
      var names = <int, String>{};
      try {
        final overview = await repository.loadCurricula();
        names = {for (final item in overview.curricula) item.id: item.name};
      } catch (_) {}
      if (mounted) {
        setState(() {
          _mappings = mappings;
          _curriculumNames = names;
        });
      }
    } catch (_) {}
  }

  Future<void> _openPoint(int id) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => KnowledgePointDetailPage(pointId: id)),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.values,
    this.isMath = false,
  });

  final String title;
  final List<String> values;
  final bool isMath;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            for (final value in values)
              if (isMath)
                MathFormula(value, key: ValueKey('knowledgeFormula_$value'))
              else
                SelectableText(value),
          ],
        ),
      ),
    );
  }
}

class _PointLinks extends StatelessWidget {
  const _PointLinks({
    required this.title,
    required this.points,
    required this.onOpen,
  });

  final String title;
  final List<KnowledgePoint> points;
  final Future<void> Function(int id) onOpen;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            if (points.isEmpty) const Text('暂无'),
            for (final point in points)
              ListTile(
                key: ValueKey('knowledgeLink_${point.id}'),
                dense: true,
                title: Text(point.name),
                onTap: () => onOpen(point.id),
              ),
          ],
        ),
      ),
    );
  }
}

class _MappingSection extends StatelessWidget {
  const _MappingSection({
    required this.mappings,
    required this.curriculumNames,
    required this.onOpen,
  });

  final List<KpMapping> mappings;
  final Map<int, String> curriculumNames;
  final Future<void> Function(int id) onOpen;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: const ValueKey('knowledgeMappingsSection'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '其他教材版本中的对应知识点',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (mappings.isEmpty) const Text('暂无'),
            for (final mapping in mappings)
              ListTile(
                key: ValueKey('knowledgeMapping_${mapping.kp.id}'),
                dense: true,
                title: Text(mapping.kp.name),
                subtitle: Text(
                  [
                    curriculumNames[mapping.kp.curriculumId] ?? '',
                    mapping.relation == KpMappingRelation.partial
                        ? '部分对应'
                        : '等价',
                  ].where((part) => part.isNotEmpty).join(' · '),
                ),
                onTap: () => onOpen(mapping.kp.id),
              ),
          ],
        ),
      ),
    );
  }
}
