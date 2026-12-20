import 'dart:async';

import 'package:flutter/material.dart';
import 'package:exercitare/features/notebook/notebook_workspace.dart';
import 'package:exercitare/core/models/catalog.dart';
import 'package:exercitare/core/models/mistake.dart';
import 'package:exercitare/core/upload/pending_upload.dart';
import 'package:exercitare/data/db/local_store.dart';
import 'package:exercitare/data/repository/app_repository.dart';
import 'package:exercitare/features/mistakes/mistake_form_dialog.dart';
import 'package:exercitare/features/mistakes/mistake_tags_dialog.dart';
import 'package:exercitare/features/mistakes/pending_upload_status.dart';
import 'package:exercitare/shared/app_controller.dart';
import 'package:exercitare/shared/error_message.dart';
import 'package:exercitare/shared/math_formula.dart';

class MistakeDetailPage extends StatefulWidget {
  const MistakeDetailPage({
    super.key,
    required this.mistake,
    required this.subjects,
    required this.knowledgePoints,
    required this.tags,
    this.syncStatus = LocalSyncStatus.synced,
    this.pendingUpload,
  });

  final Mistake mistake;
  final List<Subject> subjects;
  final List<KnowledgePoint> knowledgePoints;
  final List<Tag> tags;
  final String syncStatus;
  final PendingUpload? pendingUpload;

  @override
  State<MistakeDetailPage> createState() => _MistakeDetailPageState();
}

class _MistakeDetailPageState extends State<MistakeDetailPage> {
  late Mistake _mistake;
  PendingUpload? _pending;
  AppRepository? _repository;
  StreamSubscription<Mistake>? _recognitionSubscription;
  int _loadedRevision = -1;
  int _loadGeneration = 0;
  int _mistakeLoadGeneration = 0;
  List<LocalSnapshot> _snapshots = const [];
  bool _loadingSnapshots = true;
  Object? _snapshotError;

  @override
  void initState() {
    super.initState();
    _mistake = widget.mistake;
    _pending = widget.pendingUpload;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context);
    final revision = AppScope.controllerOf(context).dataRevision;
    if (_repository != repository) {
      _recognitionSubscription?.cancel();
      _recognitionSubscription = repository.recognitionChanges.listen(
        _onRecognitionResult,
      );
    }
    if (_repository != repository || _loadedRevision != revision) {
      _repository = repository;
      _loadedRevision = revision;
      _loadSnapshots();
      if (_pending != null) {
        _refreshPending();
      } else {
        _refreshMistake();
      }
    }
  }

  @override
  void dispose() {
    _mistakeLoadGeneration += 1;
    _recognitionSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final subjectName = widget.subjects
        .where((subject) => subject.id == _mistake.subjectId)
        .map((subject) => subject.name)
        .firstWhere((name) => true, orElse: () => '学科 ${_mistake.subjectId}');
    final knowledgePointNames = _mistake.kpIds
        .map((id) {
          for (final point in widget.knowledgePoints) {
            if (point.id == id) {
              return point.name;
            }
          }
          return '知识点 $id';
        })
        .toList(growable: false);
    final tagNames = _mistake.tagIds
        .map((id) {
          for (final tag in widget.tags) {
            if (tag.id == id) {
              return tag.name;
            }
          }
          return '标签 $id';
        })
        .toList(growable: false);
    return Scaffold(
      appBar: AppBar(
        title: const Text('错题详情'),
        actions: [
          if (_pending == null)
            IconButton(
              tooltip: '档案、重做、错因与分级提示（在线）',
              icon: const Icon(Icons.menu_book_outlined),
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => NotebookWorkspace(mistakeId: _mistake.id),
                ),
              ),
            ),
          if (_pending == null)
            IconButton(
              key: const ValueKey('archiveMistakeButton'),
              tooltip: _mistake.isArchived ? '取消归档' : '归档',
              onPressed: _toggleArchive,
              icon: Icon(
                _mistake.isArchived
                    ? Icons.unarchive_outlined
                    : Icons.archive_outlined,
              ),
            ),
          if (_pending == null)
            IconButton(
              key: const ValueKey('editMistakeDetailButton'),
              tooltip: '编辑错题',
              onPressed: _edit,
              icon: const Icon(Icons.edit_outlined),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_pending != null) ...[
            PendingUploadStatus(
              upload: _pending!,
              onRetry: () => _repository?.retryPendingUpload(_pending!.id),
              onCancel: _cancelPending,
            ),
            const SizedBox(height: 12),
          ],
          Text(
            _mistake.content.stemText,
            key: const ValueKey('mistakeDetailStem'),
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Chip(label: Text(subjectName)),
              Chip(label: Text('难度 ${_mistake.difficulty}')),
              Chip(label: Text(_mistake.mastery)),
              if (_mistake.isArchived)
                const Chip(
                  key: ValueKey('mistakeArchivedChip'),
                  label: Text('已归档'),
                ),
              if (widget.syncStatus != LocalSyncStatus.synced)
                Chip(label: Text(widget.syncStatus)),
            ],
          ),
          const SizedBox(height: 16),
          if (_mistake.content.stemLatex.isNotEmpty) ...[
            Text('题干公式', style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 4),
            MathFormula(_mistake.content.stemLatex),
            const SizedBox(height: 12),
          ],
          _DetailSection(
            title: '题目内容',
            rows: [
              ('答案', _mistake.content.answer),
              if (_mistake.content.myAnswer.isNotEmpty)
                ('我的错误答案', _mistake.content.myAnswer),
              if (_mistake.content.analysis.isNotEmpty)
                ('解析', _mistake.content.analysis),
              for (final option in _mistake.content.options)
                ('选项 ${option.key}', option.text),
              for (final image in _mistake.content.images) ('图片', image),
              for (final image in _mistake.content.noteImages) ('笔记图片', image),
            ],
          ),
          _DetailSection(
            title: '归类',
            rows: [
              (
                '知识点',
                knowledgePointNames.isEmpty
                    ? '未设置'
                    : knowledgePointNames.join('、'),
              ),
              ('标签', tagNames.isEmpty ? '未设置' : tagNames.join('、')),
            ],
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('editMistakeTagsButton'),
              onPressed: _pending == null ? _editTags : null,
              icon: const Icon(Icons.label_outline),
              label: const Text('编辑标签'),
            ),
          ),
          if (_mistake.provenance.isNotEmpty)
            _DetailSection(
              title: '题库出处',
              rows: [
                for (final entry in _mistake.provenance.entries)
                  if (entry.value != null && '${entry.value}'.isNotEmpty)
                    (_provenanceLabel(entry.key), '${entry.value}'),
              ],
            ),
          _DetailSection(
            title: '其他信息',
            rows: [
              ('ID', _mistake.id),
              ('来源', _mistake.source.isEmpty ? '未设置' : _mistake.source),
              ('OCR 状态', _mistake.ocrStatus),
              ('创建时间', _formatDateTime(_mistake.createdAt)),
              ('更新时间', _formatDateTime(_mistake.updatedAt)),
            ],
          ),
          const SizedBox(height: 8),
          Text('历史版本', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          const Text('冲突时被服务端版本覆盖前的本地内容，只读。'),
          const SizedBox(height: 12),
          if (_loadingSnapshots) const LinearProgressIndicator(),
          if (_snapshotError != null)
            Text(
              '历史版本加载失败：${friendlyErrorMessage(_snapshotError!)}',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (!_loadingSnapshots &&
              _snapshotError == null &&
              _snapshots.isEmpty)
            const Text('暂无历史版本'),
          for (final snapshot in _snapshots) _SnapshotCard(snapshot: snapshot),
        ],
      ),
    );
  }

  void _onRecognitionResult(Mistake result) {
    if (!mounted || result.id != _mistake.id) {
      return;
    }
    _mistakeLoadGeneration += 1;
    setState(() {
      _pending = null;
      _mistake = result;
    });
  }

  Future<void> _refreshMistake() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    final generation = ++_mistakeLoadGeneration;
    final items = await repository.fetchMistakes();
    if (!mounted || generation != _mistakeLoadGeneration) {
      return;
    }
    for (final item in items) {
      if (item.mistake.id == _mistake.id) {
        setState(() => _mistake = item.mistake);
        return;
      }
    }
  }

  Future<void> _refreshPending() async {
    final repository = _repository;
    final current = _pending;
    if (repository == null || current == null) {
      return;
    }
    final uploads = await repository.fetchPendingUploads();
    PendingUpload? latest;
    for (final upload in uploads) {
      if (upload.id == current.id) {
        latest = upload;
      }
    }
    if (!mounted) {
      return;
    }
    if (latest != null) {
      setState(() => _pending = latest);
      return;
    }
    // Uploaded: the real mistake replaces the placeholder; otherwise cancelled.
    final items = await repository.fetchMistakes();
    if (!mounted) {
      return;
    }
    for (final item in items) {
      if (item.mistake.id == current.id && item.pendingUpload == null) {
        setState(() {
          _pending = null;
          _mistake = item.mistake;
        });
        return;
      }
    }
    Navigator.of(context).maybePop();
  }

  Future<void> _cancelPending() async {
    final id = _pending?.id;
    if (id == null) {
      return;
    }
    await _repository?.cancelPendingUpload(id);
  }

  Future<void> _edit() async {
    final updated = await showDialog<Mistake>(
      context: context,
      builder: (context) => MistakeFormDialog(
        original: _mistake,
        subjects: widget.subjects,
        knowledgePoints: widget.knowledgePoints,
        tags: widget.tags,
      ),
    );
    if (mounted && updated != null) {
      setState(() => _mistake = updated);
    }
  }

  Future<void> _editTags() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    final tags = await repository.fetchTags();
    if (!mounted) {
      return;
    }
    final selected = await showDialog<List<String>>(
      context: context,
      builder: (context) =>
          MistakeTagsDialog(tags: tags, selectedIds: _mistake.tagIds),
    );
    if (selected == null || !mounted) {
      return;
    }
    try {
      final updated = await repository.updateMistake(
        _mistake,
        tagIds: selected,
      );
      if (mounted) {
        setState(() => _mistake = updated);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    }
  }

  Future<void> _toggleArchive() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    final archive = !_mistake.isArchived;
    try {
      final outcome = await repository.batchMistakes([
        _mistake.id,
      ], archive ? BatchAction.archive : BatchAction.unarchive);
      if (!mounted) {
        return;
      }
      final item = outcome.results.single;
      if (item.succeeded) {
        setState(
          () => _mistake = _mistake.withArchivedAt(
            archive ? DateTime.now().toUtc() : null,
          ),
        );
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(item.message)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    }
  }

  Future<void> _loadSnapshots() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    final generation = ++_loadGeneration;
    if (mounted) {
      setState(() {
        _loadingSnapshots = true;
        _snapshotError = null;
      });
    }
    try {
      final snapshots = await repository.fetchMistakeSnapshots(_mistake.id);
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() => _snapshots = snapshots);
    } catch (error) {
      if (mounted && generation == _loadGeneration) {
        setState(() => _snapshotError = error);
      }
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _loadingSnapshots = false);
      }
    }
  }

  static String _formatDateTime(DateTime? value) {
    if (value == null) {
      return '未记录';
    }
    return value.toLocal().toIso8601String().replaceFirst('T', ' ');
  }
}

String _provenanceLabel(String key) {
  return switch (key) {
    'bank_content_id' => '题库内容 ID',
    'bank_revision' => '题库修订',
    'part_label' => '小问',
    'contest_code' => '赛事代码',
    'year' => '年份',
    'round' => '轮次',
    'problem_number' => '题号',
    'source_title' => '来源',
    _ => key,
  };
}

class _DetailSection extends StatelessWidget {
  const _DetailSection({required this.title, required this.rows});

  final String title;
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            for (final row in rows) ...[
              Text(row.$1, style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 4),
              SelectableText(row.$2.isEmpty ? '未填写' : row.$2),
              const SizedBox(height: 12),
            ],
          ],
        ),
      ),
    );
  }
}

class _SnapshotCard extends StatelessWidget {
  const _SnapshotCard({required this.snapshot});

  final LocalSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final mistake = Mistake.fromJson(snapshot.payload);
    final createdAt = DateTime.fromMillisecondsSinceEpoch(
      snapshot.createdAtEpoch * 1000,
      isUtc: true,
    ).toLocal();
    return Card(
      key: ValueKey('mistakeSnapshot_${snapshot.replacedBySeq}'),
      color: Theme.of(context).colorScheme.surfaceContainerLowest,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('被 sync_seq ${snapshot.replacedBySeq} 替换'),
            Text('快照时间 ${createdAt.toIso8601String()}'),
            const SizedBox(height: 8),
            SelectableText(
              mistake.content.stemText,
              key: ValueKey('snapshotStem_${snapshot.replacedBySeq}'),
            ),
            if (mistake.content.analysis.isNotEmpty) ...[
              const SizedBox(height: 8),
              SelectableText(mistake.content.analysis),
            ],
          ],
        ),
      ),
    );
  }
}
