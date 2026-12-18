import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'family_controller.dart';
import '../capture/image_capture_page.dart';
import 'family_coordination.dart';
import 'family_safety_page.dart';

class FamilyWorkspace extends StatefulWidget {
  const FamilyWorkspace({super.key, this.controller, this.embedded = false});
  final FamilyController? controller;
  final bool embedded;
  @override
  State<FamilyWorkspace> createState() => _FamilyWorkspaceState();
}

class _FamilyWorkspaceState extends State<FamilyWorkspace> {
  FamilyController? _model;
  final _fields = <String, TextEditingController>{};
  final _requested = <String>{'read_summary'};
  final _granted = <String>{};
  bool _declaration = false, _childDeclaration = false, _confirmed = false;
  String _relationship = 'parent';
  int? get _subject =>
      int.tryParse(m.drafts['capture:$_child:subject_id'] ?? '');
  String? _source;
  final _seenAcknowledgements = <String, int>{};
  int _draftGeneration = 0;
  String get _child => m.childId;
  FamilyController get m => _model!;
  TextEditingController field(String key) => _fields.putIfAbsent(
    key,
    () => TextEditingController(text: m.drafts[key]),
  );
  String text(String key) => field(key).text.trim();
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.controller != null && _model == null) {
      _model = widget.controller!..addListener(_changed);
      m.load();
    } else if (widget.controller == null) {
      final repository = AppScope.repositoryOf(context);
      final scope = repository.notebookScope;
      if (_model?.scope != scope && scope != null) {
        _model?.removeListener(_changed);
        _model?.dispose();
        for (final c in _fields.values) {
          c.clear();
        }
        _seenAcknowledgements.clear();
        _declaration = false;
        _childDeclaration = false;
        _confirmed = false;
        _granted.clear();
        _source = null;
        _model = FamilyController(
          scope: scope,
          currentScope: () => repository.notebookScope,
          send: (path, {method = 'GET', body}) => repository.notebookRequest(
            path,
            method: method,
            body: body,
            expectedScope: scope,
          ),
        )..addListener(_changed);
        m.load();
      }
    }
  }

  void _changed() {
    if (!mounted) return;
    for (final entry in m.acknowledged.entries) {
      if (_seenAcknowledgements[entry.key] == entry.value) continue;
      _seenAcknowledgements[entry.key] = entry.value;
      if (entry.key == 'child:') {
        field('nickname').clear();
        field('grade').clear();
        _childDeclaration = false;
      } else {
        for (final key in _fields.keys.where(
          (key) => key.startsWith('${entry.key}:'),
        )) {
          _fields[key]!.clear();
        }
        for (final entry in m.drafts.entries) {
          _fields.putIfAbsent(
            entry.key,
            () => TextEditingController(text: entry.value),
          );
        }
        if (entry.key == 'capture:${m.childId}') _source = null;
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    _model?.removeListener(_changed);
    if (widget.controller == null) _model?.dispose();
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Widget input(
    String key,
    String label, {
    bool enabled = true,
    int lines = 1,
  }) => TextField(
    controller: field(key),
    enabled: enabled && !m.busy,
    maxLines: lines,
    onChanged: (_) {
      m.saveField(key, field(key).text);
      if (key == 'code') {
        m.clearPreview();
        _granted.clear();
        _confirmed = false;
      }
      setState(() {});
    },
    decoration: InputDecoration(labelText: label),
  );
  Widget action(String label, VoidCallback onTap, {bool allowed = true}) =>
      OutlinedButton(
        onPressed: m.busy || !allowed ? null : onTap,
        child: Text(label),
      );
  Widget summary() {
    final overview = m.summary['overview'] as Map? ?? {};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('学习摘要（孩子本人学习记录 · 服务端统计）'),
        Text(
          '错题 ${overview['total_mistakes'] ?? '—'} · 已掌握 ${overview['mastered_count'] ?? '—'}',
        ),
        Text(
          '本周新增 ${overview['week_new_count'] ?? '—'} · 本周复习 ${overview['week_review_count'] ?? '—'}',
        ),
        Text('连续学习 ${overview['streak_days'] ?? '—'} 天'),
        const Text('不含私密笔记、完整错题正文、屏幕或浏览历史'),
      ],
    );
  }

  Widget checks(Set<String> selected, {Iterable<String>? allowed}) => Column(
    children: [
      for (final e in familyScopes.entries)
        if (allowed == null || allowed.contains(e.key))
          CheckboxListTile(
            title: Text(e.value),
            value: selected.contains(e.key),
            onChanged: m.busy
                ? null
                : (v) => setState(() {
                    if (v == true) {
                      selected.add(e.key);
                    } else {
                      selected.remove(e.key);
                    }
                  }),
          ),
    ],
  );
  Future<bool> confirm(String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('确认在线操作'),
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
  Future<void> invite() async {
    final model = m;
    final result = await model.createInvitation(_requested, _relationship);
    if (!mounted ||
        !identical(model, _model) ||
        !model.valid ||
        result == null) {
      return;
    }
    final code = result['code'] as String?;
    if (code == null) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('邀请码（仅此次显示）'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('请仅私下交给孩子；由其登录自己账号，预览并主动授权。此码不是法定监护证明。'),
            SelectableText(code),
            Text('到期：${result['expires_at'] ?? ''}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: code)),
            child: const Text('复制邀请码'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> sharing(Map<String, dynamic> relation) async {
    final model = m;
    final selected = Set<String>.from(
      relation['granted_scopes'] as List? ?? [],
    );
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('调整共享权限'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('仅孩子本人或托管档案创建者可调整。未授予屏幕、浏览记录或教师权限。'),
              for (final e in familyScopes.entries)
                CheckboxListTile(
                  title: Text(e.value),
                  value: selected.contains(e.key),
                  onChanged: (v) => update(() {
                    if (v == true) {
                      selected.add(e.key);
                    } else {
                      selected.remove(e.key);
                    }
                  }),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认共享'),
            ),
          ],
        ),
      ),
    );
    if (save == true && mounted && identical(model, _model) && model.valid) {
      await model.changeSharing(relation, selected);
    }
  }

  Future<void> revokeConfirmed(String path, String message) async {
    final model = m;
    if (await confirm(message) &&
        mounted &&
        identical(model, _model) &&
        model.valid) {
      await model.revoke(path);
    }
  }

  Future<void> abandonConfirmed(String kind) async {
    final model = m;
    final target = model.key(kind);
    if (await confirm('放弃此次待确认请求？服务端可能已保存。放弃仅解除本机重试锁定，不删除服务端数据；请先刷新检查再新增。') &&
        mounted &&
        identical(model, _model) &&
        model.valid) {
      await model.abandon(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_model == null || !m.valid) {
      return Scaffold(
        appBar: widget.embedded ? null : AppBar(title: const Text('家庭与家长')),
        body: const Text('账号已改变，请关闭后重新打开'),
      );
    }
    final account = m.scope.split('|').last;
    final captureKey = 'capture:$_child';
    final planKey = 'plan:$_child';
    final captureLocked = m.locked('capture');
    final planLocked = m.locked('plan');
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: widget.embedded ? 48 : null,
        title: widget.embedded ? null : const Text('家庭与家长'),
        actions: [
          IconButton(
            onPressed: m.busy ? null : m.load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('在线明确授权 · 自我声明 / 双方确认，不是法定监护认证。没有屏幕或浏览历史权限。'),
          if (m.busy) const LinearProgressIndicator(),
          if (m.error != null)
            Text(
              m.error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (m.notice.isNotEmpty) Text(m.notice),
          action(
            '修改我自己的独立账号密码',
            () => showDialog<void>(
              context: context,
              builder: (_) => FamilyCredentialChangeDialog(model: m),
            ),
          ),
          action(
            '本人恢复码 / 有界家庭争议与实际操作员处理',
            () => Navigator.push<void>(
              context,
              MaterialPageRoute(builder: (_) => FamilySafetyPage(model: m)),
            ),
          ),
          FamilyCoordination(
            key: ValueKey('${m.scope}|${m.childId}|$_draftGeneration'),
            model: m,
          ),
          action('清除本机家庭草稿与待确认请求', () async {
            if (await confirm('仅清除本机内容，服务端可能已保存；不会撤销共享或删除服务端记录。')) {
              await m.purgeDrafts();
              if (!mounted) return;
              setState(() => _draftGeneration++);
              for (final entry in _fields.entries) {
                if (m.durable(entry.key)) entry.value.clear();
              }
            }
          }),
          ExpansionTile(
            title: const Text('我收到的邀请与共享'),
            initiallyExpanded: true,
            children: [
              input('code', '粘贴邀请码（不保存）'),
              action('预览邀请', () async {
                _granted.clear();
                _confirmed = false;
                await m.previewCode(text('code'));
              }),
              if (m.preview.isNotEmpty) ...[
                Text('邀请人：${m.preview['parent_name']} · 自我声明，非监护认证'),
                checks(
                  _granted,
                  allowed: (m.preview['requested_scopes'] as List? ?? [])
                      .cast<String>(),
                ),
                CheckboxListTile(
                  value: _confirmed,
                  title: const Text('我主动确认仅共享所选权限'),
                  onChanged: (v) => setState(() => _confirmed = v == true),
                ),
                action('接受所选共享', () async {
                  final model = m;
                  await model.accept(_granted, _confirmed);
                  if (mounted &&
                      identical(model, _model) &&
                      model.valid &&
                      model.error == null) {
                    field('code').clear();
                  }
                }, allowed: _confirmed),
              ],
              for (final r in m.relationships)
                ListTile(
                  title: Text(
                    '${r['parent_name'] ?? '家长'} → ${r['nickname'] ?? r['child_name'] ?? '孩子'}',
                  ),
                  subtitle: Text(
                    '${r['status']} · 自我声明 / 双方确认\n${(r['granted_scopes'] as List? ?? []).map((s) => familyScopes[s] ?? s).join('、')}',
                  ),
                  trailing: r['status'] != 'active'
                      ? null
                      : PopupMenuButton<String>(
                          onSelected: (value) async {
                            if (value == 'edit') {
                              await sharing(r);
                            } else {
                              await revokeConfirmed(
                                '/family/relationships/${r['id']}',
                                '解除关系后家长访问立即结束，不会删除孩子的学习数据。',
                              );
                            }
                          },
                          itemBuilder: (_) => [
                            if (r['child_id'] == account ||
                                (r['managed_child'] == true &&
                                    r['parent_id'] == account))
                              const PopupMenuItem(
                                value: 'edit',
                                child: Text('调整共享'),
                              ),
                            const PopupMenuItem(
                              value: 'revoke',
                              child: Text('解除关系'),
                            ),
                          ],
                        ),
                ),
            ],
          ),
          if (m.profile['enabled'] != true)
            ExpansionTile(
              title: const Text('开启家长协助'),
              children: [
                input('parent_name', '家长称呼'),
                CheckboxListTile(
                  value: _declaration,
                  title: const Text('我声明为家长或监护人，并对协助行为负责（非法律核验）'),
                  onChanged: (v) => setState(() => _declaration = v == true),
                ),
                action(
                  '开启家长档案',
                  () => m.enable(text('parent_name'), _declaration),
                  allowed: _declaration,
                ),
              ],
            )
          else ...[
            Text('家长档案：${m.profile['display_name']} · 自我声明'),
            ExpansionTile(
              title: const Text('创建托管孩子档案（无需手机号）'),
              children: [
                const Text('这是独立的学习档案，暂不提供孩子独立登录或凭据。已有学生账号请使用邀请。'),
                input('nickname', '昵称', enabled: !m.locked('child')),
                input('grade', '年级 1–12', enabled: !m.locked('child')),
                CheckboxListTile(
                  value: _childDeclaration,
                  title: const Text('我声明对该托管孩子承担监护责任'),
                  onChanged: m.locked('child')
                      ? null
                      : (v) => setState(() => _childDeclaration = v == true),
                ),
                action(
                  m.locked('child') ? '按原内容重试创建' : '创建托管档案',
                  () => m.createChild(
                    text('nickname'),
                    int.tryParse(text('grade')) ?? 0,
                    _childDeclaration,
                  ),
                ),
                if (m.locked('child'))
                  action('放弃此次待确认创建', () => abandonConfirmed('child')),
              ],
            ),
            ExpansionTile(
              title: const Text('邀请已有学生账号'),
              children: [
                checks(_requested),
                DropdownButton<String>(
                  value: _relationship,
                  items: const [
                    DropdownMenuItem(value: 'parent', child: Text('家长')),
                    DropdownMenuItem(value: 'guardian', child: Text('监护人')),
                  ],
                  onChanged: (v) => setState(() => _relationship = v!),
                ),
                action('创建一次性邀请码', invite),
                for (final i in m.invitations)
                  ListTile(
                    title: Text('邀请 · ${i['status']}'),
                    subtitle: Text('到期 ${i['expires_at']}'),
                    trailing: action('撤销', () async {
                      await revokeConfirmed(
                        '/family/invitations/${i['id']}',
                        '撤销此邀请码？',
                      );
                    }, allowed: i['status'] == 'pending'),
                  ),
              ],
            ),
            const Text('选择协助对象（不会切换成孩子账号）'),
            for (final c in m.children)
              ListTile(
                selected: '${c['child_id']}' == _child,
                leading: Icon(
                  '${c['child_id']}' == _child
                      ? Icons.check_circle
                      : Icons.circle_outlined,
                ),
                title: Text('${c['nickname']} · ${c['grade']}年级'),
                onTap: () {
                  m.select(c);
                  _source = null;
                },
              ),
            if (m.child != null) ...[
              Text(
                '当前为家长协助孩子 ${m.child!['nickname']}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text('来源：家长协助 PARENT_ASSISTED；不会生成独立作答或掌握证据。'),
              action('查看学习摘要', m.loadSummary, allowed: m.can('read_summary')),
              if (m.summary.isNotEmpty) summary(),
              ExpansionTile(
                title: const Text('协助录入'),
                children: [
                  const Text(
                    '当前操作者是家长。先拍摄 / 相册 / 整页裁切，在家长命名空间审核 OCR，再选择发送给当前授权孩子。家长原题保留，不复制已有作答及个人笔记。发送必须联网。',
                  ),
                  action('拍照 / 相册 / 扫描 → 审核 → 选择发送给孩子', () async {
                    final model = m;
                    final child = model.childId;
                    await Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const ImageCapturePage(),
                      ),
                    );
                    if (!mounted ||
                        !identical(model, _model) ||
                        !model.valid ||
                        model.childId != child) {
                      return;
                    }
                    _source = null;
                    await model.loadSources('');
                  }, allowed: m.can('assist_capture') && !captureLocked),
                  action(
                    '加载学科',
                    () => m.run(() async {
                      if (widget.controller != null) return;
                      final model = m;
                      final selected = model.childId;
                      final catalog = await AppScope.repositoryOf(
                        context,
                      ).fetchCatalog();
                      if (!mounted ||
                          !identical(model, _model) ||
                          !model.valid ||
                          model.childId != selected) {
                        return;
                      }
                      model.subjects = [
                        for (final s in catalog.subjects)
                          {'id': s.id, 'name': s.name},
                      ];
                    }),
                    allowed: m.can('assist_capture'),
                  ),
                  DropdownButton<int>(
                    value:
                        m.subjects.any(
                          (s) => int.tryParse('${s['id']}') == _subject,
                        )
                        ? _subject
                        : null,
                    hint: const Text('选择学科'),
                    items: [
                      for (final s in m.subjects)
                        DropdownMenuItem(
                          value: int.tryParse('${s['id']}'),
                          child: Text('${s['name'] ?? s['id']}'),
                        ),
                    ],
                    onChanged: !m.can('assist_capture') || captureLocked
                        ? null
                        : (v) {
                            m.saveField('$captureKey:subject_id', '$v');
                            setState(() {});
                          },
                  ),
                  input(
                    '$captureKey:stem',
                    '题干文本',
                    lines: 3,
                    enabled: m.can('assist_capture') && !captureLocked,
                  ),
                  input(
                    '$captureKey:answer',
                    '正确答案（可选）',
                    enabled: m.can('assist_capture') && !captureLocked,
                  ),
                  action(
                    captureLocked ? '按原内容重试录入' : '协助录入文本',
                    () => m.capture({
                      'subject_id': _subject,
                      'content': {
                        'stem_text': text('$captureKey:stem'),
                        'answer': text('$captureKey:answer'),
                      },
                    }),
                    allowed:
                        m.can('assist_capture') &&
                        (captureLocked ||
                            (_subject != null &&
                                text('$captureKey:stem').isNotEmpty)),
                  ),
                  if (captureLocked)
                    action('放弃此次待确认录入', () => abandonConfirmed('capture')),
                  input('source_query', '搜索我的错题', enabled: !captureLocked),
                  action(
                    '从我的错题选择（含已拍摄图片）',
                    () => m.loadSources(text('source_query')),
                    allowed: m.can('assist_capture'),
                  ),
                  for (final s in m.sources)
                    ListTile(
                      selected: '${s['id']}' == _source,
                      leading: Icon(
                        '${s['id']}' == _source
                            ? Icons.check_circle
                            : Icons.circle_outlined,
                      ),
                      title: Text(
                        '${(s['content'] as Map?)?['stem_text'] ?? ''}'
                                .trim()
                                .isEmpty
                            ? '图片题 · ${s['created_at'] ?? '我的错题'}'
                            : '${(s['content'] as Map)['stem_text']}',
                      ),
                      subtitle: Text(
                        '家长自己的题 · 图片 ${(s['content'] as Map?)?['images'] is List ? ((s['content'] as Map)['images'] as List).length : 0} 张',
                      ),
                      onTap: captureLocked
                          ? null
                          : () => setState(() => _source = '${s['id']}'),
                    ),
                  action(
                    '复制选中错题及图片给孩子',
                    () => m.capture({'source_mistake_id': _source}),
                    allowed:
                        m.can('assist_capture') &&
                        !captureLocked &&
                        _source != null,
                  ),
                ],
              ),
              ExpansionTile(
                title: const Text('安排学习计划'),
                children: [
                  const Text('仅安排 / 查看，不能替孩子标记完成或掌握。使用孩子自己的已确认知识点与题目。'),
                  action('查看孩子计划', m.loadPlans, allowed: m.can('manage_plans')),
                  for (final p in m.plans)
                    ListTile(
                      title: Text('${p['name']}'),
                      subtitle: Text(
                        '考试 ${p['exam_date']} · 每日 ${p['minutes_per_day']} 分钟 · ${(p['tasks'] as List? ?? []).length}项任务\n${(p['warnings'] as List? ?? []).join('、')}',
                      ),
                    ),
                  input(
                    '$planKey:name',
                    '计划名称',
                    enabled: !planLocked && m.can('manage_plans'),
                  ),
                  input(
                    '$planKey:date',
                    '考试日期 YYYY-MM-DD',
                    enabled: !planLocked && m.can('manage_plans'),
                  ),
                  input(
                    '$planKey:zone',
                    'IANA 时区（如 Asia/Shanghai）',
                    enabled: !planLocked && m.can('manage_plans'),
                  ),
                  input(
                    '$planKey:minutes',
                    '每天分钟数（5–240）',
                    enabled: !planLocked && m.can('manage_plans'),
                  ),
                  action(
                    planLocked ? '按原内容重试计划' : '创建孩子计划',
                    () => m.plan({
                      'name': text('$planKey:name'),
                      'exam_date': text('$planKey:date'),
                      'time_zone': text('$planKey:zone').isEmpty
                          ? 'Asia/Shanghai'
                          : text('$planKey:zone'),
                      'minutes_per_day':
                          int.tryParse(text('$planKey:minutes')) ?? 0,
                    }),
                    allowed: m.can('manage_plans'),
                  ),
                  if (planLocked)
                    action('放弃此次待确认计划', () => abandonConfirmed('plan')),
                ],
              ),
            ],
          ],
          ExpansionTile(
            title: const Text('协助操作历史（谁协助了谁）'),
            children: [
              for (final a in m.audit)
                ListTile(
                  title: Text(
                    '${a['actor_name']} · ${a['action']} · ${a['status']}',
                  ),
                  subtitle: Text(
                    '孩子 ${a['child_id']} · ${a['created_at']}\n不含屏幕截图或浏览历史',
                  ),
                ),
            ],
          ),
          const Text(
            '录入、计划、陪伴和提议草稿及失败请求按账号、环境和孩子保存；仅手动在线重试，不后台重放。邀请码、交接码、密码与同意确认不保存。',
          ),
        ],
      ),
    );
  }
}
