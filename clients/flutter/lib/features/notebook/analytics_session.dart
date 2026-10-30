import 'package:uuid/uuid.dart';
import 'learning_store.dart';
import 'material_events.dart';

/// Online-only, owner-scoped, memory-only derived data. Never uses the outbox.
class AnalyticsSession {
  AnalyticsSession(this.send, this.sameAccount, {this.materialEvents});
  final MaterialEvents? materialEvents;
  final LearningSend send;
  final Future<bool> Function() sameAccount;
  Map<String, dynamic>? preferences, subscription, result, report;
  Map<String, dynamic>? eventHistory;
  List<Map<String, dynamic>> reports = [];
  String? cursor;
  final Map<String, Map<String, dynamic>> _feedback = {};
  int _generation = 0;
  bool get enabled => preferences?['enabled'] == true;
  void clearDerived() {
    result = report = subscription = null;
    eventHistory = null;
    reports = [];
    cursor = null;
    _feedback.clear();
  }

  void invalidate() {
    materialEvents?.clear();
    _generation++;
    preferences = null;
    clearDerived();
  }

  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    final generation = _generation;
    if (!await sameAccount()) {
      invalidate();
      throw StateError('账号或环境已改变，请关闭并重新打开');
    }
    final value = await send(path, method: method, body: body);
    if (!await sameAccount() || generation != _generation) {
      invalidate();
      throw StateError('账号或环境已改变，请关闭并重新打开');
    }
    return value;
  }

  Future<bool> validateScope() async {
    if (await sameAccount()) return true;
    invalidate();
    return false;
  }

  Future<void> readPreferences() async {
    try {
      preferences = await request('/learning/analytics/preferences');
      materialEvents?.observe(preferences);
      if (!enabled) clearDerived();
    } catch (_) {
      invalidate();
      rethrow;
    }
  }

  Future<void> setEnabled(bool value, {String? eventsPolicy}) async {
    if (!value || eventsPolicy == '') materialEvents?.clear();
    final revision = preferences?['revision'];
    if (revision == null) throw StateError('先在线读取当前设置');
    try {
      preferences = await request(
        '/learning/analytics/preferences',
        method: 'PUT',
        body: {
          'enabled': value,
          'expected_revision': revision,
          if (eventsPolicy != null) 'events_policy_version': eventsPolicy,
        },
      );
      materialEvents?.observe(preferences);
      if (!enabled) clearDerived();
    } catch (_) {
      invalidate();
      rethrow;
    }
  }

  Future<void> analyze(int days) async {
    if (!enabled) throw StateError('分析默认关闭，请本人明确开启');
    result = null;
    final value = await request('/learning/analytics?days=$days');
    if (value['enabled'] != true) {
      invalidate();
    } else {
      result = value;
    }
  }

  Future<void> readSubscription() async {
    subscription = await request('/learning/reports/subscription');
  }

  Future<void> subscribe(bool weekly, bool monthly, String zone) async {
    if (!enabled || subscription == null) throw StateError('先读取在线订阅设置');
    final revision = subscription!['revision'];
    try {
      subscription = await request(
        '/learning/reports/subscription',
        method: 'PUT',
        body: {
          'weekly': weekly,
          'monthly': monthly,
          'time_zone': zone,
          'expected_revision': revision,
        },
      );
    } catch (_) {
      subscription = null;
      rethrow;
    }
  }

  Future<void> listReports({bool next = false}) async {
    final after = next ? cursor : null;
    if (next && after == null) return;
    if (!next) reports = [];
    report = null;
    final value = await request(
      '/learning/reports?limit=20'
      '${after == null ? '' : '&cursor=${Uri.encodeQueryComponent(after)}'}',
    );
    reports = [...reports, ...analyticsRows(value, 'items')];
    cursor = value['next_cursor'] as String?;
  }

  Future<void> readReport(String id) async {
    report = null;
    report = await request('/learning/reports/${Uri.encodeComponent(id)}');
  }

  Future<void> feedback(
    String recommendation,
    String response, [
    String note = '',
  ]) async {
    if (!enabled) throw StateError('分析未开启');
    if (note.length > 500) throw const FormatException('说明最多500字');
    final key = '$recommendation:$response:$note';
    final body = _feedback.putIfAbsent(
      key,
      () => {
        'id': const Uuid().v4(),
        'recommendation_id': recommendation,
        'response': response,
        if (note.isNotEmpty) 'note': note,
      },
    );
    await request(
      '/learning/analytics/recommendations/feedback',
      method: 'POST',
      body: body,
    );
    result = report = null;
  }

  Future<void> deleteData() async {
    materialEvents?.clear();
    await request('/learning/analytics/data', method: 'DELETE', body: {});
    invalidate();
  }

  Future<void> listEvents({bool next = false}) async {
    final cursor = next ? (eventHistory?['next_cursor']) : null;
    if (next && cursor == null) return;
    final value = await request(
      '/learning/analytics/events?limit=50${cursor == null ? '' : '&cursor=${Uri.encodeQueryComponent('$cursor')}'}',
    );
    eventHistory = {
      'items': [
        if (next) ...analyticsRows(eventHistory, 'items'),
        ...analyticsRows(value, 'items'),
      ],
      if (value['next_cursor'] != null) 'next_cursor': value['next_cursor'],
    };
  }
}

List<Map<String, dynamic>> analyticsRows(
  Map<String, dynamic>? value,
  String key,
) => (value?[key] as List? ?? [])
    .whereType<Map>()
    .map((e) => Map<String, dynamic>.from(e))
    .toList();

/// Only known application destinations, never server-supplied arbitrary URLs.
String analyticsSourcePath(String kind, String? id) {
  if (kind == 'daily') return '/learning/daily';
  if (id == null || id.isEmpty) throw StateError('证据缺少来源 ID');
  final safe = Uri.encodeComponent(id);
  return switch (kind) {
    'mistake' => '/mistakes/$safe',
    'work' => '/learning/works/$safe',
    'check' => '/learning/checks/$safe',
    'remediation' => '/mistakes/$safe/remediation',
    _ => throw StateError('未知来源，不能自动导航'),
  };
}
