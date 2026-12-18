import 'package:flutter/material.dart';

import 'zhiyue_section.dart';
import 'zhiyue_theme.dart';

/// 淡紫外框 + 圆角主窗口。桌面/平板宽屏的外壳都套这一层，和原生 Apple 客户端一致。
class ZhiyueWindowFrame extends StatelessWidget {
  const ZhiyueWindowFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: ZhiyueColors.frame,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(30),
          child: ColoredBox(color: ZhiyueColors.window, child: child),
        ),
      ),
    );
  }
}

/// 悬浮在窗口里的白色侧栏：Logo、导航、设置/退出、专注模式卡片。
class ZhiyueSidebar extends StatelessWidget {
  const ZhiyueSidebar({
    super.key,
    required this.mini,
    required this.selected,
    required this.dueCount,
    required this.onSelect,
    required this.onToggleMini,
    required this.onLogout,
    required this.onStartFocus,
  });

  final bool mini;
  final ZhiyueSection selected;
  final int dueCount;
  final ValueChanged<ZhiyueSection> onSelect;
  final VoidCallback onToggleMini;
  final VoidCallback onLogout;
  final ValueChanged<int> onStartFocus;

  static const _scrolling = ZhiyueSection.navigation;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 0, 14),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // 右侧留出切换按钮的一半宽度，让整个按钮都在命中范围内。
          Padding(
            padding: const EdgeInsets.only(right: 17),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: mini ? 74 : 244,
              padding: const EdgeInsets.fromLTRB(14, 20, 14, 14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(30),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 6, bottom: 12),
                    child: Row(
                      children: [
                        const ZhiyueLogo(size: 36),
                        if (!mini) ...[
                          const SizedBox(width: 10),
                          const Flexible(
                            child: Text(
                              '学而时习',
                              maxLines: 1,
                              overflow: TextOverflow.clip,
                              style: TextStyle(
                                color: ZhiyueColors.blue,
                                fontSize: 23,
                                fontWeight: FontWeight.w500,
                                letterSpacing: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      padding: EdgeInsets.zero,
                      children: [
                        for (final section in _scrolling)
                          ZhiyueNavRow(
                            key: ValueKey('sidebar_${section.name}'),
                            icon: section == selected
                                ? section.selectedIcon
                                : section.icon,
                            title: section.title,
                            mini: mini,
                            selected: section == selected,
                            badge: switch (section) {
                              ZhiyueSection.review when dueCount > 0 => (
                                '$dueCount',
                                false,
                              ),
                              ZhiyueSection.tutor => ('AI', true),
                              _ => null,
                            },
                            onTap: () => onSelect(section),
                          ),
                      ],
                    ),
                  ),
                  const Divider(
                    height: 17,
                    thickness: 1,
                    indent: 6,
                    endIndent: 6,
                  ),
                  ZhiyueNavRow(
                    key: const ValueKey('sidebar_settings'),
                    icon: Icons.settings_outlined,
                    title: '设置',
                    mini: mini,
                    selected:
                        selected == ZhiyueSection.settings ||
                        selected == ZhiyueSection.models ||
                        selected == ZhiyueSection.export,
                    onTap: () => onSelect(ZhiyueSection.settings),
                  ),
                  ZhiyueNavRow(
                    key: const ValueKey('sidebar_logout'),
                    icon: Icons.logout,
                    title: '退出登录',
                    mini: mini,
                    onTap: onLogout,
                  ),
                  const SizedBox(height: 8),
                  ZhiyueFocusCard(mini: mini, onStart: onStartFocus),
                ],
              ),
            ),
          ),
          Positioned(
            right: 0,
            top: 28,
            child: Tooltip(
              message: mini ? '展开侧栏' : '收起侧栏',
              child: GestureDetector(
                key: const ValueKey('sidebarToggle'),
                onTap: onToggleMini,
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: const Color(0xFFDBE7FC),
                    shape: BoxShape.circle,
                    border: Border.all(color: ZhiyueColors.window, width: 3),
                  ),
                  child: Icon(
                    mini ? Icons.chevron_right : Icons.chevron_left,
                    size: 18,
                    color: ZhiyueColors.blueDark,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ZhiyueNavRow extends StatefulWidget {
  const ZhiyueNavRow({
    super.key,
    required this.icon,
    required this.title,
    required this.mini,
    required this.onTap,
    this.selected = false,
    this.badge,
  });

  final IconData icon;
  final String title;
  final bool mini;
  final bool selected;
  final (String, bool)? badge;
  final VoidCallback onTap;

  @override
  State<ZhiyueNavRow> createState() => _ZhiyueNavRowState();
}

class _ZhiyueNavRowState extends State<ZhiyueNavRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    final color = selected ? ZhiyueColors.blueDark : const Color(0xFF747885);
    final badge = widget.badge;
    return Semantics(
      button: true,
      selected: selected,
      label: widget.title,
      child: Tooltip(
        message: widget.mini ? widget.title : '',
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: Container(
              height: 37,
              margin: const EdgeInsets.only(bottom: 2),
              padding: const EdgeInsets.symmetric(horizontal: 13),
              decoration: BoxDecoration(
                color: selected
                    ? ZhiyueColors.blueSoft
                    : (_hover ? const Color(0xFFF3F5F9) : Colors.transparent),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Row(
                mainAxisAlignment: widget.mini
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  Icon(widget.icon, size: 18, color: color),
                  if (!widget.mini) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          color: color,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (badge != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: badge.$2
                              ? ZhiyueColors.blue
                              : const Color(0xFFD3E4FD),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          badge.$1,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: badge.$2
                                ? Colors.white
                                : ZhiyueColors.blueDark,
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 侧栏底部的深蓝「专注模式」卡片：选 25 或 45 分钟，进入学习会话。
class ZhiyueFocusCard extends StatefulWidget {
  const ZhiyueFocusCard({super.key, required this.mini, required this.onStart});

  final bool mini;
  final ValueChanged<int> onStart;

  @override
  State<ZhiyueFocusCard> createState() => _ZhiyueFocusCardState();
}

class _ZhiyueFocusCardState extends State<ZhiyueFocusCard> {
  int _minutes = 25;

  @override
  Widget build(BuildContext context) {
    if (widget.mini) {
      return Tooltip(
        message: '开始专注',
        child: GestureDetector(
          key: const ValueKey('openFocusSessionButton'),
          onTap: () => widget.onStart(_minutes),
          child: Container(
            height: 46,
            decoration: BoxDecoration(
              color: ZhiyueColors.navy,
              borderRadius: BorderRadius.circular(18),
            ),
            child: const Icon(Icons.track_changes, color: Colors.white),
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF263367), ZhiyueColors.navy],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Expanded(
                child: Text(
                  '专注模式',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(Icons.auto_awesome, size: 15, color: Color(0xFF9DB6FF)),
            ],
          ),
          const SizedBox(height: 2),
          const Text(
            '放下干扰，专心学一会儿',
            style: TextStyle(color: Color(0xCCFFFFFF), fontSize: 12),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final minutes in const [25, 45])
                GestureDetector(
                  onTap: () => setState(() => _minutes = minutes),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: _minutes == minutes
                          ? Colors.white
                          : const Color(0x26FFFFFF),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '$minutes 分钟',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: _minutes == minutes
                            ? ZhiyueColors.navy
                            : Colors.white,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          GestureDetector(
            key: const ValueKey('openFocusSessionButton'),
            behavior: HitTestBehavior.opaque,
            onTap: () => widget.onStart(_minutes),
            child: const Row(
              children: [
                Expanded(
                  child: Text(
                    '开始专注',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 13.5,
                    ),
                  ),
                ),
                Icon(Icons.arrow_forward, size: 16, color: Colors.white),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 页头右侧的圆形白色图标按钮（搜索、通知）。
class ZhiyueCircleButton extends StatelessWidget {
  const ZhiyueCircleButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.dot = false,
    this.size = 40,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool dot;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: GestureDetector(
          onTap: onPressed,
          child: Container(
            width: size,
            height: size,
            decoration: const BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(icon, size: size * 0.45, color: ZhiyueColors.ink),
                if (dot)
                  Positioned(
                    right: size * 0.27,
                    top: size * 0.22,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: ZhiyueColors.blue,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 「已同步 / 同步中」胶囊。
class ZhiyueSyncChip extends StatelessWidget {
  const ZhiyueSyncChip({super.key, required this.syncing, this.onPressed});

  final bool syncing;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const ValueKey('shellSyncButton'),
      onTap: syncing ? null : onPressed,
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              syncing ? Icons.sync : Icons.check,
              size: 14,
              color: syncing ? ZhiyueColors.blue : ZhiyueColors.green,
            ),
            const SizedBox(width: 6),
            Text(
              syncing ? '同步中…' : '已同步',
              style: const TextStyle(fontSize: 12, color: ZhiyueColors.sub),
            ),
          ],
        ),
      ),
    );
  }
}

/// 页头：大标题 + 副标题 + 右侧同步胶囊、搜索、通知。
class ZhiyueHeader extends StatelessWidget {
  const ZhiyueHeader({
    super.key,
    required this.title,
    this.subtitle,
    required this.syncing,
    required this.hasUnread,
    required this.onSync,
    required this.onSearch,
    required this.onNotifications,
    this.big = false,
    this.padding = const EdgeInsets.fromLTRB(38, 26, 28, 6),
  });

  final String title;
  final String? subtitle;
  final bool syncing;
  final bool hasUnread;
  final VoidCallback onSync;
  final VoidCallback onSearch;
  final VoidCallback onNotifications;
  final bool big;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  key: const ValueKey('shellTitle'),
                  maxLines: big ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: big ? 38 : 30,
                    height: big ? 1.18 : 1.25,
                    fontWeight: FontWeight.w600,
                    color: ZhiyueColors.ink,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: ZhiyueColors.sub,
                      fontSize: 13.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ZhiyueSyncChip(syncing: syncing, onPressed: onSync),
              const SizedBox(width: 10),
              ZhiyueCircleButton(
                key: const ValueKey('shellSearchButton'),
                icon: Icons.search,
                tooltip: '搜索错题',
                onPressed: onSearch,
              ),
              const SizedBox(width: 10),
              ZhiyueCircleButton(
                key: const ValueKey('shellNotificationsButton'),
                icon: Icons.notifications_none_rounded,
                tooltip: hasUnread ? '通知，有未读' : '通知',
                onPressed: onNotifications,
                dot: hasUnread,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
