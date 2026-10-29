import 'package:flutter/material.dart';

const int maxReminderOffsets = 3;
const int minReminderHours = 1;
const int maxReminderHours = 168;
const List<int> reminderPresetHours = [1, 6, 12, 24, 48, 72];

String reminderOffsetLabel(int hours) {
  if (hours % 24 == 0) {
    return '截止前 ${hours ~/ 24} 天';
  }
  return '截止前 $hours 小时';
}

/// Chips editor for `reminder_offsets_hours` (1..168 each, at most 3).
/// Disabled while the assignment has no due date.
class ReminderOffsetsEditor extends StatefulWidget {
  const ReminderOffsetsEditor({
    super.key,
    required this.value,
    required this.onChanged,
    required this.enabled,
  });

  final List<int> value;
  final ValueChanged<List<int>> onChanged;
  final bool enabled;

  @override
  State<ReminderOffsetsEditor> createState() => _ReminderOffsetsEditorState();
}

class _ReminderOffsetsEditorState extends State<ReminderOffsetsEditor> {
  final _custom = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  bool get _full => widget.value.length >= maxReminderOffsets;

  void _add(int hours) {
    if (widget.value.contains(hours) || _full) {
      return;
    }
    final next = [...widget.value, hours]..sort();
    widget.onChanged(next);
  }

  void _addCustom() {
    final hours = int.tryParse(_custom.text.trim());
    if (hours == null || hours < minReminderHours || hours > maxReminderHours) {
      setState(() => _error = '请输入 $minReminderHours–$maxReminderHours 的整数小时');
      return;
    }
    if (_full) {
      setState(() => _error = '最多设置 $maxReminderOffsets 个提醒');
      return;
    }
    setState(() => _error = null);
    _custom.clear();
    _add(hours);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('截止前提醒', style: Theme.of(context).textTheme.labelLarge),
        if (!enabled)
          const Text('设置截止时间后才能设置提醒', key: ValueKey('reminderDisabledHint'))
        else if (widget.value.isEmpty)
          const Text('不提醒', key: ValueKey('reminderNoneHint')),
        Wrap(
          spacing: 8,
          children: [
            for (final hours in widget.value)
              InputChip(
                key: ValueKey('reminderChip_$hours'),
                label: Text(reminderOffsetLabel(hours)),
                onDeleted: enabled
                    ? () => widget.onChanged(
                        widget.value.where((h) => h != hours).toList(),
                      )
                    : null,
              ),
          ],
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final hours in reminderPresetHours)
              if (!widget.value.contains(hours))
                ActionChip(
                  key: ValueKey('reminderPreset_$hours'),
                  label: Text(reminderOffsetLabel(hours)),
                  onPressed: enabled && !_full ? () => _add(hours) : null,
                ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('reminderCustomField'),
                controller: _custom,
                enabled: enabled,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: '自定义（小时）',
                  errorText: _error,
                  isDense: true,
                ),
              ),
            ),
            TextButton(
              key: const ValueKey('reminderCustomAdd'),
              onPressed: enabled ? _addCustom : null,
              child: const Text('添加'),
            ),
          ],
        ),
      ],
    );
  }
}
