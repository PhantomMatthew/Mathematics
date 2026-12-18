import 'dart:async';

import 'package:flutter/material.dart';
import 'package:math_mistakes/features/capture/image_capture_page.dart';
import 'package:math_mistakes/features/competition/competition_page.dart';
import 'package:math_mistakes/features/export/export_page.dart';
import 'package:math_mistakes/features/knowledge/knowledge_page.dart';
import 'package:math_mistakes/features/mistakes/mistakes_page.dart';
import 'package:math_mistakes/features/notebook/focus_page.dart';
import 'package:math_mistakes/features/notebook/notebook_workspace.dart';
import 'package:math_mistakes/features/practice/practice_home_page.dart';
import 'package:math_mistakes/features/review/review_page.dart';
import 'package:math_mistakes/features/settings/settings_page.dart';
import 'package:math_mistakes/features/stats/stats_page.dart';
import 'package:math_mistakes/features/zhiyue/zhiyue_home_page.dart';
import 'package:math_mistakes/features/zhiyue/zhiyue_section.dart';
import 'package:math_mistakes/features/zhiyue/zhiyue_shell_widgets.dart';
import 'package:math_mistakes/features/zhiyue/zhiyue_theme.dart';
import 'package:math_mistakes/features/zhiyue/zhiyue_workspace_pages.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

export 'package:math_mistakes/features/zhiyue/zhiyue_section.dart';

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  static const double _wideLayoutBreakpoint = 720;

  ZhiyueSection _section = ZhiyueSection.home;
  final List<ZhiyueSection> _visited = [ZhiyueSection.home];
  String? _tutorPrompt;
  int _dueCount = 0;
  int _loadedRevision = -1;
  bool _profileRequested = false;
  bool? _sidebarMini;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final revision = AppScope.controllerOf(context).dataRevision;
    if (_loadedRevision != revision) {
      _loadedRevision = revision;
      unawaited(_loadDueCount());
    }
    if (!_profileRequested) {
      _profileRequested = true;
      unawaited(_loadProfile());
    }
  }

  Future<void> _loadProfile() async {
    try {
      await AppScope.repositoryOf(context).loadProfile();
      if (mounted) setState(() {});
    } catch (_) {
      // Cached session data remains usable when the profile cannot refresh.
    }
  }

  Future<void> _loadDueCount() async {
    try {
      final queue = await AppScope.repositoryOf(context).fetchDueReviewQueue();
      if (mounted) setState(() => _dueCount = queue.length);
    } catch (_) {
      // The review page surfaces its own actionable loading error.
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= _wideLayoutBreakpoint;
        final mini = _sidebarMini ?? constraints.maxWidth < 1150;
        // 窗口够宽时首页自带贯通的右侧个人栏，页头交给首页摆（宽度 ≥ 原生客户端的 1260）
        final railHome =
            wide && constraints.maxWidth - 20 - 14 - (mini ? 74 : 244) >= 980;
        final pageStack = IndexedStack(
          index: _visited.indexOf(_section),
          children: [
            for (final section in _visited)
              _buildPage(section, railHome: railHome, wide: wide),
          ],
        );
        if (wide) {
          return Scaffold(
            backgroundColor: ZhiyueColors.frame,
            body: SafeArea(
              child: ZhiyueWindowFrame(
                child: Row(
                  children: [
                    ZhiyueSidebar(
                      mini: mini,
                      selected: _section,
                      dueCount: _dueCount,
                      onSelect: _selectPage,
                      onToggleMini: () => setState(() => _sidebarMini = !mini),
                      onLogout: _confirmLogout,
                      onStartFocus: _openFocus,
                    ),
                    Expanded(
                      child: Column(
                        children: [
                          if (!(railHome && _section == ZhiyueSection.home))
                            _buildHeader(compact: false),
                          Expanded(child: pageStack),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                _buildHeader(compact: true),
                Expanded(child: pageStack),
              ],
            ),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _mobileIndex,
            onDestinationSelected: _selectMobile,
            destinations: [
              for (final section in ZhiyueSection.primary)
                NavigationDestination(
                  icon: Badge.count(
                    count: _dueCount,
                    isLabelVisible:
                        section == ZhiyueSection.review && _dueCount > 0,
                    child: Icon(section.icon),
                  ),
                  selectedIcon: Icon(section.selectedIcon),
                  label: _shortTitle(section),
                  tooltip: section.title,
                ),
              const NavigationDestination(
                icon: Icon(Icons.more_horiz),
                selectedIcon: Icon(Icons.more_horiz),
                label: '更多',
                tooltip: '更多页面',
              ),
            ],
          ),
        );
      },
    );
  }

  int get _mobileIndex {
    final index = ZhiyueSection.primary.indexOf(_section);
    return index < 0 ? ZhiyueSection.primary.length : index;
  }

  String _shortTitle(ZhiyueSection section) => switch (section) {
    ZhiyueSection.home => '首页',
    ZhiyueSection.review => '复习',
    ZhiyueSection.mistakes => '错题',
    ZhiyueSection.capture => '录入',
    ZhiyueSection.tutor => 'AI 导师',
    _ => section.title,
  };

  Widget _buildPage(
    ZhiyueSection section, {
    bool railHome = false,
    bool wide = false,
  }) {
    return KeyedSubtree(
      key: ValueKey('zhiyuePage_$section'),
      child: switch (section) {
        ZhiyueSection.home => ZhiyueHomePage(
          onNavigate: _selectPage,
          onAskTutor: _askTutor,
          railLayout: railHome,
          header: railHome ? _buildHeader(compact: false) : null,
        ),
        ZhiyueSection.review => const ReviewPage(embedded: true),
        ZhiyueSection.mistakes => const MistakesPage(embedded: true),
        ZhiyueSection.capture => ImageCapturePage(
          embedded: true,
          onCompleted: () => _selectPage(ZhiyueSection.mistakes),
        ),
        ZhiyueSection.tutor => ZhiyueTutorPage(initialPrompt: _tutorPrompt),
        ZhiyueSection.practice => const PracticeHomePage(embedded: true),
        ZhiyueSection.graph => const KnowledgePage(embedded: true),
        ZhiyueSection.library => const NotebookWorkspace(embedded: true),
        ZhiyueSection.plan => const ZhiyuePlanPage(),
        ZhiyueSection.stats => const StatsPage(embedded: true),
        ZhiyueSection.compete => const CompetitionPage(embedded: true),
        ZhiyueSection.groups => const ZhiyueGroupsPage(),
        ZhiyueSection.settings when wide => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(38, 4, 28, 4),
              child: Row(
                children: [
                  for (final target in const [
                    ZhiyueSection.models,
                    ZhiyueSection.export,
                  ]) ...[
                    OutlinedButton.icon(
                      key: ValueKey('settings_open_${target.name}'),
                      onPressed: () => _selectPage(target),
                      icon: Icon(target.icon, size: 18),
                      label: Text(target.title),
                    ),
                    const SizedBox(width: 10),
                  ],
                ],
              ),
            ),
            const Expanded(child: SettingsPage(embedded: true)),
          ],
        ),
        ZhiyueSection.settings => const SettingsPage(embedded: true),
        ZhiyueSection.models => ZhiyueModelsPage(onNavigate: _selectPage),
        ZhiyueSection.export => const ExportPage(embedded: true),
      },
    );
  }

  Widget _buildHeader({required bool compact}) {
    final controller = AppScope.controllerOf(context);
    final repository = AppScope.repositoryOf(context);
    final user = repository.currentUser;
    final name = user?.nickname.trim().isNotEmpty == true
        ? user!.nickname.trim()
        : '同学';
    final title = _section == ZhiyueSection.home
        ? '${_greeting()}，$name'
        : _section.title;
    final subtitle = _section == ZhiyueSection.home
        ? _dueCount > 0
              ? '今天有 $_dueCount 道错题待复习'
              : '今日复习已完成，继续保持'
        : _section.subtitle;
    if (!compact) {
      final home = _section == ZhiyueSection.home;
      return ZhiyueHeader(
        title: home
            ? '${_greeting()}，$name\n${_dueCount > 0 ? '今天有 $_dueCount 道错题待复习 ✍️' : '今日复习已完成 🎉'}'
            : _section.title,
        subtitle: home ? null : _section.subtitle,
        big: home,
        syncing: controller.isSyncing,
        hasUnread: _dueCount > 0,
        onSync: _sync,
        onSearch: () => _selectPage(ZhiyueSection.mistakes),
        onNotifications: _showNotifications,
      );
    }
    return Material(
      color: ZhiyueColors.window,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 8),
        child: Row(
          children: [
            const ZhiyueLogo(size: 34),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w600,
                      color: ZhiyueColors.ink,
                    ),
                  ),
                  if (_section != ZhiyueSection.home)
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: ZhiyueColors.sub,
                        fontSize: 11,
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              key: const ValueKey('shellSearchButton'),
              tooltip: '搜索错题',
              onPressed: () => _selectPage(ZhiyueSection.mistakes),
              icon: const Icon(Icons.search),
            ),
            IconButton(
              key: const ValueKey('shellNotificationsButton'),
              tooltip: _dueCount > 0 ? '通知，有 $_dueCount 道待复习' : '通知',
              onPressed: _showNotifications,
              icon: Badge.count(
                count: _dueCount,
                isLabelVisible: _dueCount > 0,
                child: const Icon(Icons.notifications_none_rounded),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 6) return '夜深了';
    if (hour < 12) return '早上好';
    if (hour < 18) return '下午好';
    return '晚上好';
  }

  void _openFocus(int minutes) {
    final session = AppScope.controllerOf(context).focusSession;
    if (session == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('学习会话正在恢复，请稍后重试')));
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            FocusPage(session: session, managed: true, initialWork: '$minutes'),
      ),
    );
  }

  Future<void> _confirmLogout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('退出后需要重新登录才能继续学习。本机未同步的修改会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('confirmLogoutButton'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('退出登录'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await AppScope.repositoryOf(context).logout();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    }
  }

  void _selectMobile(int index) {
    if (index == ZhiyueSection.primary.length) {
      _showMore();
      return;
    }
    _selectPage(ZhiyueSection.primary[index]);
  }

  void _selectPage(ZhiyueSection section) {
    setState(() {
      _section = section;
      if (!_visited.contains(section)) _visited.add(section);
      if (section != ZhiyueSection.tutor) _tutorPrompt = null;
    });
  }

  void _askTutor(String question) {
    setState(() {
      _tutorPrompt = question;
      _section = ZhiyueSection.tutor;
      if (!_visited.contains(ZhiyueSection.tutor)) {
        _visited.add(ZhiyueSection.tutor);
      }
    });
  }

  Future<void> _sync() async {
    try {
      await AppScope.controllerOf(context).syncNow();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('同步完成')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    }
  }

  Future<void> _showMore() async {
    final selected = await showModalBottomSheet<ZhiyueSection>(
      context: context,
      showDragHandle: true,
      backgroundColor: ZhiyueColors.window,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          children: [
            Text('学习工具', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            for (final section in [
              ...ZhiyueSection.navigation.where(
                (item) => !ZhiyueSection.primary.contains(item),
              ),
              ZhiyueSection.export,
            ])
              Card(
                child: ListTile(
                  key: ValueKey('more_${section.name}'),
                  leading: Icon(section.icon),
                  title: Text(section.title),
                  subtitle: Text(
                    section.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(context, section),
                ),
              ),
            const SizedBox(height: 12),
            Text('账号与偏好', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            for (final section in [
              ZhiyueSection.settings,
              ZhiyueSection.models,
            ])
              Card(
                child: ListTile(
                  key: ValueKey('more_${section.name}'),
                  leading: Icon(section.icon),
                  title: Text(section.title),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(context, section),
                ),
              ),
            const _FocusButton(extended: true),
          ],
        ),
      ),
    );
    if (selected != null) _selectPage(selected);
  }

  Future<void> _showNotifications() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('通知', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: const Icon(
                    Icons.today_outlined,
                    color: ZhiyueColors.blue,
                  ),
                  title: const Text('今日复习'),
                  subtitle: Text(
                    _dueCount > 0 ? '有 $_dueCount 道错题今天到期' : '今日复习队列已完成',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Navigator.pop(context);
                    _selectPage(ZhiyueSection.review);
                  },
                ),
              ),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.sync, color: ZhiyueColors.green),
                  title: Text(
                    AppScope.controllerOf(context).isSyncing
                        ? '正在同步'
                        : '学习数据同步',
                  ),
                  subtitle: const Text('检查本机变更与云端数据'),
                  onTap: () {
                    Navigator.pop(context);
                    _sync();
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FocusButton extends StatelessWidget {
  const _FocusButton({required this.extended});

  final bool extended;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: extended ? double.infinity : 52,
      child: FilledButton.icon(
        key: const ValueKey('openFocusSessionButton'),
        style: FilledButton.styleFrom(
          backgroundColor: ZhiyueColors.navy,
          padding: EdgeInsets.symmetric(
            horizontal: extended ? 16 : 12,
            vertical: 14,
          ),
        ),
        onPressed: () {
          final session = AppScope.controllerOf(context).focusSession;
          if (session == null) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('学习会话正在恢复，请稍后重试')));
            return;
          }
          Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => FocusPage(session: session, managed: true),
            ),
          );
        },
        icon: const Icon(Icons.track_changes, size: 18),
        label: extended ? const Text('学习会话与专注') : const SizedBox.shrink(),
      ),
    );
  }
}
