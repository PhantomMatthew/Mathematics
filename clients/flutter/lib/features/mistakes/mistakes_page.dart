import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/data/db/local_store.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/capture/image_capture_page.dart';
import 'package:math_mistakes/features/mistakes/mistake_detail_page.dart';
import 'package:math_mistakes/features/mistakes/mistake_form_dialog.dart';
import 'package:math_mistakes/features/mistakes/pending_upload_status.dart';
import 'package:math_mistakes/features/mistakes/tag_management_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class MistakesPage extends StatefulWidget {
  const MistakesPage({super.key, this.initialKnowledgePointId});

  final int? initialKnowledgePointId;

  @override
  State<MistakesPage> createState() => _MistakesPageState();
}

class _MistakesPageState extends State<MistakesPage> {
  final _searchController = TextEditingController();
  AppRepository? _repository;
  int _loadedRevision = -1;
  int _loadGeneration = 0;
  bool _loading = true;
  Object? _error;
  List<MistakeListItem> _items = const [];
  List<Subject> _subjects = const [];
  List<KnowledgePoint> _knowledgePoints = const [];
  AppCatalog? _catalog;
  List<Tag> _tags = const [];
  MistakeFilter _filter = const MistakeFilter();

  @override
  void initState() {
    super.initState();
    final knowledgePointId = widget.initialKnowledgePointId;
    if (knowledgePointId != null) {
      _filter = MistakeFilter(knowledgePointId: knowledgePointId);
    }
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
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('错题'),
        actions: [
          IconButton(
            key: const ValueKey('manageTagsButton'),
            tooltip: '标签管理',
            onPressed: _showTagManager,
            icon: const Icon(Icons.label_outline),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          _buildFilters(),
          Expanded(
            child: RefreshIndicator(onRefresh: _load, child: _buildBody()),
          ),
        ],
      ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          FloatingActionButton.extended(
            key: const ValueKey('captureMistakeButton'),
            heroTag: 'captureMistakeFab',
            onPressed: _showCapture,
            icon: const Icon(Icons.photo_camera_outlined),
            label: const Text('图片录入'),
          ),
          const SizedBox(height: 12),
          FloatingActionButton.extended(
            key: const ValueKey('addMistakeButton'),
            heroTag: 'addMistakeFab',
            onPressed: () => _showEditor(),
            icon: const Icon(Icons.add),
            label: const Text('新建错题'),
          ),
        ],
      ),
    );
  }

  Widget _buildFilters() {
    final knowledgePoints =
        (_catalog?.selectableKnowledgePoints ?? _knowledgePoints).where((
          point,
        ) {
          return _filter.subjectId == null ||
              point.subjectId == _filter.subjectId;
        }).toList();
    final selectedKnowledgePointId =
        knowledgePoints.any((point) => point.id == _filter.knowledgePointId)
        ? _filter.knowledgePointId ?? 0
        : 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Column(
        children: [
          TextField(
            key: const ValueKey('mistakeSearchField'),
            controller: _searchController,
            decoration: const InputDecoration(
              labelText: '搜索题干或解析',
              prefixIcon: Icon(Icons.search),
              isDense: true,
            ),
            onChanged: (value) => _updateFilter(
              MistakeFilter(
                query: value,
                subjectId: _filter.subjectId,
                knowledgePointId: _filter.knowledgePointId,
                tagId: _filter.tagId,
                mastery: _filter.mastery,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              SizedBox(
                width: 160,
                child: DropdownButtonFormField<int>(
                  key: const ValueKey('mistakeSubjectFilter'),
                  initialValue: _filter.subjectId ?? 0,
                  decoration: const InputDecoration(
                    labelText: '学科',
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem(value: 0, child: Text('全部')),
                    for (final subject in _subjects)
                      DropdownMenuItem(
                        value: subject.id,
                        child: Text(subject.name),
                      ),
                  ],
                  onChanged: (value) => _updateFilter(
                    MistakeFilter(
                      query: _filter.query,
                      subjectId: value == 0 ? null : value,
                      tagId: _filter.tagId,
                      mastery: _filter.mastery,
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 160,
                child: DropdownButtonFormField<int>(
                  key: const ValueKey('mistakeKnowledgePointFilter'),
                  initialValue: selectedKnowledgePointId,
                  decoration: const InputDecoration(
                    labelText: '知识点',
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem(value: 0, child: Text('全部')),
                    for (final point in knowledgePoints)
                      DropdownMenuItem(
                        value: point.id,
                        child: Text(
                          point.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => _updateFilter(
                    MistakeFilter(
                      query: _filter.query,
                      subjectId: _filter.subjectId,
                      knowledgePointId: value == 0 ? null : value,
                      tagId: _filter.tagId,
                      mastery: _filter.mastery,
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 160,
                child: DropdownButtonFormField<String>(
                  key: const ValueKey('mistakeTagFilter'),
                  initialValue: _filter.tagId ?? '',
                  decoration: const InputDecoration(
                    labelText: '标签',
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem(value: '', child: Text('全部')),
                    for (final tag in _tags)
                      DropdownMenuItem(
                        value: tag.id,
                        child: Text(tag.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (value) => _updateFilter(
                    MistakeFilter(
                      query: _filter.query,
                      subjectId: _filter.subjectId,
                      knowledgePointId: _filter.knowledgePointId,
                      tagId: value == null || value.isEmpty ? null : value,
                      mastery: _filter.mastery,
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 160,
                child: DropdownButtonFormField<String>(
                  key: const ValueKey('mistakeMasteryFilter'),
                  initialValue: _filter.mastery ?? '',
                  decoration: const InputDecoration(
                    labelText: '掌握度',
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(value: '', child: Text('全部')),
                    DropdownMenuItem(value: 'UNMASTERED', child: Text('未掌握')),
                    DropdownMenuItem(value: 'REVIEWING', child: Text('复习中')),
                    DropdownMenuItem(value: 'MASTERED', child: Text('已掌握')),
                  ],
                  onChanged: (value) => _updateFilter(
                    MistakeFilter(
                      query: _filter.query,
                      subjectId: _filter.subjectId,
                      knowledgePointId: _filter.knowledgePointId,
                      tagId: _filter.tagId,
                      mastery: value == null || value.isEmpty ? null : value,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (_filter.hasConditions)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const ValueKey('clearMistakeFiltersButton'),
                onPressed: _clearFilters,
                child: const Text('清除筛选'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_error != null && _items.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 120),
          Center(child: Text('加载失败：${friendlyErrorMessage(_error!)}')),
        ],
      );
    }
    if (_items.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 80),
          const Icon(Icons.inbox_outlined, size: 56),
          const SizedBox(height: 12),
          Center(
            child: Text(
              _filter.hasConditions ? '没有符合搜索和筛选条件的错题' : '还没有错题，可手动新建或使用图片录入',
            ),
          ),
        ],
      );
    }
    final subjectNames = <int, String>{
      for (final subject in _subjects) subject.id: subject.name,
    };
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
      itemCount: _items.length,
      itemBuilder: (context, index) {
        final item = _items[index];
        final mistake = item.mistake;
        final pending = item.pendingUpload;
        if (pending != null) {
          return Card(
            key: ValueKey('mistakeCard_${mistake.id}'),
            child: ListTile(
              onTap: () => _showDetail(item),
              leading: const Icon(Icons.image_outlined),
              title: const Text('图片错题'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: PendingUploadStatus(
                  upload: pending,
                  onRetry: () => _retryUpload(pending.id),
                  onCancel: () => _cancelUpload(pending.id),
                ),
              ),
            ),
          );
        }
        return Card(
          key: ValueKey('mistakeCard_${mistake.id}'),
          child: ListTile(
            onTap: () => _showDetail(item),
            title: Text(
              mistake.content.stemText,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    subjectNames[mistake.subjectId] ??
                        '学科 ${mistake.subjectId}',
                  ),
                  Text('难度 ${mistake.difficulty}'),
                  if (item.syncStatus != LocalSyncStatus.synced)
                    Text(
                      item.syncStatus,
                      key: ValueKey('mistakeStatus_${mistake.id}'),
                      style: TextStyle(
                        color: item.syncStatus == LocalSyncStatus.failed
                            ? Theme.of(context).colorScheme.error
                            : Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                ],
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: ValueKey('editMistake_${mistake.id}'),
                  tooltip: '编辑',
                  onPressed: () => _showEditor(item.mistake),
                  icon: const Icon(Icons.edit_outlined),
                ),
                IconButton(
                  key: ValueKey('deleteMistake_${mistake.id}'),
                  tooltip: '删除',
                  onPressed: () => _delete(item.mistake),
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
          ),
        );
      },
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
      final result = await repository.searchMistakes(_filter);
      final catalog = await repository.fetchCatalog();
      final tags = await repository.fetchTags();
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _items = result.items;
        _filter = result.filter;
        _subjects = catalog.subjects;
        _knowledgePoints = catalog.knowledgePoints;
        _catalog = catalog;
        _tags = tags;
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

  void _updateFilter(MistakeFilter filter) {
    _filter = filter;
    _load();
  }

  void _clearFilters() {
    _searchController.clear();
    _updateFilter(const MistakeFilter());
  }

  Future<void> _showCapture() async {
    await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => const ImageCapturePage()));
  }

  Future<void> _retryUpload(String id) async {
    await AppScope.repositoryOf(context).retryPendingUpload(id);
  }

  Future<void> _cancelUpload(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('取消上传？'),
        content: const Text('本地保存的图片将被删除，且不会创建错题。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('保留'),
          ),
          FilledButton(
            key: const ValueKey('confirmCancelPendingUpload'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('取消上传'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) {
      return;
    }
    await AppScope.repositoryOf(context).cancelPendingUpload(id);
  }

  Future<void> _showTagManager() async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const TagManagementPage()));
    await _load();
  }

  Future<void> _showDetail(MistakeListItem item) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => MistakeDetailPage(
          mistake: item.mistake,
          subjects: _subjects,
          knowledgePoints: _knowledgePoints,
          tags: _tags,
          syncStatus: item.syncStatus,
          pendingUpload: item.pendingUpload,
        ),
      ),
    );
    await _load();
  }

  Future<void> _showEditor([Mistake? mistake]) async {
    await showDialog<Mistake>(
      context: context,
      builder: (context) => MistakeFormDialog(
        original: mistake,
        subjects: _subjects,
        knowledgePoints:
            _catalog?.selectableKnowledgePointsWith(
              mistake?.kpIds ?? const [],
            ) ??
            _knowledgePoints,
        tags: _tags,
      ),
    );
  }

  Future<void> _delete(Mistake mistake) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除错题？'),
        content: const Text('删除操作会保存在本地，并在下次同步时上传。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('confirmDeleteMistake'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) {
      return;
    }
    try {
      await AppScope.repositoryOf(context).deleteMistake(mistake.id);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    }
  }
}
