import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'package:uuid/uuid.dart';
import '../notebook/learning_store.dart';

typedef FamilyRequest =
    Future<Map<String, dynamic>> Function(
      String path, {
      String method,
      Map<String, dynamic>? body,
    });

const familyScopes = {
  'read_summary': '学习摘要（不含私密笔记）',
  'assist_capture': '协助录入（不计独立练习）',
  'manage_plans': '安排计划（不能代完成）',
  'read_progress': '学习进展与诊断（聚合）',
  'read_feedback': '反馈摘要',
  'companion_work': '陪伴作答（非独立）',
};

List<Map<String, dynamic>> familyItems(Map<String, dynamic> data) =>
    (data['items'] as List? ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

/// Online-only consent and assistance. Pending payloads never enter the learning outbox.
class FamilyController extends ChangeNotifier {
  FamilyController({
    required this.scope,
    required this.currentScope,
    required this.send,
    this.storage,
  });
  final String scope;
  final String? Function() currentScope;
  final FamilyRequest send;
  LearningStore? storage;
  final drafts = <String, String>{};
  bool _restored = false;
  bool durable(String key) =>
      ['capture:', 'plan:', 'companion:', 'proposal:'].any(key.startsWith);
  Future<void> restore() async {
    if (_restored) return;
    final store = storage ??= await LearningStore.open('family|$scope');
    if (!valid) return;
    for (final entry in store.drafts.entries) {
      final fields = Map<String, dynamic>.from(entry.value['fields'] as Map);
      if (entry.key == 'fields') {
        drafts.addAll(
          fields.map((k, v) => MapEntry(k, '$v'))
            ..removeWhere((k, _) => !durable(k)),
        );
      } else if (durable(entry.key) && fields['payload'] is Map) {
        pending[entry.key] = Map<String, dynamic>.from(
          fields['payload'] as Map,
        );
      }
    }
    _restored = true;
  }

  Future<void> saveField(String key, String value) async {
    if (!valid || !durable(key)) return;
    drafts[key] = value;
    await storage?.saveDraft('fields', drafts);
  }

  Future<void> purgeDrafts() async {
    for (final key in storage?.drafts.keys.toList() ?? <String>[]) {
      await storage!.discardDraft(key);
    }
    drafts.clear();
    pending.removeWhere((k, _) => durable(k));
    notifyListeners();
  }

  Map<String, dynamic> profile = {}, summary = {}, preview = {};
  List<Map<String, dynamic>> children = [],
      relationships = [],
      invitations = [],
      audit = [],
      plans = [],
      sources = [],
      subjects = [];
  Map<String, dynamic>? child;
  final pending = <String, Map<String, dynamic>>{};
  final acknowledged = <String, int>{};
  bool busy = false;
  String? error;
  String notice = '';
  String _code = '';
  int _epoch = 0;
  int? _activeEpoch;
  bool _disposed = false;
  bool get valid => !_disposed && currentScope() == scope;
  String get childId => '${child?['child_id'] ?? ''}';
  bool can(String permission) =>
      profile['enabled'] == true &&
      (child?['granted_scopes'] as List? ?? []).contains(permission);
  String key(String kind) => '$kind:${kind == 'child' ? '' : childId}';
  bool locked(String kind) => pending.containsKey(key(kind));
  Future<void> abandon(String target) async {
    pending.remove(target);
    final write = storage?.discardDraft(target);
    notice = '已放弃本机重试；服务端可能已保存，请先刷新检查，放弃不会删除服务端数据。';
    notifyListeners();
    await write;
  }

  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    int? epoch,
  }) async {
    final generation = epoch ?? _activeEpoch ?? _epoch;
    if (!valid || generation != _epoch) {
      throw StateError('账号或家庭上下文已改变，请重新打开家庭工作区');
    }
    final value = await send(path, method: method, body: body);
    if (!valid || generation != _epoch) throw StateError('家庭上下文已改变');
    return value;
  }

  Future<void> changeCredentials(
    String currentPassword,
    String newPassword,
  ) async {
    if (currentPassword.isEmpty ||
        utf8.encode(newPassword).length < 12 ||
        utf8.encode(newPassword).length > 128) {
      throw const FormatException('请填写当前密码，新密码须为 12–128 UTF-8 字节');
    }
    final result = await request(
      '/family/credentials/change',
      method: 'POST',
      body: {'current_password': currentPassword, 'new_password': newPassword},
    );
    if (result['status'] != 'changed') throw StateError('未确认密码修改，请重新登录检查');
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy || !valid) return;
    final generation = _epoch;
    _activeEpoch = generation;
    busy = true;
    error = null;
    notice = '';
    notifyListeners();
    try {
      await action();
    } catch (e) {
      if (valid && generation == _epoch) error = '在线操作失败，输入保留：$e';
    } finally {
      _activeEpoch = null;
      if (valid) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> load() => run(() async {
    await restore();
    await refresh();
  });
  Future<Map<String, dynamic>> collection(String path) async {
    final items = <Map<String, dynamic>>[];
    final seen = <String>{};
    var cursor = '';
    do {
      if (!seen.add(cursor)) throw StateError('分页游标重复，请刷新');
      final page = await request(
        '$path?limit=100${cursor.isEmpty ? '' : '&cursor=${Uri.encodeQueryComponent(cursor)}'}',
      );
      items.addAll(familyItems(page));
      cursor = '${page['next_cursor'] ?? ''}';
    } while (cursor.isNotEmpty);
    return {'items': items};
  }

  Future<void> refresh() async {
    final p = await request('/family/profile');
    final r = await collection('/family/relationships');
    final a = await collection('/family/audit');
    final c = p['enabled'] == true
        ? await collection('/family/children')
        : <String, dynamic>{};
    final i = p['enabled'] == true
        ? await collection('/family/invitations')
        : <String, dynamic>{};
    profile = p;
    relationships = familyItems(r);
    audit = familyItems(a);
    children = familyItems(c);
    invitations = familyItems(i);
    final selected = children
        .where((e) => e['child_id'] == childId)
        .firstOrNull;
    child = selected;
    if (selected == null) {
      summary = {};
      plans = [];
      sources = [];
    }
  }

  void select(Map<String, dynamic>? value) {
    _epoch++;
    child = value;
    summary = {};
    plans = [];
    sources = [];
    error = null;
    notice = '';
    notifyListeners();
  }

  Future<void> enable(String name, bool declaration) => run(() async {
    if (!declaration || name.trim().isEmpty) throw StateError('请填写称呼并主动确认声明');
    await request(
      '/family/profile',
      method: 'PUT',
      body: {'display_name': name.trim(), 'guardian_declaration': true},
    );
    await refresh();
  });

  Future<void> stableWrite(
    String kind,
    String path,
    Map<String, dynamic> fields,
  ) async {
    final k = key(kind);
    final payload = pending.putIfAbsent(
      k,
      () => Map<String, dynamic>.from(
        jsonDecode(jsonEncode({'id': const Uuid().v4(), ...fields})) as Map,
      ),
    );
    if (durable(k)) {
      await storage?.saveDraft(k, {'payload': payload});
    }
    await request(path, method: 'POST', body: payload);
    await storage?.discardDraft(k);
    pending.remove(k);
    drafts.removeWhere((name, _) => name.startsWith('$k:'));
    await storage?.saveDraft('fields', drafts);
    acknowledged[k] = (acknowledged[k] ?? 0) + 1;
    notice = '服务端已确认保存';
  }

  Future<void> createChild(String name, int grade, bool declaration) =>
      run(() async {
        if (profile['enabled'] != true) throw StateError('请先主动开启家长档案');
        if (!locked('child') &&
            (name.trim().isEmpty || grade < 1 || grade > 12 || !declaration)) {
          throw StateError('填写昵称、1–12 年级并确认监护声明');
        }
        await stableWrite('child', '/family/children', {
          'nickname': name.trim(),
          'grade': grade,
          'guardian_declaration': true,
        });
        await refresh();
      });

  Future<Map<String, dynamic>?> createInvitation(
    Set<String> scopes,
    String relationship,
  ) async {
    Map<String, dynamic>? result;
    await run(() async {
      if (profile['enabled'] != true) throw StateError('请先主动开启家长档案');
      result = await request(
        '/family/invitations',
        method: 'POST',
        body: {
          'requested_scopes': scopes.toList(),
          'relationship': relationship,
        },
      );
      await refresh();
    });
    return result;
  }

  void clearPreview() {
    preview = {};
    _code = '';
    notifyListeners();
  }

  Future<void> previewCode(String code) => run(() async {
    preview = {};
    _code = '';
    final result = await request(
      '/family/invitations/preview',
      method: 'POST',
      body: {'code': code.trim()},
    );
    preview = result;
    _code = code.trim();
  });
  Future<void> accept(Set<String> scopes, bool confirmed) => run(() async {
    final allowed = preview['requested_scopes'] as List? ?? [];
    if (_code.isEmpty || !confirmed || !scopes.every(allowed.contains)) {
      throw StateError('请先预览，再主动选择权限和确认');
    }
    await request(
      '/family/invitations/accept',
      method: 'POST',
      body: {
        'code': _code,
        'granted_scopes': scopes.toList(),
        'confirmed': true,
      },
    );
    _code = '';
    preview = {};
    await refresh();
  });
  Future<void> changeSharing(
    Map<String, dynamic> relation,
    Set<String> scopes,
  ) => run(() async {
    await request(
      '/family/relationships/${relation['id']}',
      method: 'PUT',
      body: {
        'granted_scopes': scopes.toList(),
        'base_updated_at': relation['updated_at'],
      },
    );
    summary = {};
    plans = [];
    sources = [];
    await refresh();
  });
  Future<void> revoke(String path) => run(() async {
    await request(path, method: 'DELETE');
    summary = {};
    plans = [];
    sources = [];
    await refresh();
  });
  Future<void> loadSummary() => run(() async {
    if (!can('read_summary')) throw StateError('未授权学习摘要');
    summary = await request('/family/children/$childId/summary');
  });
  Future<void> loadPlans() => run(() async {
    if (!can('manage_plans')) throw StateError('未授权计划');
    plans = familyItems(await request('/family/children/$childId/plans'));
  });
  Future<void> loadSources(String query) => run(() async {
    if (!can('assist_capture')) throw StateError('未授权录入');
    sources = familyItems(
      await request('/mistakes?limit=50&q=${Uri.encodeQueryComponent(query)}'),
    );
  });
  Future<void> capture(Map<String, dynamic> fields) => run(() async {
    if (!can('assist_capture')) throw StateError('未授权录入');
    if (!locked('capture') && fields['source_mistake_id'] == null) {
      final content = fields['content'] as Map? ?? {};
      if ((fields['subject_id'] as int? ?? 0) <= 0 ||
          '${content['stem_text'] ?? ''}'.trim().isEmpty) {
        throw StateError('请先选择学科并填写题干');
      }
    }
    await stableWrite('capture', '/family/children/$childId/mistakes', fields);
    notice = '已复制到孩子错题本 · 家长协助 PARENT_ASSISTED，不计独立练习或掌握度';
  });
  Future<void> plan(Map<String, dynamic> fields) => run(() async {
    if (!can('manage_plans')) throw StateError('未授权计划');
    if (!locked('plan')) {
      final name = '${fields['name'] ?? ''}'.trim();
      final date = '${fields['exam_date'] ?? ''}';
      final parsed = DateTime.tryParse(date);
      final minutes = fields['minutes_per_day'] as int? ?? 0;
      if (name.isEmpty ||
          name.runes.length > 100 ||
          !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) ||
          parsed == null ||
          parsed.toIso8601String().substring(0, 10) != date ||
          minutes < 5 ||
          minutes > 240) {
        throw StateError('请填写1–100字名称、有效日期及每天5–240分钟');
      }
    }
    await stableWrite('plan', '/family/children/$childId/plans', fields);
    plans = familyItems(await request('/family/children/$childId/plans'));
  });
  @override
  void dispose() {
    _disposed = true;
    _epoch++;
    _code = '';
    super.dispose();
  }
}
