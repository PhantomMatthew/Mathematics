import 'dart:async';

import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/export.dart';
import 'package:math_mistakes/data/repository/export_repository.dart';
import 'package:math_mistakes/features/export/export_create_page.dart';
import 'package:math_mistakes/features/export/export_link_opener.dart';
import 'package:math_mistakes/features/export/pdf_preview_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class ExportPage extends StatefulWidget {
  const ExportPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<ExportPage> createState() => _ExportPageState();
}

class _ExportPageState extends State<ExportPage> {
  ExportRepository? _repository;
  List<ExportJob> _jobs = const [];
  String _nextCursor = '';
  bool _loading = true;
  bool _loadingMore = false;
  Object? _error;
  int _loadGeneration = 0;
  int _pollAttempts = 0;
  bool _pollInFlight = false;
  Timer? _pollTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context).exports;
    if (_repository != repository) {
      _repository = repository;
      _load();
    }
  }

  @override
  void dispose() {
    _loadGeneration += 1;
    _pollTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: widget.embedded ? 48 : null,
        title: widget.embedded ? null : const Text('PDF 导出'),
        actions: [
          IconButton(
            key: const ValueKey('refreshExportsButton'),
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          if (_error != null && _jobs.isNotEmpty)
            MaterialBanner(
              content: Text(friendlyErrorMessage(_error!)),
              actions: [TextButton(onPressed: _load, child: const Text('重试'))],
            ),
          Expanded(child: _buildBody()),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('createExportButton'),
        heroTag: 'createExportFab',
        onPressed: _create,
        icon: const Icon(Icons.add),
        label: const Text('新建导出'),
      ),
    );
  }

  Widget _buildBody() {
    if (_error != null && _jobs.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(friendlyErrorMessage(_error!)),
            const SizedBox(height: 12),
            FilledButton(
              key: const ValueKey('retryExportsButton'),
              onPressed: _load,
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_jobs.isEmpty) {
      return const Center(child: Text('暂无导出记录，点击右下角新建导出'));
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
      children: [
        for (final job in _jobs) _ExportJobCard(job: job, onOpen: _open),
        if (_nextCursor.isNotEmpty)
          Center(
            child: OutlinedButton(
              key: const ValueKey('loadMoreExportsButton'),
              onPressed: _loadingMore ? null : _loadMore,
              child: Text(_loadingMore ? '加载中…' : '加载更多'),
            ),
          ),
      ],
    );
  }

  Future<void> _load() async {
    final repository = _repository;
    if (repository == null || (_loading && _loadGeneration > 0)) {
      return;
    }
    final generation = ++_loadGeneration;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await repository.listExports();
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _jobs = page.items;
        _nextCursor = page.nextCursor;
      });
      _syncPolling();
    } catch (error) {
      if (mounted && generation == _loadGeneration) {
        setState(() => _error = error);
        _pollTimer?.cancel();
        _pollTimer = null;
      }
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _poll() async {
    final repository = _repository;
    if (repository == null || _loading || _pollInFlight) {
      return;
    }
    _pollInFlight = true;
    final generation = ++_loadGeneration;
    _pollAttempts += 1;
    try {
      final page = await repository.listExports();
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _jobs = page.items;
        _nextCursor = page.nextCursor;
        _error = null;
      });
      if (_pollAttempts >= 120 && _jobs.any((job) => job.isActive)) {
        _pollTimer?.cancel();
        _pollTimer = null;
        setState(() => _error = StateError('导出渲染等待超时，请稍后手动刷新'));
      } else {
        _syncPolling();
      }
    } catch (error) {
      if (mounted && generation == _loadGeneration) {
        setState(() => _error = error);
        _pollTimer?.cancel();
        _pollTimer = null;
      }
    } finally {
      _pollInFlight = false;
    }
  }

  void _syncPolling() {
    if (!mounted) {
      return;
    }
    if (!_jobs.any((job) => job.isActive)) {
      _pollTimer?.cancel();
      _pollTimer = null;
      _pollAttempts = 0;
      return;
    }
    if (_pollTimer != null) {
      return;
    }
    _pollAttempts = 0;
    _pollTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
      unawaited(_poll());
    });
  }

  Future<void> _loadMore() async {
    final repository = _repository;
    if (repository == null || _nextCursor.isEmpty || _loadingMore) {
      return;
    }
    setState(() => _loadingMore = true);
    try {
      final page = await repository.listExports(cursor: _nextCursor);
      if (mounted) {
        setState(() {
          _jobs = [..._jobs, ...page.items];
          _nextCursor = page.nextCursor;
        });
        _syncPolling();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    } finally {
      if (mounted) {
        setState(() => _loadingMore = false);
      }
    }
  }

  Future<void> _create() async {
    final created = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => const ExportCreatePage()));
    if (created ?? false) {
      await _load();
    }
  }

  Future<void> _open(ExportJob job) async {
    if (exportDownloadUri(job.downloadUrl) == null) {
      return;
    }
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => PdfPreviewPage(job: job)));
  }
}

class _ExportJobCard extends StatelessWidget {
  const _ExportJobCard({required this.job, required this.onOpen});

  final ExportJob job;
  final Future<void> Function(ExportJob job) onOpen;

  @override
  Widget build(BuildContext context) {
    final downloadUri = exportDownloadUri(job.downloadUrl);
    return Card(
      key: ValueKey('exportJobCard_${job.id}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          children: [
            ListTile(
              title: Text(job.type == ExportType.retestPaper ? '再测试卷' : '错题本'),
              subtitle: Text(
                '${job.status} · ${_createdAt(job)}'
                '${job.pageCount == null ? '' : ' · ${job.pageCount} 页'}',
              ),
              trailing: job.isDone && downloadUri != null
                  ? FilledButton(
                      key: ValueKey('openExport_${job.id}'),
                      onPressed: () => onOpen(job),
                      child: const Text('打开'),
                    )
                  : null,
            ),
            if (job.isDone && job.downloadUrl != null && downloadUri == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText('服务器本地文件：${job.downloadUrl}'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _createdAt(ExportJob job) {
    final value = job.createdAt?.toLocal().toString();
    return value == null || value.length < 16 ? '时间未知' : value.substring(0, 16);
  }
}
