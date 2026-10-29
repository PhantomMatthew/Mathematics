import 'package:flutter/material.dart';

/// Absolute due-time picker: date, then time. Returns null when cancelled.
/// A past moment is rejected so the result is always later than [now].
Future<DateTime?> pickDueDateTime(
  BuildContext context, {
  DateTime? initial,
  DateTime? now,
}) async {
  final current = now ?? DateTime.now();
  final seed = initial != null && initial.isAfter(current)
      ? initial
      : current.add(const Duration(days: 7));
  final date = await showDatePicker(
    context: context,
    initialDate: seed,
    firstDate: DateTime(current.year, current.month, current.day),
    lastDate: current.add(const Duration(days: 365)),
  );
  if (date == null || !context.mounted) {
    return null;
  }
  final time = await showTimePicker(
    context: context,
    initialTime: TimeOfDay(hour: seed.hour, minute: seed.minute),
    helpText: '选择截止时间',
  );
  if (time == null) {
    return null;
  }
  final picked = DateTime(
    date.year,
    date.month,
    date.day,
    time.hour,
    time.minute,
  );
  if (!picked.isAfter(current)) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('截止时间必须晚于当前时间')));
    }
    return null;
  }
  return picked;
}
