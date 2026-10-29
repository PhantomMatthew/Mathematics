import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/knowledge.dart';
import 'package:math_mistakes/data/repository/knowledge_repository.dart';
import 'package:math_mistakes/features/knowledge/knowledge_point_detail_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class KnowledgeDiagnosisPage extends StatefulWidget {
  const KnowledgeDiagnosisPage({super.key, required this.pointId});

  final int pointId;

  @override
  State<KnowledgeDiagnosisPage> createState() => _KnowledgeDiagnosisPageState();
}

class _KnowledgeDiagnosisPageState extends State<KnowledgeDiagnosisPage> {
  KnowledgeRepository? _repository;
  KnowledgeResult<KnowledgeDiagnosis>? _result;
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
      appBar: AppBar(title: const Text('薄弱诊断')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : result == null
          ? _buildError()
          : _buildDiagnosis(result),
    );
  }

  Widget _buildError() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(friendlyErrorMessage(_error ?? '诊断加载失败')),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('retryKnowledgeDiagnosisButton'),
            onPressed: _load,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildDiagnosis(KnowledgeResult<KnowledgeDiagnosis> result) {
    final diagnosis = result.data;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  result.authoritative ? '服务端诊断建议' : '本地近似建议（非服务端诊断）',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(diagnosis.advice.isEmpty ? '暂无建议' : diagnosis.advice),
              ],
            ),
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('薄弱前置', style: Theme.of(context).textTheme.titleMedium),
                if (diagnosis.weakPrereqs.isEmpty) const Text('没有识别到薄弱前置知识点'),
                for (final weak in diagnosis.weakPrereqs)
                  ListTile(
                    key: ValueKey('weakPrereq_${weak.kp.id}'),
                    dense: true,
                    title: Text('层级 ${weak.depth} · ${weak.kp.name}'),
                    subtitle: Text(
                      '未掌握 ${weak.unmasteredCount} · 遗忘 ${weak.totalLapses} 次',
                    ),
                    onTap: () => _openPoint(weak.kp.id),
                  ),
              ],
            ),
          ),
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
      final result = await repository.getKnowledgeDiagnosis(widget.pointId);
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
