import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/knowledge.dart';
import 'package:math_mistakes/data/repository/knowledge_repository.dart';
import 'package:math_mistakes/features/knowledge/knowledge_point_detail_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class KnowledgeLineagePage extends StatefulWidget {
  const KnowledgeLineagePage({super.key, required this.pointId});

  final int pointId;

  @override
  State<KnowledgeLineagePage> createState() => _KnowledgeLineagePageState();
}

class _KnowledgeLineagePageState extends State<KnowledgeLineagePage> {
  KnowledgeRepository? _repository;
  KnowledgeResult<KnowledgeLineage>? _result;
  bool _loading = true;
  Object? _error;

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
      appBar: AppBar(title: const Text('前后置脉络')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : result == null
          ? _buildError()
          : _buildLineage(result),
    );
  }

  Widget _buildError() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(friendlyErrorMessage(_error ?? '脉络加载失败')),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('retryKnowledgeLineageButton'),
            onPressed: _load,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildLineage(KnowledgeResult<KnowledgeLineage> result) {
    final lineage = result.data;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: ListTile(
            title: Text('根知识点 ${lineage.rootId}'),
            subtitle: Text(result.authoritative ? '服务端权威脉络' : '本地近似脉络（非服务端诊断）'),
          ),
        ),
        _LineageSection(
          title: '前置依赖（先修方向）',
          nodes: lineage.prereqChain,
          onOpen: _openPoint,
        ),
        _LineageSection(
          title: '后继应用',
          nodes: lineage.successors,
          onOpen: _openPoint,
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
      final result = await repository.getKnowledgeLineage(widget.pointId);
      if (mounted) {
        setState(() => _result = result);
      }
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

  Future<void> _openPoint(int id) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => KnowledgePointDetailPage(pointId: id)),
    );
  }
}

class _LineageSection extends StatelessWidget {
  const _LineageSection({
    required this.title,
    required this.nodes,
    required this.onOpen,
  });

  final String title;
  final List<LineageNode> nodes;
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
            if (nodes.isEmpty) const Text('暂无关联知识点'),
            for (final node in nodes)
              ListTile(
                key: ValueKey('lineageNode_${node.kp.id}'),
                dense: true,
                title: Text('层级 ${node.depth} · ${node.kp.name}'),
                subtitle: Text(
                  '${node.edgeType.isEmpty ? '关联' : node.edgeType}'
                  '${node.myStatus.isEmpty ? '' : ' · ${node.myStatus}'}',
                ),
                onTap: () => onOpen(node.kp.id),
              ),
          ],
        ),
      ),
    );
  }
}
