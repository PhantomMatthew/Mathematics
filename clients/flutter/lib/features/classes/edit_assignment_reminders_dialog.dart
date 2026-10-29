import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/features/classes/async_section.dart';
import 'package:math_mistakes/features/classes/due_picker.dart';
import 'package:math_mistakes/features/classes/reminder_offsets_editor.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

/// Teacher dialog: PATCH due_at / reminder_offsets_hours. Pops true on success.
class EditAssignmentRemindersDialog extends StatefulWidget {
  const EditAssignmentRemindersDialog({super.key, required this.assignment});

  final Assignment assignment;

  @override
  State<EditAssignmentRemindersDialog> createState() =>
      _EditAssignmentRemindersDialogState();
}

class _EditAssignmentRemindersDialogState
    extends State<EditAssignmentRemindersDialog> {
  late DateTime? _dueAt = widget.assignment.dueAt?.toLocal();
  late List<int> _offsets = List.of(widget.assignment.reminderOffsetsHours);
  bool _saving = false;
  String? _error;

  Future<void> _pickDue() async {
    final picked = await pickDueDateTime(context, initial: _dueAt);
    if (picked != null && mounted) {
      setState(() => _dueAt = picked);
    }
  }

  Future<void> _save() async {
    final due = _dueAt;
    final changedDue = due != widget.assignment.dueAt?.toLocal();
    if (due != null && changedDue && !due.isAfter(DateTime.now())) {
      setState(() => _error = '截止时间须晚于当前时间');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await AppScope.repositoryOf(context).org.api.updateAssignment(
        widget.assignment.id,
        setDueAt: changedDue,
        dueAt: due,
        reminderOffsetsHours: due == null ? const <int>[] : _offsets,
      );
      if (mounted) {
        Navigator.pop(context, true);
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

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑截止与提醒'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _dueAt == null
                        ? '截止时间：不限'
                        : '截止：${formatDateTime(_dueAt!)}',
                    key: const ValueKey('editDueText'),
                  ),
                ),
                TextButton(
                  key: const ValueKey('editDueButton'),
                  onPressed: _pickDue,
                  child: const Text('选择'),
                ),
                if (_dueAt != null)
                  TextButton(
                    key: const ValueKey('editDueClear'),
                    onPressed: () => setState(() {
                      _dueAt = null;
                      _offsets = const [];
                    }),
                    child: const Text('清除'),
                  ),
              ],
            ),
            ReminderOffsetsEditor(
              value: _offsets,
              enabled: _dueAt != null,
              onChanged: (value) => setState(() => _offsets = value),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  key: const ValueKey('editReminderError'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('editReminderSave'),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '保存中…' : '保存'),
        ),
      ],
    );
  }
}
