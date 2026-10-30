import 'package:uuid/uuid.dart';
import 'learning_store.dart';
import '../../data/api/api_models.dart';

/// Memory only, revision-bound, 100 pending maximum, 24-hour expiry.
class MaterialEvents {
  MaterialEvents(this.send, this.sameAccount, this.deviceId);
  final LearningSend send;
  final Future<bool> Function() sameAccount;
  final String deviceId;
  final List<Map<String, dynamic>> _pending = [];
  int? _revision;
  bool _sending = false;
  int _generation = 0;
  void clear() {
    _generation++;
    _pending.clear();
    _revision = null;
  }

  void observe(Map<String, dynamic>? preferences) {
    final revision =
        preferences?['enabled'] == true &&
            preferences?['semantic_events_enabled'] == true &&
            preferences?['events_policy_version'] == 'material-open-v1'
        ? preferences!['revision'] as int?
        : null;
    if (_revision != revision) {
      clear();
      _revision = revision;
    }
  }

  Future<void> opened(String materialId) async {
    final generation = _generation;
    if (!await sameAccount()) {
      clear();
      return;
    }
    if (generation != _generation) return;
    Map<String, dynamic> preferences;
    try {
      preferences = await send(
        '/learning/analytics/preferences',
        method: 'GET',
      );
    } catch (_) {
      return;
    }
    if (!await sameAccount() || generation != _generation) {
      clear();
      return;
    }
    observe(preferences);
    if (_revision == null) return;
    final cutoff = DateTime.now().toUtc().subtract(const Duration(hours: 24));
    _pending.removeWhere(
      (event) =>
          DateTime.parse(event['occurred_at'] as String).isBefore(cutoff),
    );
    if (_pending.length >= 100) _pending.removeAt(0);
    _pending.add({
      'id': const Uuid().v4(),
      'kind': 'material.opened',
      'source_id': materialId,
      'occurred_at': DateTime.now().toUtc().toIso8601String(),
    });
    await flush();
  }

  Future<void> flush() async {
    final cutoff = DateTime.now().toUtc().subtract(const Duration(hours: 24));
    _pending.removeWhere(
      (event) =>
          DateTime.parse(event['occurred_at'] as String).isBefore(cutoff),
    );
    if (_sending || _revision == null || _pending.isEmpty) return;
    _sending = true;
    final generation = _generation, revision = _revision;
    final batch = _pending.take(20).toList();
    try {
      if (!await sameAccount()) {
        clear();
        return;
      }
      final result = await send(
        '/learning/analytics/events',
        method: 'POST',
        body: {
          'device_id': deviceId,
          'consent_revision': revision,
          'events': batch,
        },
      );
      if (!await sameAccount() || generation != _generation) {
        clear();
        return;
      }
      if (result['consent_revision'] != revision) {
        clear();
        return;
      }
      final ids = batch.map((event) => event['id']).toSet();
      _pending.removeWhere((event) => ids.contains(event['id']));
    } catch (error) {
      if (error is ApiHttpException &&
          error.statusCode >= 400 &&
          error.statusCode < 500 &&
          error.statusCode != 429) {
        clear();
      }
      if (!await sameAccount()) clear();
    } finally {
      _sending = false;
    }
  }
}
