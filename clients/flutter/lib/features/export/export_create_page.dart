import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/export.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class ExportCreatePage extends StatefulWidget {
  const ExportCreatePage({super.key});

  @override
  State<ExportCreatePage> createState() => _ExportCreatePageState();
}

class _ExportCreatePageState extends State<ExportCreatePage> {
  final _dateFromController = TextEditingController();
  final _dateToController = TextEditingController();
  String _type = ExportType.workbook;
  int? _subjectId;
  final Set<int> _kpIds = {};
  final Set<String> _mastery = {};
  bool _includeAnswers = false;
  bool _shuffle = true;
  bool _loading = true;
  bool _creating = false;
  AppCatalog? _catalog;
  Object? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loading && _catalog == null) {
      _loadCatalog();
    }
  }

  @override
  void dispose() {
    _dateFromController.dispose();
    _dateToController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final request = _request;
    final validationError = validateExportRequest(request);
    return Scaffold(
      appBar: AppBar(title: const Text('新建导出')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('PDF 导出为在线任务，创建后可在任务历史中查看进度。'),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            key: const ValueKey('exportTypeField'),
            initialValue: _type,
            decoration: const InputDecoration(labelText: '导出类型'),
            items: const [
              DropdownMenuItem(
                value: ExportType.workbook,
                child: Text('错题本（含解答）'),
              ),
              DropdownMenuItem(
                value: ExportType.retestPaper,
                child: Text('再测试卷'),
              ),
            ],
            onChanged: _creating
                ? null
                : (value) =>
                      setState(() => _type = value ?? ExportType.workbook),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int?>(
            key: const ValueKey('exportSubjectField'),
            initialValue: _subjectId,
            decoration: const InputDecoration(labelText: '学科'),
            items: [
              const DropdownMenuItem<int?>(child: Text('全部学科')),
              for (final subject in _catalog?.subjects ?? const <Subject>[])
                DropdownMenuItem<int?>(
                  value: subject.id,
                  child: Text(subject.name),
                ),
            ],
            onChanged: _creating ? null : _selectSubject,
          ),
          if (!_loading && (_catalog?.subjects.isEmpty ?? true))
            const Text('学科目录未同步，当前不限制学科'),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('exportKnowledgePointsButton'),
            onPressed: _creating || _loading ? null : _selectKnowledgePoints,
            icon: const Icon(Icons.account_tree_outlined),
            label: Text(_kpIds.isEmpty ? '全部知识点' : '已选 ${_kpIds.length} 个知识点'),
          ),
          const SizedBox(height: 8),
          Text('掌握度', style: Theme.of(context).textTheme.labelLarge),
          Wrap(
            spacing: 8,
            children: [
              for (final mastery in ExportMastery.values)
                FilterChip(
                  key: ValueKey('exportMastery_$mastery'),
                  label: Text(_masteryLabel(mastery)),
                  selected: _mastery.contains(mastery),
                  onSelected: _creating
                      ? null
                      : (selected) => setState(() {
                          selected
                              ? _mastery.add(mastery)
                              : _mastery.remove(mastery);
                        }),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('exportDateFromField'),
            controller: _dateFromController,
            decoration: const InputDecoration(labelText: '开始日期（yyyy-MM-dd，可选）'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('exportDateToField'),
            controller: _dateToController,
            decoration: const InputDecoration(labelText: '结束日期（yyyy-MM-dd，可选）'),
            onChanged: (_) => setState(() {}),
          ),
          SwitchListTile(
            key: const ValueKey('exportIncludeAnswersSwitch'),
            value: _includeAnswers,
            title: const Text('附答案与解析'),
            onChanged: _creating
                ? null
                : (value) => setState(() => _includeAnswers = value),
          ),
          SwitchListTile(
            key: const ValueKey('exportShuffleSwitch'),
            value: _shuffle,
            title: const Text('随机打乱题目'),
            onChanged: _creating
                ? null
                : (value) => setState(() => _shuffle = value),
          ),
          if (validationError != null)
            Text(
              validationError,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                friendlyErrorMessage(_error!),
                key: const ValueKey('createExportError'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const ValueKey('submitCreateExportButton'),
            onPressed: _creating || _loading || validationError != null
                ? null
                : _create,
            icon: _creating
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.picture_as_pdf_outlined),
            label: Text(_creating ? '正在创建…' : '在线创建导出任务'),
          ),
        ],
      ),
    );
  }

  CreateExportRequest get _request {
    return CreateExportRequest(
      type: _type,
      filters: ExportFilters(
        subjectId: _subjectId,
        kpIds: _kpIds.toList(growable: false),
        mastery: _mastery.toList(growable: false),
        dateFrom: _dateFromController.text,
        dateTo: _dateToController.text,
      ),
      options: ExportOptions(
        includeAnswers: _includeAnswers,
        shuffle: _shuffle,
      ),
    );
  }

  Future<void> _loadCatalog() async {
    try {
      final catalog = await AppScope.repositoryOf(context).fetchCatalog();
      if (mounted) {
        setState(() => _catalog = catalog);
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

  void _selectSubject(int? value) {
    setState(() {
      _subjectId = value;
      if (value != null) {
        _kpIds.removeWhere((id) {
          return !(_catalog?.knowledgePoints.any(
                (point) => point.id == id && point.subjectId == value,
              ) ??
              false);
        });
      }
    });
  }

  Future<void> _selectKnowledgePoints() async {
    final points =
        _catalog
            ?.selectableKnowledgePointsWith(_kpIds)
            .where(
              (point) => _subjectId == null || point.subjectId == _subjectId,
            )
            .toList(growable: false) ??
        const <KnowledgePoint>[];
    final selected = await showDialog<Set<int>>(
      context: context,
      builder: (context) {
        final draft = Set<int>.of(_kpIds);
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('选择知识点'),
              content: SizedBox(
                width: 420,
                height: 420,
                child: points.isEmpty
                    ? const Center(child: Text('知识点目录未同步'))
                    : ListView(
                        children: [
                          for (final point in points)
                            CheckboxListTile(
                              key: ValueKey('exportKnowledgePoint_${point.id}'),
                              value: draft.contains(point.id),
                              title: Text(point.name),
                              subtitle: Text('学科 ${point.subjectId}'),
                              onChanged: (value) => setDialogState(() {
                                value ?? false
                                    ? draft.add(point.id)
                                    : draft.remove(point.id);
                              }),
                            ),
                        ],
                      ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  key: const ValueKey('confirmExportKnowledgePointsButton'),
                  onPressed: () => Navigator.of(context).pop(draft),
                  child: const Text('确定'),
                ),
              ],
            );
          },
        );
      },
    );
    if (selected != null && mounted) {
      setState(() {
        _kpIds
          ..clear()
          ..addAll(selected);
      });
    }
  }

  Future<void> _create() async {
    final request = _request;
    final validationError = validateExportRequest(request);
    if (validationError != null) {
      setState(() => _error = ArgumentError(validationError));
      return;
    }
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      await AppScope.repositoryOf(context).exports.createExport(request);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted) {
        setState(() => _creating = false);
      }
    }
  }

  String _masteryLabel(String value) {
    return switch (value) {
      ExportMastery.unmastered => '未掌握',
      ExportMastery.reviewing => '复习中',
      ExportMastery.mastered => '已掌握',
      _ => value,
    };
  }
}
