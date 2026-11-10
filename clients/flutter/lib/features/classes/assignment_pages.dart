import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/data/repository/competition_repository.dart';
import 'package:math_mistakes/features/competition/assignment_answer_review_page.dart';
import 'package:math_mistakes/features/classes/async_section.dart';
import 'package:math_mistakes/features/classes/due_picker.dart';
import 'package:math_mistakes/features/classes/edit_assignment_reminders_dialog.dart';
import 'package:math_mistakes/features/classes/reminder_offsets_editor.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

/// Teacher dialog: assign a KP practice set to the class. Pops the Assignment.
class CreateAssignmentDialog extends StatefulWidget {
  const CreateAssignmentDialog({
    super.key,
    required this.schoolClass,
    this.initialKpId,
    this.initialKpName = '',
  });

  final SchoolClass schoolClass;
  final int? initialKpId;
  final String initialKpName;

  @override
  State<CreateAssignmentDialog> createState() => _CreateAssignmentDialogState();
}

class _CreateAssignmentDialogState extends State<CreateAssignmentDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.initialKpName.isEmpty ? '' : '${widget.initialKpName}练习',
  );
  final _timeLimit = TextEditingController();
  List<KnowledgePoint> _points = const [];
  int? _kpId;
  int _perMistake = 2;
  DateTime? _dueAt;
  List<int> _offsets = const [24];
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _kpId = widget.initialKpId;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loading) {
      _loadPoints();
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _timeLimit.dispose();
    super.dispose();
  }

  Future<void> _loadPoints() async {
    try {
      final catalog = await AppScope.repositoryOf(context).fetchCatalog();
      final subjectId = widget.schoolClass.subjectId;
      final points = catalog
          .selectableKnowledgePointsWith([?widget.initialKpId])
          .where((point) => subjectId == 0 || point.subjectId == subjectId)
          .where((point) => (point.level ?? 3) >= 3 || point.id == _kpId)
          .toList(growable: false);
      if (mounted) {
        setState(() {
          _points = points;
          if (!points.any((point) => point.id == _kpId) && _kpId != null) {
            _points = [
              ...points,
              KnowledgePoint(id: _kpId!, name: widget.initialKpName),
            ];
          }
        });
      }
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('布置作业'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('assignmentTitleField'),
              controller: _title,
              decoration: const InputDecoration(labelText: '作业标题'),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<int>(
              key: const ValueKey('assignmentKpField'),
              isExpanded: true,
              initialValue: _points.any((point) => point.id == _kpId)
                  ? _kpId
                  : null,
              decoration: InputDecoration(
                labelText: '知识点',
                helperText: _loading ? '加载中…' : null,
              ),
              items: [
                for (final point in _points)
                  DropdownMenuItem(
                    value: point.id,
                    child: Text(point.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (value) => setState(() => _kpId = value),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<int>(
              key: const ValueKey('assignmentPerMistakeField'),
              initialValue: _perMistake,
              decoration: const InputDecoration(labelText: '每道错题出几道变式'),
              items: [
                for (var i = 1; i <= 5; i++)
                  DropdownMenuItem(value: i, child: Text('$i')),
              ],
              onChanged: (value) => setState(() => _perMistake = value ?? 2),
            ),
            TextField(
              key: const ValueKey('assignmentTimeLimitField'),
              controller: _timeLimit,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '限时（分钟，留空不限）'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _dueAt == null
                        ? '截止时间：不限'
                        : '截止：${formatDateTime(_dueAt!)}',
                  ),
                ),
                TextButton(
                  key: const ValueKey('assignmentDueButton'),
                  onPressed: _pickDue,
                  child: const Text('选择'),
                ),
                if (_dueAt != null)
                  TextButton(
                    key: const ValueKey('assignmentDueClear'),
                    onPressed: () => setState(() => _dueAt = null),
                    child: const Text('不限'),
                  ),
              ],
            ),
            ReminderOffsetsEditor(
              value: _offsets,
              enabled: _dueAt != null,
              onChanged: (value) => setState(() => _offsets = value),
            ),
            if (_error != null)
              Text(
                _error!,
                key: const ValueKey('assignmentError'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('assignmentSubmitButton'),
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? '派发中…' : '派发'),
        ),
      ],
    );
  }

  Future<void> _pickDue() async {
    final picked = await pickDueDateTime(context, initial: _dueAt);
    if (picked != null && mounted) {
      setState(() => _dueAt = picked);
    }
  }

  Future<void> _submit() async {
    final title = _title.text.trim();
    final kpId = _kpId;
    if (title.isEmpty || kpId == null) {
      setState(() => _error = '请填写标题并选择知识点');
      return;
    }
    final minutes = int.tryParse(_timeLimit.text.trim());
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final assignment = await AppScope.repositoryOf(context).org.api
          .createAssignment(
            widget.schoolClass.id,
            title: title,
            kpId: kpId,
            perMistake: _perMistake,
            timeLimitS: minutes == null || minutes <= 0 ? null : minutes * 60,
            dueAt: _dueAt,
            reminderOffsetsHours: _dueAt == null ? null : _offsets,
          );
      if (mounted) {
        Navigator.pop(context, assignment);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = friendlyErrorMessage(error);
          _saving = false;
        });
      }
    }
  }
}

class AssignmentDetailPage extends StatelessWidget {
  const AssignmentDetailPage({
    super.key,
    required this.assignmentId,
    this.title = '',
  });

  final String assignmentId;
  final String title;

  @override
  Widget build(BuildContext context) {
    final api = AppScope.repositoryOf(context).org.api;
    return Scaffold(
      appBar: AppBar(title: Text(title.isEmpty ? '作业详情' : title)),
      body: AsyncSection<Assignment>(
        load: () => api.getAssignment(assignmentId),
        builder: (context, assignment, reload) =>
            _AssignmentBody(assignment: assignment, onReload: reload),
      ),
    );
  }
}

class _AssignmentBody extends StatefulWidget {
  const _AssignmentBody({required this.assignment, required this.onReload});

  final Assignment assignment;
  final Future<void> Function() onReload;

  @override
  State<_AssignmentBody> createState() => _AssignmentBodyState();
}

class _AssignmentBodyState extends State<_AssignmentBody> {
  bool _redispatching = false;

  @override
  Widget build(BuildContext context) {
    final assignment = widget.assignment;
    final progress = assignment.progress;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  assignment.title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (assignment.kpName.isNotEmpty)
                  Text('知识点：${assignment.kpName}'),
                if (assignment.dueAt != null)
                  Text('截止：${formatDateTime(assignment.dueAt!)}'),
                if (assignment.dueAt != null)
                  Text(
                    assignment.reminderOffsetsHours.isEmpty
                        ? '提醒：不提醒'
                        : '提醒：${assignment.reminderOffsetsHours.map(reminderOffsetLabel).join('、')}',
                    key: const ValueKey('assignmentReminderText'),
                  ),
                if (assignment.withdrawn)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Chip(
                      key: const ValueKey('assignmentWithdrawnChip'),
                      label: const Text('已撤回'),
                    ),
                  ),
                const SizedBox(height: 8),
                Text(
                  '共 ${progress.total} 人 · 已派发 ${progress.assigned} · '
                  '失败 ${progress.failed} · 进行中 ${progress.inProgress} · '
                  '已完成 ${progress.finished}'
                  '${progress.scored > 0 ? ' · 均分 ${progress.avgScore.toStringAsFixed(1)}' : ''}',
                  key: const ValueKey('assignmentProgressText'),
                ),
              ],
            ),
          ),
        ),
        if (!assignment.withdrawn)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('editReminderButton'),
                onPressed: _redispatching ? null : _editDueAndReminders,
                icon: const Icon(Icons.alarm),
                label: const Text('编辑截止与提醒'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('nudgeButton'),
                onPressed: _redispatching ? null : _nudge,
                icon: const Icon(Icons.campaign_outlined),
                label: const Text('一键催交'),
              ),
            ],
          ),
        if (!assignment.withdrawn)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: OutlinedButton.icon(
              key: const ValueKey('withdrawButton'),
              onPressed: _redispatching ? null : _withdraw,
              icon: const Icon(Icons.undo),
              label: const Text('撤回作业'),
            ),
          ),
        if (progress.failed > 0 && !assignment.withdrawn)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: FilledButton.icon(
              key: const ValueKey('redispatchButton'),
              onPressed: _redispatching ? null : _redispatch,
              icon: const Icon(Icons.refresh),
              label: Text(_redispatching ? '派发中…' : '重新派发失败的学生'),
            ),
          ),
        for (var i = 0; i < assignment.students.length; i++)
          _studentTile(assignment.students[i], i),
      ],
    );
  }

  Widget _studentTile(AssignmentStudent student, int index) {
    final name = student.nickname.isEmpty
        ? (student.userId.isEmpty ? '已退班学生' : '学生')
        : student.nickname;
    String status;
    if (student.failed) {
      status =
          backendErrorMessage(student.failCode) ??
          '派发失败${student.failCode.isEmpty ? '' : '（${student.failCode}）'}';
    } else if (student.finished) {
      status = student.hasScore
          ? '已完成 · ${student.score.toStringAsFixed(0)} 分'
          : '已完成';
    } else {
      status = switch (student.practiceStatus) {
        'IN_PROGRESS' => '进行中',
        'GENERATING' => '练习生成中',
        'READY' => '待开始',
        _ => '已派发',
      };
    }
    return Card(
      key: ValueKey('assignmentStudent_$index'),
      child: ListTile(
        leading: Icon(
          student.failed ? Icons.error_outline : Icons.person_outline,
          color: student.failed ? Theme.of(context).colorScheme.error : null,
        ),
        title: Text(name),
        subtitle: Text('$status${student.answerShared ? ' · 已授权查看作答' : ''}'),
        trailing:
            widget.assignment.answerReviewEnabled &&
                student.answerShared &&
                student.userId.isNotEmpty
            ? const Icon(Icons.rate_review_outlined)
            : null,
        onTap:
            widget.assignment.answerReviewEnabled &&
                student.answerShared &&
                student.userId.isNotEmpty
            ? () => _openAnswers(student, name)
            : null,
      ),
    );
  }

  Future<void> _openAnswers(AssignmentStudent student, String name) async {
    final app = AppScope.repositoryOf(context);
    final repository = CompetitionRepository(
      app.notebookRequest,
      () => app.notebookScope,
    );
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AssignmentAnswerReviewPage(
          repository: repository,
          assignmentId: widget.assignment.id,
          studentId: student.userId,
          studentName: name,
        ),
      ),
    );
    await widget.onReload();
  }

  Future<void> _withdraw() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('撤回作业'),
        content: const Text('撤回后将不再向学生发送提醒，也无法重新派发。确定撤回吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('confirmWithdrawButton'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('撤回'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _redispatching = true);
    try {
      await AppScope.repositoryOf(
        context,
      ).org.api.withdrawAssignment(widget.assignment.id);
      await widget.onReload();
    } catch (error) {
      if (mounted) {
        showMessage(context, friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _redispatching = false);
      }
    }
  }

  Future<void> _editDueAndReminders() async {
    final updated = await showDialog<bool>(
      context: context,
      builder: (context) =>
          EditAssignmentRemindersDialog(assignment: widget.assignment),
    );
    if (updated == true && mounted) {
      await widget.onReload();
    }
  }

  Future<void> _nudge() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('一键催交'),
        content: const Text('将向尚未完成的学生推送催交提醒。同一作业 6 小时内只能催交一次，确定吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('confirmNudgeButton'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('催交'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _redispatching = true);
    try {
      final notified = await AppScope.repositoryOf(
        context,
      ).org.api.nudgeAssignment(widget.assignment.id);
      if (mounted) {
        showMessage(context, notified <= 0 ? '没有未完成的学生' : '已提醒 $notified 位学生');
      }
    } catch (error) {
      if (mounted) {
        showMessage(context, friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _redispatching = false);
      }
    }
  }

  Future<void> _redispatch() async {
    setState(() => _redispatching = true);
    try {
      await AppScope.repositoryOf(
        context,
      ).org.api.redispatchAssignment(widget.assignment.id);
      await widget.onReload();
    } catch (error) {
      if (mounted) {
        showMessage(context, friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _redispatching = false);
      }
    }
  }
}
