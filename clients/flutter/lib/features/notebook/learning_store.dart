import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

typedef LearningSend =
    Future<Map<String, dynamic>> Function(
      String path, {
      required String method,
      Map<String, dynamic>? body,
    });

/// Separate REST outbox, not the sync protocol. Only immutable JSON is stored.
class LearningStore {
  LearningStore(this.file, this.scope);
  final File file;
  final String scope;
  Map<String, dynamic> _state = {
    'drafts': <String, dynamic>{},
    'pending': <dynamic>[],
    'tutor_route_id': '',
  };
  Future<void> _writes = Future.value();
  bool _sending = false;
  Map<String, dynamic> get drafts =>
      Map<String, dynamic>.from(_state['drafts'] as Map);
  List<Map<String, dynamic>> get pending => (_state['pending'] as List)
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();
  String get tutorRouteID => _state['tutor_route_id'] as String? ?? '';

  Future<void> saveTutorRouteID(String routeID) async {
    _state['tutor_route_id'] = routeID;
    await _persist();
  }

  static Future<LearningStore> open(
    String scope, {
    Directory? directory,
  }) async {
    final root = directory ?? await getApplicationSupportDirectory();
    final name = base64Url.encode(utf8.encode(scope));
    final store = LearningStore(
      File('${root.path}/learning-$name.json'),
      scope,
    );
    if (await store.file.exists()) {
      store._state = Map<String, dynamic>.from(
        jsonDecode(await store.file.readAsString()) as Map,
      );
    }
    for (final item in store._state['pending'] as List) {
      if (item['state'] == 'sending') item['state'] = 'queued';
    }
    await store._persist();
    return store;
  }

  Future<void> _persist() {
    final bytes = jsonEncode(_state);
    _writes = _writes.catchError((Object _) {}).then((_) async {
      await file.parent.create(recursive: true);
      final next = File('${file.path}.next');
      await next.writeAsString(bytes, flush: true);
      await next.rename(file.path);
    });
    return _writes;
  }

  Future<void> saveDraft(String key, Map<String, dynamic> fields) async {
    (_state['drafts'] as Map)[key] = {
      'revision': const Uuid().v4(),
      'fields': jsonDecode(jsonEncode(fields)),
    };
    await _persist();
  }

  Future<void> discardDraft(String key) async {
    (_state['drafts'] as Map).remove(key);
    await _persist();
  }

  Future<String> enqueue(
    String key,
    String path,
    String method,
    Map<String, dynamic> body,
  ) async {
    final frozen = jsonDecode(jsonEncode(body));
    final entries = _state['pending'] as List;
    for (final item in entries) {
      if (item['path'] == path &&
          item['method'] == method &&
          jsonEncode(item['body']) == jsonEncode(frozen)) {
        return item['id'] as String;
      }
    }
    final id = const Uuid().v4();
    entries.add({
      'id': id,
      'key': key,
      'revision': (_state['drafts'] as Map)[key]?['revision'],
      'path': path,
      'method': method,
      'body': frozen,
      'state': 'queued',
    });
    await _persist();
    return id;
  }

  Future<void> discard(String id) async {
    (_state['pending'] as List).removeWhere((dynamic e) => e['id'] == id);
    await _persist();
  }

  Future<void> retry(String id) async {
    for (final item in _state['pending'] as List) {
      if (item['id'] == id && item['state'] != 'conflict') {
        item['state'] = 'queued';
        item['attempts'] = 0;
      }
    }
    await _persist();
  }

  Future<void> prepareAutomaticRetry() async {
    for (final item in _state['pending'] as List) {
      if (item['state'] == 'failed' && (item['attempts'] as int? ?? 0) < 3) {
        item['state'] = 'queued';
      }
    }
    await _persist();
  }

  Future<Map<String, dynamic>?> replay(
    LearningSend send,
    Future<bool> Function() sameAccount, {
    int limit = 3,
  }) async {
    if (_sending) return null;
    _sending = true;
    Map<String, dynamic>? last;
    try {
      for (
        var n = 0;
        n < limit && (_state['pending'] as List).isNotEmpty;
        n++
      ) {
        final item = (_state['pending'] as List).first as Map;
        if (item['state'] != 'queued' || !await sameAccount()) break;
        item['state'] = 'sending';
        item['attempts'] = (item['attempts'] as int? ?? 0) + 1;
        await _persist();
        try {
          last = await send(
            item['path'] as String,
            method: item['method'] as String,
            body: Map<String, dynamic>.from(item['body'] as Map),
          );
          // Acknowledgement clears only the exact submitted draft revision.
          final draft = (_state['drafts'] as Map)[item['key']];
          if (draft != null && draft['revision'] == item['revision']) {
            (_state['drafts'] as Map).remove(item['key']);
          }
          (_state['pending'] as List).removeAt(0);
          await _persist();
        } catch (error) {
          item['state'] = error.toString().contains('409')
              ? 'conflict'
              : 'failed';
          item['error'] = error.toString();
          await _persist();
          rethrow;
        }
      }
    } finally {
      _sending = false;
    }
    return last;
  }
}
