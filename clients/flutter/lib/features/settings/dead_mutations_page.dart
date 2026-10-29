import 'package:flutter/material.dart';
import 'package:math_mistakes/data/db/local_store.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class DeadMutationsPage extends StatefulWidget {
  const DeadMutationsPage({super.key});

  @override
  State<DeadMutationsPage> createState() => _DeadMutationsPageState();
}

class _DeadMutationsPageState extends State<DeadMutationsPage> {
  AppRepository? _repository;
  int _loadedRevision = -1;
  int _loadGeneration = 0;
  List<DeadMutation> _items = const [];
  bool _loading = true;
  bool _acting = false;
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
    return Scaffold(
      appBar: AppBar(
        title: const Text('死信管理'),
        actions: [
          IconButton(
            key: const ValueKey('reloadDeadMutationsButton'),
            tooltip: '重新加载',
            onPressed: _acting ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_error != null && _items.isEmpty) {
      return Center(child: Text('加载失败：${friendlyErrorMessage(_error!)}'));
    }
    if (_items.isEmpty) {
      return const Center(child: Text('没有死信 mutation'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _items.length,
      itemBuilder: (context, index) {
        final item = _items[index];
        final mutation = item.mutation;
        return Card(
          key: ValueKey('deadMutation_${mutation.mutationId}'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${mutation.entityType} · ${mutation.op}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                SelectableText('实体：${mutation.entityId}'),
                SelectableText('mutation：${mutation.mutationId}'),
                Text('scope：${item.scope}'),
                const SizedBox(height: 8),
                Text(
                  item.failureCode.isEmpty
                      ? '失败码：未提供'
                      : '失败码：${item.failureCode}',
                  key: ValueKey('deadFailureCode_${mutation.mutationId}'),
                ),
                Text(
                  item.failureMessage.isEmpty
                      ? '失败原因：未提供'
                      : '失败原因：${item.failureMessage}',
                  key: ValueKey('deadFailureMessage_${mutation.mutationId}'),
                ),
                if (backendErrorMessage(item.failureCode) != null)
                  Text(
                    '说明：${backendErrorMessage(item.failureCode)}',
                    key: ValueKey('deadFailureHint_${mutation.mutationId}'),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  children: [
                    FilledButton.icon(
                      key: ValueKey('retryMutation_${mutation.mutationId}'),
                      onPressed: _acting ? null : () => _retry(item),
                      icon: const Icon(Icons.refresh),
                      label: const Text('重试'),
                    ),
                    OutlinedButton.icon(
                      key: ValueKey('discardMutation_${mutation.mutationId}'),
                      onPressed: _acting ? null : () => _discard(item),
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('丢弃'),
                    ),
                  ],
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
      final items = await repository.fetchDeadMutations();
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() => _items = items);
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

  Future<void> _retry(DeadMutation item) async {
    setState(() => _acting = true);
    try {
      await AppScope.repositoryOf(
        context,
      ).retryDeadMutation(item.scope, item.mutation.mutationId);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已恢复为 PENDING，等待同步')));
      }
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    } finally {
      if (mounted) {
        setState(() => _acting = false);
      }
    }
  }

  Future<void> _discard(DeadMutation item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('丢弃这条死信？'),
        content: const Text('只删除本地队列项；create 乐观实体会移除，update 实体等待后续下行收敛。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('confirmDiscardMutation'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('丢弃'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) {
      return;
    }
    setState(() => _acting = true);
    try {
      await AppScope.repositoryOf(
        context,
      ).discardDeadMutation(item.scope, item.mutation.mutationId);
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    } finally {
      if (mounted) {
        setState(() => _acting = false);
      }
    }
  }
}
