import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';
import 'package:math_mistakes/features/review/review_page.dart';
import 'package:math_mistakes/features/practice/practice_home_page.dart';
import 'package:math_mistakes/features/export/export_page.dart';
import 'learning_store.dart';
import 'learning_page.dart';

typedef NotebookRequest =
    Future<Map<String, dynamic>> Function(
      String path, {
      required String method,
      Map<String, dynamic>? body,
    });

List<Map<String, dynamic>> notebookItems(Map<String, dynamic> value) =>
    (value['items'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();

Map<String, dynamic> notebookFilters(Map<String, String> fields) {
  final result = <String, dynamic>{};
  final subject = fields['subject_id']?.trim() ?? '';
  if (subject.isNotEmpty) {
    result['subject_id'] = int.parse(subject);
  }
  final kp = fields['kp_id']?.trim() ?? '';
  if (kp.isNotEmpty) {
    result['kp_ids'] = kp.split(',').map((s) => int.parse(s.trim())).toList();
  }
  final mastery = fields['mastery']?.trim() ?? '';
  if (mastery.isNotEmpty) {
    if (!['UNMASTERED', 'REVIEWING', 'MASTERED'].contains(mastery)) {
      throw const FormatException('掌握度请输入 UNMASTERED / REVIEWING / MASTERED');
    }
    result['mastery'] = mastery;
  }
  final q = fields['q']?.trim() ?? '';
  if (q.isNotEmpty) {
    result['q'] = q;
  }
  final tags = fields['tag_ids']?.trim() ?? '';
  if (tags.isNotEmpty) {
    result['tag_ids'] = tags.split(',').map((s) => s.trim()).toList();
  }
  final causes = fields['causes']?.trim() ?? '';
  if (causes.isNotEmpty) {
    result['causes'] = causes.split(',').map((s) => s.trim()).toList();
  }
  final archived = fields['archived']?.trim() ?? '';
  if (archived.isNotEmpty) {
    if (!['exclude', 'include', 'only'].contains(archived)) {
      throw const FormatException('归档筛选请输入 exclude / include / only');
    }
    result['archived'] = archived;
  }
  return result;
}

class NotebookWorkspace extends StatefulWidget {
  const NotebookWorkspace({
    super.key,
    this.mistakeId,
    this.request,
    this.store,
    this.initialPlanId,
    this.embedded = false,
  });
  final String? mistakeId;
  final NotebookRequest? request;
  final LearningStore? store;
  final String? initialPlanId;
  final bool embedded;

  @override
  State<NotebookWorkspace> createState() => _NotebookWorkspaceState();
}

class _NotebookWorkspaceState extends State<NotebookWorkspace>
    with WidgetsBindingObserver {
  LearningStore? _store;
  bool _hydrating = false;
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    if (_store != null && !_hydrating) _persistDraft();
  }

  String get _draftKey => 'workspace:${widget.mistakeId ?? "all"}';
  String _submissionId(String current) =>
      _store == null ||
          _store!.pending.any((e) => (e['body'] as Map)['id'] == current)
      ? current
      : const Uuid().v4();
  Future<void> _persistDraft() async {
    if (_hydrating || _store == null) return;
    await _store!.saveDraft(_draftKey, {
      for (final entry in _fields.entries) entry.key: entry.value.text,
      '_base': _baseUpdatedAt,
      '_attempt': _attemptId,
      '_plan': _planSubmitId,
      '_kind': _kind,
      '_cause': _cause,
      '_correct': _correct,
      '_independent': _independent,
      '_hints': _hintsUsed,
      '_causes': _causes,
    });
  }

  Future<bool> _sameAccount() async =>
      mounted && AppScope.repositoryOf(context).notebookScope == _store?.scope;
  Future<Map<String, dynamic>> _send(
    String path, {
    required String method,
    Map<String, dynamic>? body,
  }) async {
    if (widget.request == null && !await _sameAccount()) {
      throw StateError('账号已改变，请重新打开工作区');
    }
    if (!mounted) throw StateError('工作区已关闭');
    if (widget.request != null) {
      return widget.request!(path, method: method, body: body);
    }
    return AppScope.repositoryOf(context).notebookRequest(
      path,
      method: method,
      body: body,
      expectedScope: _store?.scope,
    );
  }

  Future<void> _start() async {
    try {
      if (widget.request == null) {
        final identity = AppScope.repositoryOf(context).notebookScope;
        if (identity == null) throw StateError('请登录后打开草稿');
        _store = widget.store?.scope == identity
            ? widget.store
            : await LearningStore.open(identity);
        final saved = _store!.drafts[_draftKey]?['fields'] as Map?;
        if (saved != null) {
          _hydrating = true;
          for (final e in saved.entries) {
            if (!('${e.key}').startsWith('_')) {
              field('${e.key}').text = '${e.value ?? ''}';
            }
          }
          _baseUpdatedAt = saved['_base'] as String?;
          _attemptId = saved['_attempt'] as String? ?? _attemptId;
          _planSubmitId = saved['_plan'] as String? ?? _planSubmitId;
          _kind = saved['_kind'] as String? ?? _kind;
          _cause = saved['_cause'] as String? ?? _cause;
          _correct = saved['_correct'] as String?;
          _independent = saved['_independent'] as bool? ?? true;
          _hintsUsed = saved['_hints'] as bool? ?? false;
          _causes.addAll(
            (saved['_causes'] as List? ?? []).whereType<Map>().map(
              (e) => Map<String, dynamic>.from(e),
            ),
          );
          _dirty = true;
          _hydrating = false;
        }
        try {
          await _store!.prepareAutomaticRetry();
          await _store!.replay(_send, _sameAccount);
        } catch (e) {
          _error = '待发送保留：$e';
        }
      }
      if (widget.initialPlanId != null) {
        _section = 'plans';
        _planId = widget.initialPlanId;
      }
      await _load();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _store != null) {
      run(() async {
        await _store!.prepareAutomaticRetry();
        await _store!.replay(_send, _sameAccount);
      });
    }
  }

  Map<String, dynamic> _data = {};
  Map<String, dynamic> _attempts = {};
  Map<String, dynamic> _duplicates = {};
  List<Map<String, dynamic>> _membershipBooks = [];
  final Map<String, TextEditingController> _fields = {};
  final _backup = TextEditingController();
  String _section = 'notebooks';
  String? _mistakeId;
  String? _notebookId;
  String? _planId;
  String? _error;
  String? _notice;
  String? _baseUpdatedAt;
  String _attemptId = const Uuid().v4();
  String _planSubmitId = const Uuid().v4();
  String _kind = 'redo';
  String _cause = 'concept';
  String? _correct;
  bool _independent = true;
  bool _hintsUsed = false;
  bool _simple = false;
  bool _busy = false;
  bool _dirty = false;
  bool _started = false;
  String? _hint;
  int _hintLevel = 0;
  final List<Map<String, dynamic>> _causes = [];

  TextEditingController field(String key) => _fields.putIfAbsent(
    key,
    () => TextEditingController()..addListener(_persistDraft),
  );
  String text(String key) => field(key).text.trim();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) {
      return;
    }
    _started = true;
    _mistakeId = widget.mistakeId;
    if (_mistakeId != null) {
      _section = 'record';
    }
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final controller in _fields.values) {
      controller.dispose();
    }
    _backup.dispose();
    super.dispose();
  }

  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    final safe =
        method != 'GET' &&
        body != null &&
        (path.endsWith('/learning-record') ||
            path.endsWith('/attempts') ||
            path == '/study/plans' ||
            path == '/notebooks');
    if (_store == null || !safe) return _send(path, method: method, body: body);
    await _persistDraft();
    final mutation = await _store!.enqueue(_draftKey, path, method, body);
    final result = await _store!.replay(_send, _sameAccount, limit: 20);
    if (_store!.pending.any((e) => e['id'] == mutation)) {
      throw StateError('请求已保留；请先处理前序失败或冲突');
    }
    return result ?? {};
  }

  Future<void> run(Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = '在线操作失败，输入未丢失。请联网后重试：${friendlyErrorMessage(error)}';
        });
      }
    } finally {
      await _persistDraft();
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  String get path => switch (_section) {
    'record' => '/mistakes/$_mistakeId/learning-record',
    'recycle' => '/recycle-bin/mistakes',
    'report' => '/study/report?days=30',
    'plans' => _planId == null ? '/study/plans' : '/study/plans/$_planId',
    _ =>
      _notebookId == null ? '/notebooks' : '/notebooks/$_notebookId/mistakes',
  };

  Future<void> _load() => run(_fetch);

  Future<void> _fetch() async {
    if (_section == 'backup') {
      return;
    }
    final data = await request(path);
    Map<String, dynamic> attempts = {}, duplicates = {};
    if (_section == 'record') {
      attempts = await request('/mistakes/$_mistakeId/attempts');
      duplicates = await request('/mistakes/$_mistakeId/duplicates');
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _data = data;
      _attempts = attempts;
      _duplicates = duplicates;
      if (_section == 'record' && !_dirty) {
        final dossier = Map<String, dynamic>.from(
          data['dossier'] as Map? ?? {},
        );
        for (final key in dossierKeys) {
          field(key).text = '${dossier[key] ?? ''}';
        }
        _baseUpdatedAt = data['updated_at'] as String?;
        _causes
          ..clear()
          ..addAll(
            (dossier['causes'] as List? ?? []).whereType<Map>().map(
              (e) => Map<String, dynamic>.from(e),
            ),
          );
      }
    });
  }

  Future<bool> confirm(String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('请确认'),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> switchSection(String section) async {
    if (_dirty && !await confirm('尚有未保存输入。离开将放弃当前输入，是否继续？')) {
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _section = section;
      _notebookId = null;
      _planId = null;
      _data = {};
      _dirty = false;
      _hint = null;
      _hintLevel = 0;
    });
    await _load();
  }

  Future<void> openRecord(String id) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => NotebookWorkspace(
          mistakeId: id,
          request: widget.request,
          store: _store,
        ),
      ),
    );
  }

  Widget input(String key, String label, {int lines = 1}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: TextField(
      controller: field(key),
      enabled: !_busy,
      maxLines: lines,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      onChanged: (_) {
        _dirty = true;
      },
    ),
  );

  Widget button(String label, Future<void> Function() action) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: OutlinedButton(onPressed: _busy ? null : action, child: Text(label)),
  );

  static const dossierKeys = [
    'term',
    'chapter',
    'source_title',
    'question_number',
    'correct_answer',
    'correction_note',
    'personal_note',
  ];
  static const dossierLabels = ['学期', '章节', '来源', '题号', '正确答案', '订正说明', '个人笔记'];

  @override
  Widget build(BuildContext context) {
    final body = <Widget>[
      const Text('本机持久草稿与独立 REST 待发送队列；不是旧离线同步协议。备份不包含本机草稿。'),
      if (_store != null) ...[
        button('整卷 / 分步过程 / 逐步反馈 / 迁移与延迟检查 / 补救学习', () async {
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => LearningPage(
                store: _store!,
                send: _send,
                sameAccount: _sameAccount,
                uploadImage: (bytes, ext) => AppScope.repositoryOf(
                  context,
                ).uploadLearningImage(bytes, ext, _store!.scope),
                mistakeId: _mistakeId,
              ),
            ),
          );
          if (mounted) setState(() {});
        }),
        button('明确保存本机草稿', _persistDraft),
        for (final item in _store!.pending) ...[
          Text('${item['state']} · ${item['path']}\n${item['error'] ?? ''}'),
          button(
            '重试待发送',
            () => run(() async {
              await _store!.retry(item['id'] as String);
              await _store!.replay(_send, _sameAccount, limit: 20);
            }),
          ),
          button('丢弃此待发送（冲突不会盲目覆盖）', () async {
            await _store!.discard(item['id'] as String);
            if (mounted) setState(() {});
          }),
        ],
        button('丢弃当前本机草稿', () async {
          await _store!.discardDraft(_draftKey);
          _hydrating = true;
          for (final f in _fields.values) {
            f.clear();
          }
          _hydrating = false;
          if (mounted) {
            setState(() {
              _dirty = false;
            });
            await _load();
          }
        }),
      ],
      SwitchListTile(
        title: const Text('简明大字模式'),
        subtitle: const Text('更大控件与提示说明；不进行能力评分'),
        value: _simple,
        onChanged: (v) => setState(() {
          _simple = v;
        }),
      ),
      if (_mistakeId == null)
        Wrap(
          spacing: 8,
          children: [
            for (final entry in {
              'notebooks': '笔记本',
              'plans': '学习计划',
              'report': '学习报告',
              'recycle': '回收站',
              'backup': '完整备份',
            }.entries)
              ChoiceChip(
                label: Text(entry.value),
                selected: _section == entry.key,
                onSelected: _busy ? null : (_) => switchSection(entry.key),
              ),
          ],
        ),
      if (_busy) ...[
        const LinearProgressIndicator(),
        const Text('sending / 正在处理；未确认请求保留在本机'),
      ],
      if (_error != null)
        Text(
          _error!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      if (_notice != null) Text(_notice!, semanticsLabel: _notice),
      button('重新加载 / 重试读取（保留输入）', _load),
      ...switch (_section) {
        'record' => recordWidgets(),
        'plans' => planWidgets(),
        'report' => reportWidgets(),
        'backup' => backupWidgets(),
        'recycle' => recycleWidgets(),
        _ => notebookWidgets(),
      },
    ];
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          return;
        }
        if (await confirm('输入尚未保存，确定放弃并返回？') && mounted) {
          setState(() {
            _dirty = false;
          });
          if (context.mounted) {
            Navigator.of(context).pop();
          }
        }
      },
      child: Scaffold(
        appBar: widget.embedded
            ? null
            : AppBar(title: Text(_mistakeId == null ? '笔记工作区' : '错题档案与重做')),
        body: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: _simple
                ? const TextScaler.linear(1.3)
                : MediaQuery.textScalerOf(context),
          ),
          child: ListView(padding: const EdgeInsets.all(16), children: body),
        ),
      ),
    );
  }

  List<Widget> recordWidgets() {
    if (!_data.containsKey('dossier')) {
      return [const Text('请先成功读取在线档案，再编辑或提交。读取失败可在上方重试。')];
    }
    return [
      const Text('原始快照（只读，不会被重做覆盖）'),
      SelectableText('错题 ID：$_mistakeId'),
      SelectableText(
        const JsonEncoder.withIndent(
          '  ',
        ).convert(_data['original_content'] ?? {}),
      ),
      if (_data['historical_original_unavailable'] == true)
        const Text('历史原始快照不可用，显示现存内容；不能当作最初作答证据。'),
      for (var i = 0; i < dossierKeys.length; i++)
        input(dossierKeys[i], dossierLabels[i], lines: i > 3 ? 3 : 1),
      const Text('错因：请自己确认，不自动推断'),
      DropdownButton<String>(
        value: _cause,
        isExpanded: true,
        items:
            const {
                  'concept': '概念',
                  'reading': '审题',
                  'method': '方法',
                  'calculation': '计算',
                  'expression': '表达',
                  'memory': '记忆',
                  'other': '其他',
                }.entries
                .map(
                  (e) => DropdownMenuItem(value: e.key, child: Text(e.value)),
                )
                .toList(),
        onChanged: (value) => setState(() {
          _cause = value!;
        }),
      ),
      input('cause_step', '出错步骤'),
      input('cause_note', '错因说明'),
      button('确认并添加此错因', () async {
        setState(() {
          _causes.add({
            'code': _cause,
            'step': text('cause_step'),
            'note': text('cause_note'),
            'confirmed': true,
          });
          _dirty = true;
        });
      }),
      for (var i = 0; i < _causes.length; i++)
        ListTile(
          title: Text('${_causes[i]['code']} · ${_causes[i]['step'] ?? ''}'),
          subtitle: Text('${_causes[i]['note'] ?? ''}'),
          trailing: IconButton(
            tooltip: '移除此错因',
            icon: const Icon(Icons.close),
            onPressed: () => setState(() {
              _causes.removeAt(i);
              _dirty = true;
            }),
          ),
        ),
      button(
        '在线保存档案',
        () => run(() async {
          if (!_data.containsKey('dossier')) {
            throw StateError('请先成功读取档案，再保存修改');
          }
          await request(
            '/mistakes/$_mistakeId/learning-record',
            method: 'PUT',
            body: {
              'dossier': {
                for (final key in dossierKeys) key: text(key),
                'causes': _causes,
              },
              if (_baseUpdatedAt != null) 'base_updated_at': _baseUpdatedAt,
            },
          );
          _dirty = false;
          await _fetch();
          _notice = '档案已保存';
        }),
      ),
      const Divider(),
      const Text('分级提示：先想一想，再看方法；只有明确揭示才请求答案。'),
      for (var level = 1; level <= 3; level++)
        button(['提示 1：思考方向', '提示 2：方法', '提示 3：明确揭示答案'][level - 1], () async {
          if (level == 3 && !await confirm('将揭示记录中的答案。确定查看？')) {
            return;
          }
          await run(() async {
            final response = await request(
              '/mistakes/$_mistakeId/hints?level=$level',
            );
            if (!mounted) {
              return;
            }
            setState(() {
              _hint = '${response['hint'] ?? ''}';
              _hintLevel = level;
              _hintsUsed = true;
              _dirty = true;
            });
          });
        }),
      if (_hint != null) SelectableText('提示 $_hintLevel：$_hint'),
      const Divider(),
      const Text('重做 / 订正（自评，不代表掌握度）'),
      DropdownButton<String>(
        value: _kind,
        items: const [
          DropdownMenuItem(value: 'redo', child: Text('重新作答')),
          DropdownMenuItem(value: 'correction', child: Text('订正')),
        ],
        onChanged: (v) => setState(() {
          _kind = v!;
          _dirty = true;
        }),
      ),
      input('attempt_answer', '本次答案', lines: 3),
      input('attempt_note', '本次说明', lines: 2),
      input('duration', '耗时（秒，非负整数）'),
      DropdownButton<String>(
        value: _correct ?? 'unknown',
        isExpanded: true,
        items: const [
          DropdownMenuItem(value: 'unknown', child: Text('尚未自评')),
          DropdownMenuItem(value: 'true', child: Text('自评正确')),
          DropdownMenuItem(value: 'false', child: Text('自评错误')),
        ],
        onChanged: (v) => setState(() {
          _correct = v == 'unknown' ? null : v;
          _dirty = true;
        }),
      ),
      CheckboxListTile(
        value: _independent,
        title: const Text('独立完成'),
        onChanged: (v) => setState(() {
          _independent = v!;
          _dirty = true;
        }),
      ),
      CheckboxListTile(
        value: _hintsUsed,
        title: const Text('本次使用过提示'),
        onChanged: (v) => setState(() {
          _hintsUsed = v!;
          _dirty = true;
        }),
      ),
      button(
        '提交本次记录 / 重试提交',
        () => run(() async {
          final duration = int.tryParse(
            text('duration').isEmpty ? '0' : text('duration'),
          );
          if (duration == null || duration < 0) {
            throw const FormatException('耗时必须为非负整数');
          }
          await request(
            '/mistakes/$_mistakeId/attempts',
            method: 'POST',
            body: {
              'id': (_attemptId = _submissionId(_attemptId)),
              'kind': _kind,
              'answer': text('attempt_answer'),
              'note': text('attempt_note'),
              'is_correct': _correct == null ? null : _correct == 'true',
              'independent': _independent,
              'hints_used': _hintsUsed,
              'duration_seconds': duration,
            },
          );
          _attemptId = const Uuid().v4();
          field('attempt_answer').clear();
          field('attempt_note').clear();
          field('duration').clear();
          _attempts = await request('/mistakes/$_mistakeId/attempts');
          _notice = '本次自评记录已保存，未更改原答案或掌握度';
        }),
      ),
      const Text('历史作答（自评证据）'),
      for (final item in notebookItems(_attempts))
        ListTile(
          title: Text('${item['kind']} · ${item['answer'] ?? ''}'),
          subtitle: Text(
            '${item['created_at'] ?? ''}\n自评：${item['is_correct'] ?? '未评价'}'
            ' · 独立：${item['independent']} · 提示：${item['hints_used']}\n${item['note'] ?? ''}',
          ),
        ),
      const Divider(),
      input('membership_id', '手动笔记本 ID（同题可加入多个本）'),
      button(
        '选择我的手动笔记本',
        () => run(() async {
          _membershipBooks = notebookItems(
            await request('/notebooks'),
          ).where((book) => book['kind'] == 'manual').toList();
          if (_membershipBooks.isEmpty) {
            _notice = '尚无手动笔记本，请在工作区先创建';
          }
        }),
      ),
      for (final book in _membershipBooks)
        button('选择：${book['name']}', () async {
          setState(() {
            field('membership_id').text = '${book['id']}';
          });
        }),
      button('加入此手动笔记本', () => membership('PUT')),
      button('从此笔记本移除（不删除题目）', () => membership('DELETE')),
      const Text('可能重复的题目（请人工核对）'),
      for (final item in notebookItems(_duplicates))
        Card(
          child: ListTile(
            title: Text(mistakeTitle(item)),
            subtitle: Text('${item['id']}'),
            onTap: () => openRecord('${item['id']}'),
            trailing: TextButton(
              onPressed: _busy
                  ? null
                  : () async {
                      if (!await confirm(
                        '将当前题合并到 ${item['id']}。当前题会被归档，历史保留。请核对是否同题；此操作不能在此撤销。',
                      )) {
                        return;
                      }
                      await run(() async {
                        await request(
                          '/mistakes/$_mistakeId/merge',
                          method: 'POST',
                          body: {'target_id': item['id']},
                        );
                        _notice = '合并完成，源题已归档；请刷新原错题列表';
                      });
                    },
              child: const Text('合并到此题'),
            ),
          ),
        ),
    ];
  }

  Future<void> membership(String method) => run(() async {
    final id = text('membership_id');
    if (id.isEmpty) {
      throw const FormatException('请输入笔记本 ID');
    }
    await request(
      '/notebooks/${Uri.encodeComponent(id)}/mistakes/$_mistakeId',
      method: method,
    );
    _notice = method == 'PUT' ? '已加入，其他笔记本不受影响' : '已移除，题目保留';
  });

  String mistakeTitle(Map<String, dynamic> item) {
    final content = item['content'];
    return content is Map
        ? '${content['stem_text'] ?? item['id']}'
        : '${item['id']}';
  }

  List<Widget> notebookWidgets() => [
    if (_notebookId == null) ...[
      input('notebook_name', '笔记本名称'),
      const Text('智能筛选（可选；归档默认排除；各条件同时满足）'),
      input('subject_id', '学科 ID'),
      input('q', '题干关键词'),
      input('tag_ids', '标签 UUID，逗号分隔'),
      input('kp_id', '知识点 ID，逗号分隔'),
      input('mastery', '掌握度 UNMASTERED / REVIEWING / MASTERED'),
      input('archived', '归档 exclude 排除 / include 包含 / only 仅归档'),
      input(
        'causes',
        '错因代码，逗号分隔：concept, reading, method, calculation, expression, memory, other',
      ),
      button('创建手动笔记本', () => saveNotebook('manual')),
      button('保存为智能笔记本', () => saveNotebook('smart')),
      for (final item in notebookItems(_data))
        Card(
          child: Column(
            children: [
              ListTile(
                title: Text('${item['name']}'),
                subtitle: SelectableText('${item['kind']} · ${item['id']}'),
                onTap: _busy
                    ? null
                    : () async {
                        setState(() {
                          _notebookId = '${item['id']}';
                          _data = {};
                        });
                        await _load();
                      },
              ),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () async {
                      field('notebook_name').text = '${item['name']}';
                      final filters = item['filters'] as Map? ?? {};
                      for (final key in [
                        'subject_id',
                        'q',
                        'tag_ids',
                        'kp_id',
                        'mastery',
                        'archived',
                        'causes',
                      ]) {
                        final value = filters[key == 'kp_id' ? 'kp_ids' : key];
                        field(key).text = value is List
                            ? value.join(',')
                            : '${value ?? ''}';
                      }
                      setState(() {
                        field('edit_notebook_id').text = '${item['id']}';
                      });
                    },
                    child: const Text('编辑名称 / 筛选'),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            if (!await confirm('删除此笔记本？仅删除分类，不删除其中题目。')) {
                              return;
                            }
                            await run(() async {
                              await request(
                                '/notebooks/${item['id']}',
                                method: 'DELETE',
                              );
                              await _fetch();
                            });
                          },
                    child: const Text('删除笔记本'),
                  ),
                ],
              ),
            ],
          ),
        ),
    ] else ...[
      Text('笔记本 $_notebookId'),
      button('返回所有笔记本', () async {
        setState(() {
          _notebookId = null;
        });
        await _load();
      }),
      input('member_mistake_id', '错题 ID'),
      button(
        '按 ID 加入（仅手动本）',
        () => run(() async {
          if (text('member_mistake_id').isEmpty) {
            throw const FormatException('请输入错题 ID');
          }
          await request(
            '/notebooks/$_notebookId/mistakes/${Uri.encodeComponent(text('member_mistake_id'))}',
            method: 'PUT',
          );
          await _fetch();
        }),
      ),
      for (final item in notebookItems(_data))
        ListTile(
          title: Text(mistakeTitle(item)),
          subtitle: Text('${item['id']}'),
          onTap: () => openRecord('${item['id']}'),
          trailing: IconButton(
            tooltip: '从笔记本移除，不删除题目',
            icon: const Icon(Icons.remove_circle_outline),
            onPressed: _busy
                ? null
                : () => run(() async {
                    await request(
                      '/notebooks/$_notebookId/mistakes/${item['id']}',
                      method: 'DELETE',
                    );
                    await _fetch();
                  }),
          ),
        ),
    ],
    if (notebookItems(_data).isEmpty && !_busy) const Text('暂无条目'),
    input('open_mistake_id', '打开错题档案：输入错题 ID'),
    button('打开档案 / 重做 / 提示', () async {
      if (text('open_mistake_id').isNotEmpty) {
        await openRecord(text('open_mistake_id'));
      }
    }),
    button('继续原有复习', () async {
      await Navigator.of(
        context,
      ).push<void>(MaterialPageRoute(builder: (_) => const ReviewPage()));
    }),
    button('继续原有练习', () async {
      await Navigator.of(
        context,
      ).push<void>(MaterialPageRoute(builder: (_) => const PracticeHomePage()));
    }),
    button('原有打印 / 导出', () async {
      await Navigator.of(
        context,
      ).push<void>(MaterialPageRoute(builder: (_) => const ExportPage()));
    }),
  ];

  Future<void> saveNotebook(String kind) => run(() async {
    if (text('notebook_name').isEmpty) {
      throw const FormatException('请输入名称');
    }
    final id = text('edit_notebook_id');
    if (id.isEmpty) {
      field('notebook_create_id').text = _submissionId(
        text('notebook_create_id').isEmpty
            ? const Uuid().v4()
            : text('notebook_create_id'),
      );
    }
    await request(
      id.isEmpty ? '/notebooks' : '/notebooks/${Uri.encodeComponent(id)}',
      method: id.isEmpty ? 'POST' : 'PUT',
      body: {
        if (id.isEmpty) 'id': text('notebook_create_id'),
        'name': text('notebook_name'),
        'kind': kind,
        'filters': kind == 'smart'
            ? notebookFilters({
                for (final key in [
                  'subject_id',
                  'q',
                  'tag_ids',
                  'kp_id',
                  'mastery',
                  'archived',
                  'causes',
                ])
                  key: text(key),
              })
            : <String, dynamic>{},
      },
    );
    field('edit_notebook_id').clear();
    field('notebook_create_id').clear();
    _dirty = false;
    await _fetch();
    _notice = '笔记本已保存';
  });

  List<Widget> recycleWidgets() => [
    const Text('回收站：只提供恢复，不提供永久删除。'),
    for (final item in notebookItems(_data))
      ListTile(
        title: Text(mistakeTitle(item)),
        subtitle: Text('${item['id']}'),
        trailing: TextButton(
          onPressed: _busy
              ? null
              : () => run(() async {
                  await request(
                    '/recycle-bin/mistakes/${item['id']}/restore',
                    method: 'POST',
                  );
                  await _fetch();
                  _notice = '已恢复，请刷新错题列表';
                }),
          child: const Text('恢复'),
        ),
      ),
    if (notebookItems(_data).isEmpty && !_busy) const Text('回收站为空'),
  ];

  List<Widget> planWidgets() => _planId == null
      ? [
          const Text('计划日期按 UTC 计算。'),
          input('plan_name', '计划名称'),
          input('exam_date', '考试日期 YYYY-MM-DD'),
          input('minutes_per_day', '每天 5–240 分钟'),
          input('plan_subject', '学科 ID（可选）'),
          input('plan_notebook', '笔记本 ID（可选）'),
          input('plan_kps', '知识点 ID，逗号分隔（可选）'),
          input('estimated_minutes', '每题预计 1–60 分钟（默认 5）'),
          button(
            '创建学习计划',
            () => run(() async {
              final minutes = int.parse(text('minutes_per_day'));
              final estimate = int.parse(
                text('estimated_minutes').isEmpty
                    ? '5'
                    : text('estimated_minutes'),
              );
              if (minutes < 5 ||
                  minutes > 240 ||
                  estimate < 1 ||
                  estimate > 60) {
                throw const FormatException('请检查分钟数范围');
              }
              if (text('plan_name').isEmpty ||
                  !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text('exam_date'))) {
                throw const FormatException('请输入名称与 YYYY-MM-DD 日期');
              }
              await request(
                '/study/plans',
                method: 'POST',
                body: {
                  'id': (_planSubmitId = _submissionId(_planSubmitId)),
                  'name': text('plan_name'),
                  'exam_date': text('exam_date'),
                  'minutes_per_day': minutes,
                  'estimated_minutes_per_question': estimate,
                  if (text('plan_subject').isNotEmpty)
                    'subject_id': int.parse(text('plan_subject')),
                  if (text('plan_notebook').isNotEmpty)
                    'notebook_id': text('plan_notebook'),
                  if (text('plan_kps').isNotEmpty)
                    'kp_ids': text(
                      'plan_kps',
                    ).split(',').map((s) => int.parse(s.trim())).toList(),
                },
              );
              _planSubmitId = const Uuid().v4();
              _dirty = false;
              await _fetch();
              _notice = '计划已保存';
            }),
          ),
          for (final item in notebookItems(_data))
            ListTile(
              title: Text('${item['name']}'),
              subtitle: Text('${item['exam_date']}'),
              onTap: () async {
                setState(() {
                  _planId = '${item['id']}';
                });
                await _load();
              },
            ),
          if (notebookItems(_data).isEmpty && !_busy) const Text('尚无学习计划'),
        ]
      : [
          Text('${_data['name'] ?? ''} · ${_data['exam_date'] ?? ''}'),
          button('返回计划列表', () async {
            setState(() {
              _planId = null;
            });
            await _load();
          }),
          for (final warning in _data['warnings'] as List? ?? [])
            Text('提醒：$warning'),
          Text(
            '尚未安排：${(_data['unscheduled'] as List? ?? []).length} 题（计划容量不足时不编造安排）',
          ),
          for (final task in (_data['tasks'] as List? ?? []).whereType<Map>())
            CheckboxListTile(
              value: task['status'] == 'done',
              title: Text('${task['date']} · ${task['estimated_minutes']} 分钟'),
              subtitle: TextButton(
                child: Text('打开题目 ${task['mistake_id']}'),
                onPressed: () => openRecord('${task['mistake_id']}'),
              ),
              onChanged: _busy
                  ? null
                  : (v) => run(() async {
                      await request(
                        '/study/plans/$_planId/tasks/${task['id']}/complete',
                        method: 'POST',
                        body: {'completed': v},
                      );
                      await _fetch();
                    }),
            ),
          button('删除学习计划', () async {
            if (!await confirm('删除这个计划？不会删除错题或作答历史。')) {
              return;
            }
            await run(() async {
              await request('/study/plans/$_planId', method: 'DELETE');
              _planId = null;
              await _fetch();
            });
          }),
        ];

  List<Widget> reportWidgets() => [
    const Text('近 30 天 · 仅自评作答证据，不是教师批改、自动评分或实际技能测评。'),
    if ((_data['attempts'] as num? ?? 0) == 0)
      const Text('数据不足：先记录几次重做，暂无可解释的学习结论。'),
    for (final entry in {
      'attempts': '作答次数',
      'independent_attempts': '独立作答',
      'independent_correct': '独立且自评正确',
      'repeat_wrong_mistakes': '重复自评错误题数',
      'correction_recurrence': '订正后复发',
    }.entries)
      ListTile(
        title: Text(entry.value),
        trailing: Text('${_data[entry.key] ?? '—'}'),
      ),
    for (final recommendation in _data['recommendations'] as List? ?? [])
      Text('建议：$recommendation'),
  ];

  List<Widget> backupWidgets() => [
    const Text('版本化 JSON 完整备份（不是 PDF）。导入前预览并确认；服务端核验所有者和资源。'),
    button(
      '下载在线完整备份',
      () => run(() async {
        final archive = await request('/backups/notebook');
        _backup.text = const JsonEncoder.withIndent('  ').convert(archive);
        _notice = '已获取备份，可保存文件或复制文本';
      }),
    ),
    TextField(
      controller: _backup,
      maxLines: 8,
      decoration: const InputDecoration(
        labelText: '备份 JSON / 粘贴导入',
        border: OutlineInputBorder(),
      ),
      onChanged: (_) {
        _dirty = true;
      },
    ),
    button('复制备份文本', () async {
      await Clipboard.setData(ClipboardData(text: _backup.text));
    }),
    button(
      '保存 JSON 文件',
      () => run(() async {
        final location = await getSaveLocation(
          suggestedName: 'notebook-backup.json',
        );
        if (location == null) {
          return;
        }
        await XFile.fromData(
          Uint8List.fromList(utf8.encode(_backup.text)),
          mimeType: 'application/json',
          name: 'notebook-backup.json',
        ).saveTo(location.path);
        _notice = '备份文件已保存';
      }),
    ),
    button(
      '选择 JSON 文件导入',
      () => run(() async {
        final file = await openFile(
          acceptedTypeGroups: [
            const XTypeGroup(label: 'JSON', extensions: ['json']),
          ],
        );
        if (file != null) {
          _backup.text = await file.readAsString();
          _dirty = true;
        }
      }),
    ),
    button(
      '预览并确认恢复',
      () => run(() async {
        final archive = jsonDecode(_backup.text) as Map<String, dynamic>;
        final counts = archive.entries
            .where((e) => e.value is List)
            .map((e) => '${e.key}: ${(e.value as List).length}')
            .join('\n');
        if (!await confirm(
          '格式版本：${archive['format_version'] ?? archive['version']}\n$counts\n'
          '恢复将写入当前账号。已有数据处理由服务端校验；请先导出当前备份。确定恢复？',
        )) {
          return;
        }
        await request(
          '/backups/notebook/restore',
          method: 'POST',
          body: archive,
        );
        _dirty = false;
        _notice = '恢复成功，请刷新原有错题与笔记列表';
      }),
    ),
  ];
}
