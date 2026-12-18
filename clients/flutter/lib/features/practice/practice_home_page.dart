import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/features/competition/competition_page.dart';
import 'package:math_mistakes/data/repository/practice_repository.dart';
import 'package:math_mistakes/features/practice/practice_answer_page.dart';
import 'package:math_mistakes/features/practice/practice_create_page.dart';
import 'package:math_mistakes/features/practice/practice_result_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class PracticeHomePage extends StatefulWidget {
  const PracticeHomePage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<PracticeHomePage> createState() => _PracticeHomePageState();
}

class _PracticeHomePageState extends State<PracticeHomePage> {
  PracticeRepository? _repository;
  int _loadedRevision = -1;
  int _loadGeneration = 0;
  List<PracticeSet> _sets = const [];
  String _nextCursor = '';
  bool _loading = true;
  bool _loadingMore = false;
  bool _fromCache = false;
  Object? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context).practice;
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
        title: widget.embedded ? null : const Text('举一反三'),
        actions: [
          IconButton(
            tooltip: '竞赛题库',
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => const CompetitionPage()),
            ),
            icon: const Icon(Icons.emoji_events_outlined),
          ),
          IconButton(
            key: const ValueKey('refreshPracticeSetsButton'),
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          if (_fromCache)
            const MaterialBanner(
              content: Text('当前显示离线只读缓存；创建套卷仍需联网'),
              actions: [SizedBox.shrink()],
            ),
          Expanded(child: _buildBody()),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('createPracticeButton'),
        heroTag: 'createPracticeFab',
        onPressed: _create,
        icon: const Icon(Icons.add),
        label: const Text('在线创建'),
      ),
    );
  }

  Widget _buildBody() {
    if (_error != null && _sets.isEmpty) {
      return Center(child: Text('加载失败：${friendlyErrorMessage(_error!)}'));
    }
    if (_sets.isEmpty) {
      return const Center(child: Text('还没有练习套卷，点击右下角在线创建'));
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
      children: [
        for (final set in _sets)
          Card(
            key: ValueKey('practiceSetCard_${set.id}'),
            child: ListTile(
              onTap: () => _open(set),
              title: Text(set.title.isEmpty ? '练习 ${set.id}' : set.title),
              subtitle: Text(
                '${set.source} · ${set.status} · ${set.totalCount} 题'
                '${set.score == null ? '' : ' · 得分 ${set.score}'}',
              ),
              trailing: const Icon(Icons.chevron_right),
            ),
          ),
        if (_nextCursor.isNotEmpty)
          Center(
            child: OutlinedButton(
              key: const ValueKey('loadMorePracticeSetsButton'),
              onPressed: _loadingMore ? null : _loadMore,
              child: Text(_loadingMore ? '加载中…' : '加载更多'),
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
    final generation = ++_loadGeneration;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final page = await repository.listPracticeSets();
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _sets = page.items;
        _nextCursor = page.nextCursor;
        _fromCache = page.fromCache;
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

  Future<void> _loadMore() async {
    final repository = _repository;
    if (repository == null || _nextCursor.isEmpty) {
      return;
    }
    setState(() => _loadingMore = true);
    try {
      final page = await repository.listPracticeSets(cursor: _nextCursor);
      if (mounted) {
        setState(() {
          _sets = [..._sets, ...page.items];
          _nextCursor = page.nextCursor;
        });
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
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const PracticeCreatePage()));
    await _load();
  }

  Future<void> _open(PracticeSet set) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => set.status == PracticeSetStatus.finished
            ? PracticeResultPage(setId: set.id)
            : PracticeAnswerPage(setId: set.id),
      ),
    );
    await _load();
  }
}
