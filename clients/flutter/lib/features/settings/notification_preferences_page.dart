import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/notification_preferences.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

/// Best-effort IANA name of the device timezone; the user can edit it.
String deviceIanaTimeZone([DateTime? now]) {
  final tz = Platform.environment['TZ'];
  if (tz != null && tz.contains('/')) {
    return tz.startsWith(':') ? tz.substring(1) : tz;
  }
  final current = now ?? DateTime.now();
  if (current.timeZoneName.contains('/')) {
    return current.timeZoneName;
  }
  return switch (current.timeZoneOffset.inMinutes) {
    480 => 'Asia/Shanghai',
    540 => 'Asia/Tokyo',
    _ => 'UTC',
  };
}

String _formatTime(TimeOfDay time) =>
    '${time.hour.toString().padLeft(2, '0')}:'
    '${time.minute.toString().padLeft(2, '0')}';

TimeOfDay _parseTime(String value) {
  final parts = value.split(':');
  return TimeOfDay(
    hour: int.tryParse(parts.first) ?? 0,
    minute: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0,
  );
}

class NotificationPreferencesPage extends StatefulWidget {
  const NotificationPreferencesPage({super.key, this.timeZoneProvider});

  /// Overrides device timezone detection (tests).
  final String Function()? timeZoneProvider;

  @override
  State<NotificationPreferencesPage> createState() =>
      _NotificationPreferencesPageState();
}

class _NotificationPreferencesPageState
    extends State<NotificationPreferencesPage> {
  final _timezone = TextEditingController();
  NotificationPreferences _prefs = const NotificationPreferences();
  bool _loading = true;
  bool _saving = false;
  bool _started = false;
  bool _quietOn = false;
  String _start = '22:00';
  String _end = '07:00';
  Object? _loadError;
  String? _saveError;

  String get _defaultZone =>
      widget.timeZoneProvider?.call() ?? deviceIanaTimeZone();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  @override
  void dispose() {
    _timezone.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final prefs = await AppScope.repositoryOf(
        context,
      ).org.api.getNotificationPreferences();
      if (!mounted) return;
      setState(() {
        _prefs = prefs;
        final quiet = prefs.quietHours;
        _quietOn = quiet != null;
        _start = quiet?.start ?? '22:00';
        _end = quiet?.end ?? '07:00';
        _timezone.text = quiet?.timezone ?? _defaultZone;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loadError = error;
          _loading = false;
        });
      }
    }
  }

  String? get _validationError {
    if (!_quietOn) return null;
    if (_start == _end) return '免打扰的开始和结束时间不能相同';
    if (_timezone.text.trim().isEmpty) return '请填写时区';
    return null;
  }

  Future<void> _pick(bool isStart) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _parseTime(isStart ? _start : _end),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked != null && mounted) {
      setState(
        () =>
            isStart ? _start = _formatTime(picked) : _end = _formatTime(picked),
      );
    }
  }

  Future<void> _save() async {
    final invalid = _validationError;
    if (invalid != null) {
      setState(() => _saveError = invalid);
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    final request = NotificationPreferences(
      review: _prefs.review,
      assignment: _prefs.assignment,
      system: _prefs.system,
      quietHours: _quietOn
          ? QuietHours(
              start: _start,
              end: _end,
              timezone: _timezone.text.trim(),
            )
          : null,
    );
    try {
      final saved = await AppScope.repositoryOf(
        context,
      ).org.api.putNotificationPreferences(request);
      if (!mounted) return;
      setState(() => _prefs = saved);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('通知设置已保存')));
    } catch (error) {
      if (mounted) {
        setState(() => _saveError = friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('通知设置')),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_loadError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('加载失败：${friendlyErrorMessage(_loadError!)}'),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const ValueKey('prefsRetryButton'),
              onPressed: _load,
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final crosses = _end.compareTo(_start) < 0;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          child: Column(
            children: [
              SwitchListTile(
                key: const ValueKey('prefReviewSwitch'),
                title: const Text('复习提醒'),
                subtitle: const Text('到期复习的提醒'),
                value: _prefs.review,
                onChanged: (value) =>
                    setState(() => _prefs = _prefs.copyWith(review: value)),
              ),
              SwitchListTile(
                key: const ValueKey('prefAssignmentSwitch'),
                title: const Text('作业通知'),
                subtitle: const Text('新作业、临近截止、催交与汇总'),
                value: _prefs.assignment,
                onChanged: (value) =>
                    setState(() => _prefs = _prefs.copyWith(assignment: value)),
              ),
              SwitchListTile(
                key: const ValueKey('prefSystemSwitch'),
                title: const Text('系统通知'),
                subtitle: const Text('账号与服务相关通知'),
                value: _prefs.system,
                onChanged: (value) =>
                    setState(() => _prefs = _prefs.copyWith(system: value)),
              ),
            ],
          ),
        ),
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                key: const ValueKey('quietHoursSwitch'),
                title: const Text('免打扰'),
                subtitle: const Text('免打扰期间：系统通知会被丢弃；复习提醒和作业通知会延后到免打扰结束后发送'),
                value: _quietOn,
                onChanged: (value) => setState(() {
                  _quietOn = value;
                  if (value && _timezone.text.trim().isEmpty) {
                    _timezone.text = _defaultZone;
                  }
                }),
              ),
              if (_quietOn)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              label: '免打扰开始时间 $_start，点按修改',
                              excludeSemantics: true,
                              child: OutlinedButton(
                                key: const ValueKey('quietStartButton'),
                                onPressed: () => _pick(true),
                                child: Text('开始 $_start'),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Semantics(
                              label: '免打扰结束时间 $_end，点按修改',
                              excludeSemantics: true,
                              child: OutlinedButton(
                                key: const ValueKey('quietEndButton'),
                                onPressed: () => _pick(false),
                                child: Text('结束 $_end'),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (crosses)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            '跨午夜：每天 $_start 至次日 $_end',
                            key: const ValueKey('quietCrossMidnightHint'),
                          ),
                        ),
                      const SizedBox(height: 8),
                      TextField(
                        key: const ValueKey('quietTimezoneField'),
                        controller: _timezone,
                        decoration: const InputDecoration(
                          labelText: '时区（IANA）',
                          helperText: '默认取设备时区，例如 Asia/Shanghai',
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (_saveError != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              _saveError!,
              key: const ValueKey('prefsError'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        FilledButton(
          key: const ValueKey('prefsSaveButton'),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '保存中…' : '保存'),
        ),
      ],
    );
  }
}
