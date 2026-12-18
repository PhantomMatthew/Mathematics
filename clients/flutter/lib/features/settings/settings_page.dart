import 'package:flutter/material.dart';
import 'package:math_mistakes/features/family/family_workspace.dart';
import 'package:math_mistakes/features/notebook/notebook_workspace.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/classes/class_home_page.dart';
import 'package:math_mistakes/features/settings/curriculum_page.dart';
import 'package:math_mistakes/features/settings/notification_preferences_page.dart';
import 'package:math_mistakes/features/settings/profile_page.dart';
import 'package:math_mistakes/shared/user_avatar.dart';
import 'package:math_mistakes/features/settings/dead_mutations_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  AppRepository? _repository;
  int _loadedRevision = -1;
  int _loadGeneration = 0;
  int _deadMutationCount = 0;
  bool _loggingOut = false;
  String? _errorText;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context);
    final revision = AppScope.controllerOf(context).dataRevision;
    if (_repository != repository || _loadedRevision != revision) {
      _repository = repository;
      _loadedRevision = revision;
      _loadDeadMutationCount();
    }
  }

  bool _avatarRefreshed = false;

  Future<void> _refreshExpiredAvatar() async {
    if (_avatarRefreshed) return;
    _avatarRefreshed = true;
    try {
      await AppScope.repositoryOf(context).loadProfile();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.controllerOf(context);
    final repository = AppScope.repositoryOf(context);
    final phone = repository.currentUser?.phone ?? '';
    return Scaffold(
      appBar: widget.embedded ? null : AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            leading: const Icon(Icons.family_restroom),
            title: const Text('家庭与家长'),
            subtitle: const Text('孩子档案、邀请授权、家长协助与共享管理（在线）'),
            onTap: _loggingOut
                ? null
                : () => Navigator.of(context).push<void>(
                    MaterialPageRoute(builder: (_) => const FamilyWorkspace()),
                  ),
          ),
          Card(
            child: ListTile(
              key: const ValueKey('profileTile'),
              leading: UserAvatar(
                key: const ValueKey('settingsAvatar'),
                url: repository.currentUser?.avatarUrl ?? '',
                onLoadError: _refreshExpiredAvatar,
              ),
              title: const Text('个人资料'),
              subtitle: Text(phone.isEmpty ? '昵称、年级' : phone),
              trailing: const Icon(Icons.chevron_right),
              onTap: _loggingOut
                  ? null
                  : () => Navigator.of(context).push<void>(
                      MaterialPageRoute(builder: (_) => const ProfilePage()),
                    ),
            ),
          ),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.library_books_outlined),
                  title: const Text('笔记工作区'),
                  subtitle: const Text('档案、重做、笔记本、计划、回收站与备份（在线）'),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => const NotebookWorkspace(),
                    ),
                  ),
                ),
                ListTile(
                  key: const ValueKey('curriculumTile'),
                  leading: const Icon(Icons.menu_book_outlined),
                  title: const Text('教材版本'),
                  subtitle: const Text('按教材筛选知识点'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _loggingOut
                      ? null
                      : () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => const CurriculumPage(),
                          ),
                        ),
                ),
                ListTile(
                  key: const ValueKey('notificationPrefsTile'),
                  leading: const Icon(Icons.notifications_outlined),
                  title: const Text('通知设置'),
                  subtitle: const Text('通知类别与免打扰'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _loggingOut
                      ? null
                      : () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => const NotificationPreferencesPage(),
                          ),
                        ),
                ),
                ListTile(
                  key: const ValueKey('classesTile'),
                  leading: const Icon(Icons.groups_outlined),
                  title: const Text('班级'),
                  subtitle: const Text('加入班级、我的作业'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _loggingOut
                      ? null
                      : () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => const ClassHomePage(),
                          ),
                        ),
                ),
              ],
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('数据同步', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  Text(
                    '死信 mutation：$_deadMutationCount',
                    key: const ValueKey('deadMutationCount'),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const ValueKey('syncNowButton'),
                    onPressed: controller.isSyncing || _loggingOut
                        ? null
                        : _syncNow,
                    icon: controller.isSyncing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync),
                    label: Text(controller.isSyncing ? '同步中…' : '立即同步'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const ValueKey('manageDeadMutationsButton'),
                    onPressed: _loggingOut ? null : _showDeadMutations,
                    icon: const Icon(Icons.error_outline),
                    label: const Text('管理死信'),
                  ),
                ],
              ),
            ),
          ),
          if (_errorText != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                _errorText!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('deleteAccountButton'),
            onPressed: _loggingOut ? null : _deleteAccount,
            icon: const Icon(Icons.delete_forever),
            label: const Text('注销账号'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
          ),
          OutlinedButton.icon(
            key: const ValueKey('logoutButton'),
            onPressed: _loggingOut ? null : _logout,
            icon: const Icon(Icons.logout),
            label: Text(_loggingOut ? '正在登出…' : '登出'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _loadDeadMutationCount() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    final generation = ++_loadGeneration;
    try {
      final count = await repository.deadMutationCount();
      if (mounted && generation == _loadGeneration) {
        setState(() => _deadMutationCount = count);
      }
    } catch (_) {}
  }

  Future<void> _showDeadMutations() async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const DeadMutationsPage()));
    await _loadDeadMutationCount();
  }

  Future<void> _syncNow() async {
    setState(() => _errorText = null);
    try {
      await AppScope.controllerOf(context).syncNow();
      if (!mounted) {
        return;
      }
      await _loadDeadMutationCount();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('同步完成')));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _errorText = friendlyErrorMessage(error));
        await _loadDeadMutationCount();
      }
    }
  }

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确定注销账号？'),
        content: const Text(
          '账号将停用，成功后清空本机登录凭据、错题和同步缓存。'
          '恢复账号须遵循服务端冷静期规则。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('confirmDeleteAccountButton'),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认注销'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _loggingOut = true;
      _errorText = null;
    });
    try {
      await AppScope.repositoryOf(context).deleteAccount();
    } catch (error) {
      if (mounted) {
        setState(() => _errorText = '注销失败，请重试：${friendlyErrorMessage(error)}');
      }
    } finally {
      if (mounted) setState(() => _loggingOut = false);
    }
  }

  Future<void> _logout() async {
    setState(() {
      _loggingOut = true;
      _errorText = null;
    });
    try {
      await AppScope.repositoryOf(context).logout();
    } catch (error) {
      if (mounted) {
        setState(() => _errorText = friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _loggingOut = false);
      }
    }
  }
}
