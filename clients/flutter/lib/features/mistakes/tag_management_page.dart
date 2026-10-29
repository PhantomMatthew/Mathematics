import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/mistakes/tag_form_dialog.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class TagManagementPage extends StatefulWidget {
  const TagManagementPage({super.key});

  @override
  State<TagManagementPage> createState() => _TagManagementPageState();
}

class _TagManagementPageState extends State<TagManagementPage> {
  AppRepository? _repository;
  int _loadedRevision = -1;
  int _loadGeneration = 0;
  List<Tag> _tags = const [];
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

  int get _customCount => _tags.where((tag) => !tag.isSystem).length;
  bool get _atLimit => _customCount >= maxTagsPerUser;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('标签管理')),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _atLimit
                    ? '自定义标签 $_customCount/$maxTagsPerUser，已达上限，请先删除不用的标签'
                    : '自定义标签 $_customCount/$maxTagsPerUser · 名称 1–$maxTagNameLength 字，不区分大小写',
                key: const ValueKey('tagLimitHint'),
              ),
            ),
          ),
          Expanded(child: _buildBody()),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('addTagButton'),
        heroTag: 'addTagFab',
        onPressed: _atLimit ? null : () => _showEditor(),
        icon: const Icon(Icons.add),
        label: const Text('新建标签'),
      ),
    );
  }

  Widget _buildBody() {
    if (_error != null && _tags.isEmpty) {
      return Center(child: Text('加载失败：${friendlyErrorMessage(_error!)}'));
    }
    if (_tags.isEmpty) {
      return const Center(child: Text('还没有标签，点击右下角新建'));
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
      itemCount: _tags.length,
      itemBuilder: (context, index) {
        final tag = _tags[index];
        return Card(
          key: ValueKey('tagCard_${tag.id}'),
          child: ListTile(
            title: Text(tag.name),
            subtitle: Text(
              '${tag.mistakeCount ?? 0} 道错题（不含已归档） · 排序 ${tag.sortOrder}',
              key: ValueKey('tagCount_${tag.id}'),
            ),
            trailing: tag.isSystem
                ? Text(
                    '系统预置 · 只读',
                    key: ValueKey('systemTagReadOnly_${tag.id}'),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        key: ValueKey('editTag_${tag.id}'),
                        tooltip: '编辑标签',
                        onPressed: () => _showEditor(tag),
                        icon: const Icon(Icons.edit_outlined),
                      ),
                      IconButton(
                        key: ValueKey('deleteTag_${tag.id}'),
                        tooltip: '删除标签',
                        onPressed: () => _delete(tag),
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
      final tags = await repository.fetchTags();
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() => _tags = tags);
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

  Future<void> _showEditor([Tag? tag]) async {
    final nextSortOrder = _tags.isEmpty
        ? 0
        : _tags
                  .map((item) => item.sortOrder)
                  .reduce((left, right) => left > right ? left : right) +
              1;
    await showDialog<Tag>(
      context: context,
      builder: (context) =>
          TagFormDialog(original: tag, initialSortOrder: nextSortOrder),
    );
    await _load();
  }

  Future<void> _delete(Tag tag) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除标签“${tag.name}”？'),
        content: const Text('删除将在本地生效，并在下次同步时上传。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('confirmDeleteTag'),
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
      final detached = await AppScope.repositoryOf(context).deleteTag(tag);
      if (mounted && detached > 0) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('已从 $detached 道错题中移除该标签')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    }
  }
}
