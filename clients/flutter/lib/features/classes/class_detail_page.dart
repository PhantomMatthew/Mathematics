import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/features/classes/assignment_pages.dart';
import 'package:math_mistakes/features/classes/async_section.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class ClassDetailPage extends StatelessWidget {
  const ClassDetailPage({
    super.key,
    required this.schoolClass,
    this.orgArchived = false,
  });

  final SchoolClass schoolClass;
  final bool orgArchived;

  @override
  Widget build(BuildContext context) {
    if (!schoolClass.isStudent) {
      return _TeacherClassPage(
        schoolClass: schoolClass,
        orgArchived: orgArchived,
      );
    }
    return _StudentClassPage(schoolClass: schoolClass);
  }
}

class _StudentClassPage extends StatefulWidget {
  const _StudentClassPage({required this.schoolClass});

  final SchoolClass schoolClass;

  @override
  State<_StudentClassPage> createState() => _StudentClassPageState();
}

class _StudentClassPageState extends State<_StudentClassPage> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.schoolClass;
    return Scaffold(
      appBar: AppBar(title: Text(item.name)),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Card(
            child: ListTile(
              title: Text(item.name),
              subtitle: Text(item.orgName),
            ),
          ),
          ConsentSwitch(
            classId: item.id,
            allowed: item.allowMistakeDetail,
            initialValue: item.myShareMistakeDetail,
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('leaveClassButton'),
            onPressed: _busy ? null : _leave,
            icon: const Icon(Icons.logout),
            label: const Text('退出班级'),
          ),
        ],
      ),
    );
  }

  Future<void> _leave() async {
    final api = AppScope.repositoryOf(context).org.api;
    final ok = await confirmAction(
      context,
      title: '退出班级',
      message: '退出后老师将不再看到你的学习统计，确定退出吗？',
    );
    if (!ok || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await api.leaveClass(widget.schoolClass.id);
      if (mounted) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        showMessage(context, friendlyErrorMessage(error));
      }
    }
  }
}

/// Student-controlled switch: share mistake detail with this class's teachers.
class ConsentSwitch extends StatefulWidget {
  const ConsentSwitch({
    super.key,
    required this.classId,
    required this.allowed,
    this.initialValue,
  });

  final String classId;
  final bool allowed;

  /// Server state from the Class object.
  final bool? initialValue;

  @override
  State<ConsentSwitch> createState() => _ConsentSwitchState();
}

class _ConsentSwitchState extends State<ConsentSwitch> {
  late bool _value = widget.initialValue ?? false;
  bool _busy = false;

  @override
  void didUpdateWidget(ConsentSwitch old) {
    super.didUpdateWidget(old);
    final next = widget.initialValue;
    if (next != null && next != old.initialValue) {
      _value = next;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: SwitchListTile(
        key: const ValueKey('shareDetailSwitch'),
        title: const Text('向老师共享错题详情'),
        subtitle: Text(
          widget.allowed ? '关闭时老师只能看到班级汇总统计' : '该班级未开启错题详情查看，仅提供汇总统计',
        ),
        value: _value,
        onChanged: _busy ? null : _toggle,
      ),
    );
  }

  Future<void> _toggle(bool next) async {
    final api = AppScope.repositoryOf(context).org.api;
    setState(() => _busy = true);
    try {
      final member = await api.setClassConsent(
        widget.classId,
        shareMistakeDetail: next,
      );
      if (mounted) {
        setState(() => _value = member.shareMistakeDetail);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }
}

class _TeacherClassPage extends StatelessWidget {
  const _TeacherClassPage({
    required this.schoolClass,
    required this.orgArchived,
  });

  final SchoolClass schoolClass;
  final bool orgArchived;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Row(
            children: [
              Flexible(child: Text(schoolClass.name)),
              if (orgArchived)
                const Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Chip(
                    key: ValueKey('orgArchivedBadge'),
                    label: Text('已归档'),
                  ),
                ),
            ],
          ),
          bottom: const TabBar(
            tabs: [
              Tab(key: ValueKey('tabMembers'), text: '成员'),
              Tab(key: ValueKey('tabInvites'), text: '邀请码'),
              Tab(key: ValueKey('tabStats'), text: '统计'),
              Tab(key: ValueKey('tabAssignments'), text: '作业'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _MembersTab(schoolClass: schoolClass),
            _InvitesTab(schoolClass: schoolClass, archived: orgArchived),
            _StatsTab(schoolClass: schoolClass),
            _AssignmentsTab(schoolClass: schoolClass),
          ],
        ),
      ),
    );
  }
}

class _MembersTab extends StatefulWidget {
  const _MembersTab({required this.schoolClass});

  final SchoolClass schoolClass;

  @override
  State<_MembersTab> createState() => _MembersTabState();
}

class _MembersTabState extends State<_MembersTab> {
  int _revision = 0;

  @override
  Widget build(BuildContext context) {
    final api = AppScope.repositoryOf(context).org.api;
    return AsyncSection<List<ClassMember>>(
      key: ValueKey('members_$_revision'),
      load: () => api.listClassMembers(widget.schoolClass.id),
      builder: (context, members, reload) => ListView(
        children: [
          for (final member in members)
            ListTile(
              key: ValueKey('member_${member.userId}'),
              leading: const Icon(Icons.person_outline),
              title: Text(member.nickname.isEmpty ? '未命名' : member.nickname),
              subtitle: Text(OrgRole.label(member.role)),
              trailing: IconButton(
                key: ValueKey('removeMember_${member.userId}'),
                tooltip: '移出班级',
                icon: const Icon(Icons.person_remove_outlined),
                onPressed: () => _remove(member),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _remove(ClassMember member) async {
    final api = AppScope.repositoryOf(context).org.api;
    final ok = await confirmAction(
      context,
      title: '移出成员',
      message: '确定将 ${member.nickname} 移出班级吗？',
    );
    if (!ok || !mounted) {
      return;
    }
    try {
      await api.removeClassMember(widget.schoolClass.id, member.userId);
      if (mounted) {
        setState(() => _revision++);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, friendlyErrorMessage(error));
      }
    }
  }
}

class _InvitesTab extends StatefulWidget {
  const _InvitesTab({required this.schoolClass, required this.archived});

  final SchoolClass schoolClass;
  final bool archived;

  @override
  State<_InvitesTab> createState() => _InvitesTabState();
}

class _InvitesTabState extends State<_InvitesTab> {
  int _revision = 0;

  @override
  Widget build(BuildContext context) {
    final api = AppScope.repositoryOf(context).org.api;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            key: const ValueKey('createInviteButton'),
            onPressed: widget.archived ? null : _create,
            icon: const Icon(Icons.add_link),
            label: const Text('生成学生邀请码'),
          ),
        ),
        Expanded(
          child: AsyncSection<List<Invite>>(
            key: ValueKey('invites_$_revision'),
            load: () => api.listClassInvites(widget.schoolClass.id),
            builder: (context, invites, reload) => ListView(
              children: [
                if (invites.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: Text('暂无邀请码')),
                  ),
                for (final invite in invites)
                  ListTile(
                    key: ValueKey('invite_${invite.id}'),
                    title: Text(
                      invite.code,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 18,
                      ),
                    ),
                    subtitle: Text(_inviteSubtitle(invite)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          key: ValueKey('copyInvite_${invite.id}'),
                          tooltip: '复制',
                          icon: const Icon(Icons.copy),
                          onPressed: () => _copy(invite.code),
                        ),
                        if (invite.isActive)
                          IconButton(
                            key: ValueKey('revokeInvite_${invite.id}'),
                            tooltip: '撤销',
                            icon: const Icon(Icons.block),
                            onPressed: () => _revoke(invite),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _inviteSubtitle(Invite invite) {
    final status = switch (invite.status) {
      'ACTIVE' => '有效',
      'EXPIRED' => '已过期',
      'REVOKED' => '已撤销',
      'EXHAUSTED' => '已用完',
      final other => other,
    };
    final uses = invite.maxUses > 0
        ? '${invite.useCount}/${invite.maxUses} 次'
        : '已用 ${invite.useCount} 次';
    final expires = invite.expiresAt == null
        ? ''
        : ' · 截止 ${formatDateTime(invite.expiresAt!)}';
    return '$status · $uses$expires';
  }

  Future<void> _copy(String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (mounted) {
      showMessage(context, '邀请码已复制');
    }
  }

  Future<void> _create() async {
    final api = AppScope.repositoryOf(context).org.api;
    try {
      await api.createClassInvite(widget.schoolClass.id, expiresInHours: 168);
      if (mounted) {
        setState(() => _revision++);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, friendlyErrorMessage(error));
      }
    }
  }

  Future<void> _revoke(Invite invite) async {
    final api = AppScope.repositoryOf(context).org.api;
    final ok = await confirmAction(
      context,
      title: '撤销邀请码',
      message: '撤销后该邀请码将无法使用。',
    );
    if (!ok || !mounted) {
      return;
    }
    try {
      await api.revokeInvite(invite.id);
      if (mounted) {
        setState(() => _revision++);
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, friendlyErrorMessage(error));
      }
    }
  }
}

class _StatsTab extends StatefulWidget {
  const _StatsTab({required this.schoolClass});

  final SchoolClass schoolClass;

  @override
  State<_StatsTab> createState() => _StatsTabState();
}

class _StatsTabState extends State<_StatsTab> {
  int _days = 30;

  @override
  Widget build(BuildContext context) {
    final api = AppScope.repositoryOf(context).org.api;
    return AsyncSection<ClassStats>(
      key: ValueKey('stats_$_days'),
      load: () => api.getClassStats(widget.schoolClass.id, days: _days),
      builder: (context, stats, reload) => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 7, label: Text('7天')),
              ButtonSegment(value: 30, label: Text('30天')),
              ButtonSegment(value: 90, label: Text('90天')),
            ],
            selected: {_days},
            onSelectionChanged: (value) => setState(() => _days = value.first),
          ),
          const SizedBox(height: 8),
          if (stats.snapshotAt != null ||
              stats.minTenureDays > 0 ||
              stats.countsRounded)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                [
                  if (stats.snapshotAt != null)
                    '数据截至 ${formatDateTime(stats.snapshotAt!.toLocal())}',
                  if (stats.minTenureDays > 0)
                    '仅统计入班满 ${stats.minTenureDays} 天的成员',
                  if (stats.countsRounded)
                    stats.roundingStep > 0
                        ? '人数为近似值（按 ${stats.roundingStep} 取整）'
                        : '人数为近似值',
                ].join('；'),
                key: const ValueKey('statsPrivacyNote'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (stats.suppressed)
            Card(
              key: const ValueKey('statsSuppressedNotice'),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  stats.minCohort > 0
                      ? '班级参与同学不足 ${stats.minCohort} 人，为保护隐私仅显示总量'
                      : '班级参与同学人数不足，为保护隐私仅显示总量',
                ),
              ),
            ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '学生 ${stats.countsRounded ? '约 ' : ''}${stats.studentCount} 人',
                  ),
                  Text(
                    '错题 ${stats.totalMistakes}（未掌握 ${stats.unmasteredMistakes}，'
                    '新增 ${stats.newMistakes}，已掌握 ${stats.masteredInWindow}）',
                  ),
                  if (!stats.suppressed)
                    Text(
                      '复习完成 ${stats.reviewsDone} 次，参与率 '
                      '${(stats.reviewParticipationRate * 100).toStringAsFixed(0)}%',
                      key: const ValueKey('reviewCompletionText'),
                    ),
                  Text('逾期复习 ${stats.overdueReviews}'),
                  if (stats.aggregateOnly)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        '仅展示汇总数据，不含学生个人错题详情',
                        key: const ValueKey('aggregateOnlyNote'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (!stats.suppressed) ...[
            Text('薄弱知识点', style: Theme.of(context).textTheme.titleSmall),
            if (stats.weakKps.isEmpty) const Text('暂无数据'),
          ],
          for (final kp in stats.weakKps)
            Card(
              key: ValueKey('weakKp_${kp.kpId}'),
              child: ListTile(
                title: Text(kp.kpName.isEmpty ? '知识点 ${kp.kpId}' : kp.kpName),
                subtitle: Text(
                  '${kp.studentsAffected} 人受影响 · ${kp.unmasteredCount} 道未掌握',
                ),
                trailing: TextButton(
                  key: ValueKey('assignFromKp_${kp.kpId}'),
                  onPressed: () => _assign(kp),
                  child: const Text('布置作业'),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _assign(ClassKpWeakness kp) async {
    final created = await showDialog<Assignment>(
      context: context,
      builder: (_) => CreateAssignmentDialog(
        schoolClass: widget.schoolClass,
        initialKpId: kp.kpId,
        initialKpName: kp.kpName,
      ),
    );
    if (created != null && mounted) {
      showMessage(context, '作业已派发');
    }
  }
}

class _AssignmentsTab extends StatefulWidget {
  const _AssignmentsTab({required this.schoolClass});

  final SchoolClass schoolClass;

  @override
  State<_AssignmentsTab> createState() => _AssignmentsTabState();
}

class _AssignmentsTabState extends State<_AssignmentsTab> {
  int _revision = 0;

  @override
  Widget build(BuildContext context) {
    final api = AppScope.repositoryOf(context).org.api;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            key: const ValueKey('createAssignmentButton'),
            onPressed: _create,
            icon: const Icon(Icons.add_task),
            label: const Text('布置作业'),
          ),
        ),
        Expanded(
          child: AsyncSection<List<Assignment>>(
            key: ValueKey('assignments_$_revision'),
            load: () => api.listClassAssignments(widget.schoolClass.id),
            builder: (context, items, reload) => ListView(
              children: [
                if (items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: Text('暂无作业')),
                  ),
                for (final item in items)
                  ListTile(
                    key: ValueKey('assignment_${item.id}'),
                    title: Text(item.title),
                    subtitle: Text(
                      '${item.kpName} · 完成 ${item.progress.finished}/${item.progress.total}'
                      '${item.progress.failed > 0 ? ' · 失败 ${item.progress.failed}' : ''}'
                      '${item.withdrawn ? ' · 已撤回' : ''}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => AssignmentDetailPage(
                            assignmentId: item.id,
                            title: item.title,
                          ),
                        ),
                      );
                      if (mounted) {
                        setState(() => _revision++);
                      }
                    },
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _create() async {
    final created = await showDialog<Assignment>(
      context: context,
      builder: (_) => CreateAssignmentDialog(schoolClass: widget.schoolClass),
    );
    if (created != null && mounted) {
      setState(() => _revision++);
    }
  }
}
