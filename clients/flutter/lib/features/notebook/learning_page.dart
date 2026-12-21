import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'learning_store.dart';
import 'analytics_session.dart';
import 'analytics_page.dart';
import 'focus_page.dart';
import 'material_speech.dart';
import 'material_events.dart';
import 'assisted_learning_page.dart';
import '../../data/auth/device_id_store.dart';
import '../../shared/app_controller.dart';
import 'notebook_workspace.dart';
import '../family/family_coordination.dart';
import '../review/review_page.dart';
import '../practice/practice_answer_page.dart';
import '../classes/my_assignments_page.dart';

class LearningPage extends StatefulWidget {
  const LearningPage({
    super.key,
    required this.store,
    required this.send,
    required this.sameAccount,
    this.uploadImage,
    this.mistakeId,
    this.initialTab = 'papers',
    this.embedded = false,
  });
  final LearningStore store;
  final LearningSend send;
  final Future<bool> Function() sameAccount;
  final Future<String> Function(Uint8List, String)? uploadImage;
  final String? mistakeId;
  final String initialTab;
  final bool embedded;
  @override
  State<LearningPage> createState() => _LearningPageState();
}

class _LearningPageState extends State<LearningPage>
    with WidgetsBindingObserver {
  final fields = <String, String>{};
  late String tab = widget.initialTab;
  Map<String, dynamic> data = {};
  String? error;
  bool busy = false;
  bool revealed = false;
  int count = 1;
  bool canReview = false;
  MaterialEvents? materialEvents;
  String lastPath = '';
  List<Map<String, dynamic>> knownClasses = [], knownTeachers = [];
  Map<String, dynamic>? pendingShare;
  String get key => 'learning:${widget.mistakeId ?? "all"}';
  String v(String key, [String fallback = '']) => fields[key] ?? fallback;
  String id(String key) => fields.putIfAbsent(key, () => const Uuid().v4());
  num number(String key, [num fallback = 0]) => num.parse(v(key, '$fallback'));
  bool flag(String key, [bool fallback = false]) =>
      v(key, '$fallback') == 'true';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SecureDeviceIdStore()
        .getOrCreate()
        .then((device) {
          if (mounted) {
            materialEvents = MaterialEvents(
              widget.send,
              widget.sameAccount,
              device,
            );
          }
        })
        .catchError((Object _) {});
    final saved = widget.store.drafts[key]?['fields'] as Map?;
    if (saved != null) {
      fields.addAll(saved.map((k, v) => MapEntry('$k', '$v')));
      fields.remove('share_confirm');
      count = int.tryParse(v('_count', '1')) ?? 1;
      tab = v('_tab', 'papers');
    }
    fields.putIfAbsent('mistake_id', () => widget.mistakeId ?? '');
    _resume();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    materialEvents?.clear();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _resume();
  }

  void _resume() {
    if (widget.store.pending.isEmpty) return;
    run(() async {
      await widget.store.prepareAutomaticRetry();
      await widget.store.replay(widget.send, widget.sameAccount);
    });
  }

  Future<void> persist() => widget.store.saveDraft(key, {
    ...Map<String, String>.from(fields)..remove('share_confirm'),
    '_count': '$count',
    '_tab': tab,
  });
  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      error = '$e';
    }
    if (mounted) {
      setState(() {
        busy = false;
      });
    }
  }

  Future<void> load(String path) async {
    if (!await widget.sameAccount()) throw StateError('账号已改变，请重新打开工作区');
    data = await widget.send(path, method: 'GET');
    lastPath = path;
    if (data.containsKey('can_review')) {
      canReview = data['can_review'] == true;
    }
    revealed = false;
  }

  List<Map<String, dynamic>> rows([String name = 'items']) =>
      (data[name] as List? ?? [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
  Future<void> online(
    String path,
    Map<String, dynamic>? body, [
    String method = 'POST',
  ]) async {
    if (!await widget.sameAccount()) throw StateError('账号已改变，请重新打开');
    data = await widget.send(path, method: method, body: body);
  }

  Future<void> openTask(Map<String, dynamic> task) async {
    final resource = '${task['resource_id']}';
    if (task['kind'] == 'self_check') {
      tab = 'checks';
      fields['check_id'] = resource;
      await load('/learning/checks/$resource');
      await persist();
      return;
    }
    if (task['kind'] == 'study') {
      if (mounted) {
        await Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) =>
                NotebookWorkspace(initialPlanId: resource, store: widget.store),
          ),
        );
      }
      return;
    }
    final path = '${task['action_path'] ?? ''}';
    if (path.startsWith('/learning/')) {
      final segment = path.split('?').first.split('/');
      final kind = segment.length > 2 ? segment[2] : '';
      if (['papers', 'works', 'checks', 'materials'].contains(kind)) {
        tab = kind;
        if (segment.length > 3) {
          fields[{
                'papers': 'paper_edit_id',
                'works': 'work_id',
                'checks': 'check_id',
                'materials': 'material_edit_id',
              }[kind]!] =
              segment[3];
        }
      }
      await load(path);
    } else {
      final Widget destination;
      if (task['kind'] == 'review') {
        destination = const ReviewPage();
      } else if (task['kind'] == 'practice') {
        destination = PracticeAnswerPage(setId: resource);
      } else if (task['kind'] == 'assignment') {
        destination = const MyAssignmentsPage();
      } else {
        throw StateError('请在笔记工作区打开资源 ${task['resource_id']}（$path）');
      }
      if (mounted) {
        await Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => destination),
        );
      }
    }
    await persist();
  }

  List<Widget> daily() => [
    const Text('今天先做什么？预算是安排建议，不代表掌握度。证据不足与不确定性来自真实记录。'),
    input(
      'daily_date',
      '日期 YYYY-MM-DD',
      fallback: DateTime.now().toIso8601String().substring(0, 10),
    ),
    input('daily_zone', 'IANA 时区', fallback: 'Asia/Shanghai'),
    input('daily_minutes', '今天可用分钟', fallback: '30'),
    action(
      '读取今日收件箱',
      () => load(
        '/learning/daily?date=${Uri.encodeQueryComponent(v('daily_date', DateTime.now().toIso8601String().substring(0, 10)))}&time_zone=${Uri.encodeQueryComponent(v('daily_zone', 'Asia/Shanghai'))}&minutes=${number('daily_minutes', 30)}',
      ),
    ),
    if (data.containsKey('budget_minutes'))
      Text(
        '预算 ${data['budget_minutes']} 分钟 · 已安排 ${data['scheduled_minutes']} 分钟',
      ),
    for (final t in rows('tasks'))
      Card(
        child: ListTile(
          title: Text('${t['title']} · ${t['estimated_minutes']}分钟'),
          subtitle: Text('${t['reason']}\n依据：${t['evidence_basis']}'),
          trailing: const Icon(Icons.arrow_forward),
          onTap: busy ? null : () => run(() => openTask(t)),
        ),
      ),
    if (data['overflow'] is List && (data['overflow'] as List).isNotEmpty)
      const Text('超出预算的任务保留到下次，不要求赶完。'),
    choice('progress_days', '进展范围', ['7', '30', '90'], '7'),
    input('progress_subject', '学科 ID（可选）'),
    action(
      '查看真实进展',
      () => load(
        '/learning/progress?days=${v('progress_days', '7')}${v('progress_subject').isEmpty ? '' : '&subject_id=${v('progress_subject')}'}',
      ),
    ),
    action('查看诊断与解释性建议', () => load('/learning/diagnosis')),
    ...familyReport(
      Map<String, dynamic>.from(data)
        ..remove('tasks')
        ..remove('items'),
    ),
    action('查看家长计划提议', () => load('/learning/plan-proposals')),
    for (final p in rows())
      if (p['settings'] is Map)
        Card(
          child: Column(
            children: [
              ListTile(
                title: Text(
                  '${(p['settings'] as Map)['name']} · ${p['state']}',
                ),
                subtitle: Text(
                  '${p['note'] ?? ''}\n提议版本 ${p['updated_at']}\n原计划版本 ${p['base_updated_at'] ?? '新计划'}',
                ),
              ),
              ...familyReport(Map<String, dynamic>.from(p['settings'] as Map)),
              if (p['state'] == 'pending')
                Row(
                  children: [
                    for (final decision in ['accept', 'reject'])
                      action(
                        decision == 'accept' ? '接受此版本' : '拒绝此版本',
                        () => write(
                          '/learning/plan-proposals/${p['id']}/respond',
                          {
                            'decision': decision,
                            'base_updated_at': p['updated_at'],
                          },
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
  ];

  List<Widget> teacherSharing() => [
    const Text('仅明确选择的作答共享给实际同班在职教师；不开放整个账号。身份由服务端校验，不把自评或导入反馈标成教师反馈。'),
    input('share_work', '要共享的作答 UUID', fallback: v('work_id')),
    input('share_teacher', '教师账号 UUID（从真实班级确认）'),
    input('share_class', '所在班级 UUID'),
    action('从我的真实班级选择', () async {
      if (!await widget.sameAccount()) throw StateError('账号已改变');
      final result = await widget.send('/classes', method: 'GET');
      knownClasses = (result['items'] as List? ?? [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((e) => e['archived'] != true)
          .toList();
    }),
    for (final item in knownClasses)
      action('选择班级 ${item['name']}', () async {
        fields['share_class'] = '${item['id']}';
        fields.remove('share_teacher');
        fields.remove('share_confirm');
        knownTeachers = [];
        final result = await widget.send(
          '/classes/${item['id']}/members?role=teacher',
          method: 'GET',
        );
        knownTeachers = (result['items'] as List? ?? [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .where((e) => e['role'] == 'teacher')
            .toList();
        await persist();
      }),
    for (final item in knownTeachers)
      action('选择班级教师 ${item['nickname'] ?? item['user_id']}', () async {
        fields['share_teacher'] = '${item['user_id']}';
        fields.remove('share_confirm');
        await persist();
      }),
    const Text('若成员名单不可见，可填入已从真实班级确认的账号与班级 UUID；仍需服务端校验。'),
    toggle('share_confirm', '我主动同意仅共享此作答给所选班级教师'),
    action('明确共享此作答', () async {
      if (pendingShare == null && !flag('share_confirm')) {
        throw StateError('请主动确认此次共享');
      }
      pendingShare ??= {
        'id': id('teacher_share_id'),
        'work_id': v('share_work', v('work_id')),
        'teacher_id': v('share_teacher'),
        'class_id': v('share_class'),
      };
      await online('/learning/teacher-shares', pendingShare);
      pendingShare = null;
      fields.remove('teacher_share_id');
      fields.remove('share_confirm');
      await persist();
    }),
    if (pendingShare != null) ...[
      const Text('共享请求尚未确认，重试将发送原 UUID 和原目标。切换目标前请明确放弃；服务端可能已保存。'),
      action('明确放弃本页待确认共享（不撤销服务端）', () async {
        pendingShare = null;
        fields.remove('teacher_share_id');
        fields.remove('share_confirm');
        await persist();
      }),
    ],
    action('刷新我的共享', () => load('/learning/teacher-shares')),
    for (final share in rows())
      if (share.containsKey('teacher_id'))
        ListTile(
          title: Text('作答 ${share['work_id']} → 教师 ${share['teacher_id']}'),
          subtitle: Text(
            '班级 ${share['class_id']} · ${share['revoked'] == true ? '已撤销' : '选定作答共享'}',
          ),
          trailing: TextButton(
            onPressed: busy || share['revoked'] == true
                ? null
                : () => run(() async {
                    await online(
                      '/learning/teacher-shares/${share['id']}',
                      null,
                      'DELETE',
                    );
                    await load('/learning/teacher-shares');
                  }),
            child: const Text('撤销并刷新'),
          ),
        ),
    action('教师：刷新获授权的作答', () => load('/learning/teacher-reviews')),
    for (final share in rows())
      if (share.containsKey('teacher_role'))
        ListTile(
          title: Text('学生 ${share['learner_id']} · 班级 ${share['class_id']}'),
          subtitle: Text('真实成员角色 ${share['teacher_role']} · 仅选定作答'),
          onTap: () => run(() async {
            fields['teacher_review_id'] = '${share['id']}';
            await load('/learning/teacher-reviews/${share['id']}');
            await persist();
          }),
        ),
    if (data['work'] is Map) ...[
      const Text('学生明确共享的作答'),
      Text('${(data['work'] as Map)['answer'] ?? ''}'),
      for (final s
          in ((data['work'] as Map)['steps'] as List? ?? []).whereType<Map>())
        Text('${s['id']}: ${s['text'] ?? s['answer'] ?? ''}'),
    ],
    for (final f in rows('feedback'))
      Text(
        '${f['comment']} · 来源 ${f['source']} · 操作者 ${f['author_id'] ?? f['actor_id']}',
      ),
    input('teacher_review_id', '已授权共享 UUID'),
    input('teacher_step', '步骤 UUID（可选）'),
    input('teacher_comment', '教师反馈', lines: 3),
    input('teacher_earned', '得分（可选）'),
    input('teacher_max', '满分（可选）'),
    action('教师：发送真实评阅反馈', () async {
      await write(
        '/learning/teacher-reviews/${v('teacher_review_id')}/feedback',
        {
          'feedback_id': id('teacher_feedback_id'),
          'comment': v('teacher_comment'),
          if (v('teacher_step').isNotEmpty) 'step_id': v('teacher_step'),
          if (v('teacher_earned').isNotEmpty)
            'earned_score': number('teacher_earned'),
          if (v('teacher_max').isNotEmpty) 'max_score': number('teacher_max'),
        },
      );
      fields.remove('teacher_feedback_id');
      await persist();
      await load('/learning/teacher-reviews/${v('teacher_review_id')}');
    }),
  ];

  Map<String, dynamic> contentBody() => {
    'id': v('content_edit_id').isEmpty
        ? id('content_new_id')
        : v('content_edit_id'),
    'kp_id': number('content_kp_id'),
    for (final k in [
      'title',
      'explanation',
      'worked_example',
      'practice_prompt',
      'practice_answer',
      'source_title',
      'license',
      'change_note',
    ])
      k: v('content_$k', k == 'license' ? 'original' : ''),
    if (v('content_source_url').isNotEmpty)
      'source_url': v('content_source_url'),
    if (v('content_edit_id').isNotEmpty)
      'base_revision': number('content_revision'),
  };
  List<Widget> governance() => [
    const Text('内容治理：只展示实际草稿、审核与发布情况，不保证教材完整或教师资质。许可为作者声明，不代表版权已自动核验。'),
    input('content_kp_id', '知识点 ID'),
    choice(
      'content_scope',
      '内容范围',
      canReview ? ['published', 'mine', 'review'] : ['published', 'mine'],
      'mine',
    ),
    action(
      '读取内容 / 个人草稿',
      () => load(
        '/knowledge/content?scope=${v('content_scope', 'mine')}${v('content_kp_id').isEmpty ? '' : '&kp_id=${v('content_kp_id')}'}',
      ),
    ),
    if (canReview)
      action('审核员：读取待审内容', () => load('/knowledge/content?scope=review')),
    for (final item in rows())
      if (item.containsKey('revision') && item['id'] != null)
        ListTile(
          title: Text('${item['title']} · ${item['status'] ?? item['state']}'),
          subtitle: Text('版本 ${item['revision']} · 作者 ${item['author_id']}'),
          onTap: () => setState(() {
            fields['content_edit_id'] = '${item['id']}';
            fields['content_revision'] = '${item['revision']}';
            fields['content_author_id'] = '${item['author_id'] ?? ''}';
            for (final k in [
              'kp_id',
              'title',
              'explanation',
              'worked_example',
              'practice_prompt',
              'practice_answer',
              'source_title',
              'source_url',
              'license',
              'change_note',
            ]) {
              fields['content_$k'] = '${item[k] ?? ''}';
            }
            persist();
          }),
        ),
    action('开始新草稿（保留已排队请求）', () async {
      fields.removeWhere(
        (k, _) =>
            k.startsWith('content_') &&
            !['content_kp_id', 'content_scope'].contains(k),
      );
      await persist();
    }),
    for (final entry in {
      'title': '标题',
      'explanation': '解释',
      'worked_example': '例题讲解',
      'practice_prompt': '练习题',
      'practice_answer': '练习参考答案',
      'source_title': '来源标题',
      'source_url': '来源 URL（可选）',
      'change_note': '修改说明',
    }.entries)
      input(
        'content_${entry.key}',
        entry.value,
        lines:
            [
              'explanation',
              'worked_example',
              'practice_prompt',
            ].contains(entry.key)
            ? 3
            : 1,
      ),
    choice('content_license', '声明许可', [
      'original',
      'cc_by',
      'cc_by_sa',
      'permission',
      'public_domain',
      'reference_only',
    ], 'original'),
    if (v('content_edit_id').isNotEmpty)
      Text('当前草稿 ${v('content_edit_id')} · 基础版本 ${v('content_revision')}'),
    action('保存草稿（保留版本冲突）', () async {
      await write(
        '/knowledge/content${v('content_edit_id').isEmpty ? '' : '/${v('content_edit_id')}'}',
        contentBody(),
        method: v('content_edit_id').isEmpty ? 'POST' : 'PUT',
      );
      fields['content_edit_id'] = '${data['id'] ?? v('content_edit_id')}';
      fields['content_revision'] =
          '${data['revision'] ?? v('content_revision')}';
      await persist();
    }),
    if (v('content_edit_id').isNotEmpty) ...[
      action(
        '提交审核',
        () => write('/knowledge/content/${v('content_edit_id')}/submit', {
          'base_revision': number('content_revision'),
        }),
      ),
      action(
        '查看版本历史',
        () => load('/knowledge/content/${v('content_edit_id')}/history'),
      ),
      if (canReview &&
          v('content_author_id') != widget.store.scope.split('|').last) ...[
        input('content_review_comment', '审核说明'),
        for (final decision in ['approve', 'request_changes'])
          action(
            decision == 'approve' ? '审核通过（不可自审）' : '请求修改',
            () => write('/knowledge/content/${v('content_edit_id')}/review', {
              'base_revision': number('content_revision'),
              'decision': decision,
              'comment': v('content_review_comment'),
            }),
          ),
        action(
          '发布（不可发布自己的内容）',
          () => write('/knowledge/content/${v('content_edit_id')}/publish', {
            'base_revision': number('content_revision'),
          }),
        ),
        input('content_target_revision', '回滚目标版本'),
        input('content_rollback_reason', '回滚原因'),
        action(
          '回滚到指定版本',
          () => write('/knowledge/content/${v('content_edit_id')}/rollback', {
            'base_revision': number('content_revision'),
            'target_revision': number('content_target_revision'),
            'reason': v('content_rollback_reason'),
          }),
        ),
      ],
      if (canReview ||
          v('content_author_id') == widget.store.scope.split('|').last) ...[
        input('content_withdraw_reason', '撤回公开内容的原因'),
        action(
          '撤回公开课程（历史保留，重发须重新审核）',
          () => write('/knowledge/content/${v('content_edit_id')}/withdraw', {
            'base_revision': number('content_revision'),
            'reason': v('content_withdraw_reason'),
          }),
        ),
      ],
    ],
    input('coverage_curriculum', '课程 ID（可选）'),
    input('coverage_stage', '学段（可选）'),
    action(
      '读取真实覆盖与缺口',
      () => load(
        '/knowledge/coverage?curriculum_id=${Uri.encodeQueryComponent(v('coverage_curriculum'))}&stage=${Uri.encodeQueryComponent(v('coverage_stage'))}',
      ),
    ),
    input('content_issue_reason', '报告内容问题 / 更正原因', lines: 2),
    action(
      '报告更正',
      () => write('/knowledge/content/issues', {
        'id': id('content_issue_id'),
        'reason': v('content_issue_reason'),
        if (v('content_edit_id').isNotEmpty) 'content_id': v('content_edit_id'),
        if (v('content_edit_id').isEmpty && v('content_kp_id').isNotEmpty)
          'kp_id': number('content_kp_id'),
      }),
    ),
    action('查看内容问题', () => load('/knowledge/content/issues')),
    for (final item in rows())
      if (item.containsKey('reason'))
        ListTile(
          title: Text('${item['reason']} · ${item['status']}'),
          subtitle: Text('${item['response'] ?? ''} · ${item['updated_at']}'),
          onTap: canReview
              ? () => setState(() {
                  fields['issue_id'] = '${item['id']}';
                  fields['issue_base'] = '${item['updated_at']}';
                })
              : null,
        ),
    if (canReview) ...[
      choice('issue_status', '问题处理', ['open', 'resolved', 'dismissed'], 'open'),
      input('issue_response', '处理答复'),
      action(
        '审核员：保存问题处理',
        () => write('/knowledge/content/issues/${v('issue_id')}', {
          'base_updated_at': v('issue_base'),
          'status': v('issue_status', 'open'),
          'response': v('issue_response'),
        }, method: 'PUT'),
      ),
    ],
    ...familyReport(data),
  ];

  Future<void> write(
    String path,
    Map<String, dynamic> body, {
    String method = 'POST',
  }) async {
    await persist();
    final mutation = await widget.store.enqueue(key, path, method, body);
    final response = await widget.store.replay(
      widget.send,
      widget.sameAccount,
      limit: 20,
    );
    if (widget.store.pending.any((e) => e['id'] == mutation)) {
      throw StateError('已保存待发送；前序失败/冲突需先处理，勿重复创建。');
    }
    data = response ?? {};
    if (path == '/learning/papers' || path.startsWith('/learning/papers/')) {
      fields['paper_edit_id'] = '${data['id'] ?? v('paper_edit_id')}';
      fields['paper_base'] = '${data['updated_at'] ?? v('paper_base')}';
      fields.remove('paper_new_id');
    } else if (path == '/learning/works') {
      fields['work_id'] = '${data['id'] ?? v('work_new_id')}';
      fields.remove('work_new_id');
      fields.removeWhere((k, _) => k.startsWith('step_'));
    } else if (path.endsWith('/feedback')) {
      fields.remove('feedback_id');
    } else if (path.endsWith('/review-requests')) {
      fields.remove('request_id');
    } else if (path == '/learning/checks') {
      fields['check_id'] = '${data['id'] ?? v('check_new_id')}';
      fields.remove('check_new_id');
    } else if (path.startsWith('/learning/materials')) {
      fields['material_edit_id'] = '${data['id'] ?? v('material_edit_id')}';
      fields['material_base'] = '${data['updated_at'] ?? v('material_base')}';
      fields.remove('material_new_id');
      if (data.containsKey('completed')) {
        fields['material_completed'] = '${data['completed'] == true}';
      } else if (path.endsWith('/complete')) {
        fields['material_completed'] = 'true';
      }
    } else if (path.startsWith('/knowledge/content') &&
        !path.startsWith('/knowledge/content/issues') &&
        data['revision'] != null) {
      fields['content_edit_id'] = '${data['id'] ?? v('content_edit_id')}';
      fields['content_revision'] = '${data['revision']}';
      if (data['author_id'] != null) {
        fields['content_author_id'] = '${data['author_id']}';
      }
    }
    await persist();
  }

  Widget input(
    String key,
    String label, {
    int lines = 1,
    String fallback = '',
  }) => TextFormField(
    key: ValueKey('$tab:$key:${v(key, fallback)}:editor'),
    initialValue: v(key, fallback),
    maxLines: lines,
    decoration: InputDecoration(
      labelText: label,
      border: const OutlineInputBorder(),
    ),
    onChanged: (value) {
      fields[key] = value;
      if (key.startsWith('share_')) fields.remove('share_confirm');
      persist();
    },
  );
  Widget choice(
    String key,
    String label,
    List<String> options,
    String fallback,
  ) => DropdownButtonFormField<String>(
    initialValue: v(key, fallback),
    decoration: InputDecoration(labelText: label),
    items: options
        .map((e) => DropdownMenuItem(value: e, child: Text(e)))
        .toList(),
    onChanged: (value) {
      setState(() {
        fields[key] = value!;
      });
      persist();
    },
  );
  Widget toggle(String key, String label, [bool fallback = false]) =>
      SwitchListTile(
        title: Text(label),
        value: flag(key, fallback),
        onChanged: (value) {
          setState(() {
            fields[key] = '$value';
          });
          persist();
        },
      );
  Widget action(String label, Future<void> Function() f) =>
      OutlinedButton(onPressed: busy ? null : () => run(f), child: Text(label));
  List<Map<String, dynamic>> get items => (data['items'] as List? ?? [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();
  List<Map<String, dynamic>> questions() => List.generate(count, (i) {
    final p = 'q$i';
    return {
      'id': id('${p}_id'),
      'number': v('${p}_number', '${i + 1}'),
      'stem_text': v('${p}_stem'),
      'material': v('${p}_material'),
      'images': jsonDecode(v('${p}_images', '[]')),
      'max_score': number('${p}_max'),
      'earned_score': v('${p}_earned').isEmpty ? null : number('${p}_earned'),
      'answer': v('${p}_answer'),
      'analysis': v('${p}_analysis'),
      'original_location': v('${p}_location'),
      'omitted': flag('${p}_omitted'),
      if (v('${p}_mistake').isNotEmpty) 'mistake_id': v('${p}_mistake'),
    };
  });
  Future<void> openPaper(String paperId) async {
    await load('/learning/papers/$paperId');
    fields['paper_edit_id'] = paperId;
    for (final k in [
      'name',
      'subject_id',
      'kind',
      'occurred_on',
      'source_title',
      'materials',
    ]) {
      fields['paper_$k'] = '${data[k] ?? ''}';
    }
    fields['paper_base'] = '${data['updated_at'] ?? ''}';
    fields['paper_images'] = jsonEncode(data['images'] ?? []);
    final qs = data['questions'] as List? ?? [];
    count = qs.length;
    for (var i = 0; i < qs.length; i++) {
      final q = qs[i] as Map;
      fields['q${i}_images'] = jsonEncode(q['images'] ?? []);
      for (final e in {
        'id': 'id',
        'number': 'number',
        'stem': 'stem_text',
        'material': 'material',
        'max': 'max_score',
        'earned': 'earned_score',
        'answer': 'answer',
        'analysis': 'analysis',
        'location': 'original_location',
        'omitted': 'omitted',
        'mistake': 'mistake_id',
      }.entries) {
        fields['q${i}_${e.key}'] = '${q[e.value] ?? ''}';
      }
    }
    await persist();
  }

  List<Widget> paper() => [
    action('读取整卷 / 作业列表', () => load('/learning/papers')),
    for (final item in items)
      action(
        '打开 ${item['name']} · ${item['occurred_on']}',
        () => openPaper('${item['id']}'),
      ),
    input('paper_name', '整卷 / 作业名称'),
    input('paper_subject_id', '学科 ID', fallback: '1'),
    choice('paper_kind', '类型', ['homework', 'exam'], 'homework'),
    input(
      'paper_occurred_on',
      '日期 YYYY-MM-DD',
      fallback: DateTime.now().toIso8601String().substring(0, 10),
    ),
    input('paper_source_title', '来源'),
    input('paper_materials', '全卷共享材料', lines: 3),
    Text(
      '共 $count 题 · 未录入题干 ${List.generate(count, (i) => i).where((i) => v('q${i}_stem').isEmpty).length} · '
      '未登记得分 ${List.generate(count, (i) => i).where((i) => v('q${i}_earned').isEmpty).length}。正确题与漏答题均保留，不自动生成错题。',
    ),
    for (var i = 0; i < count; i++) ...[
      Text('第 ${i + 1} 题'),
      input('q${i}_number', '题号', fallback: '${i + 1}'),
      input('q${i}_stem', '题干', lines: 3),
      input('q${i}_material', '本题材料', lines: 2),
      input('q${i}_max', '满分', fallback: '0'),
      input('q${i}_earned', '得分（空白=尚未评分）'),
      input('q${i}_answer', '原作答 / 正确题作答', lines: 2),
      input('q${i}_analysis', '分析', lines: 2),
      input('q${i}_location', '原卷位置'),
      input('q${i}_mistake', '关联本人已有错题 UUID（可空）'),
      toggle('q${i}_omitted', '此题漏答'),
    ],
    action('添加一题', () async {
      count++;
      await persist();
    }),
    action(
      v('paper_edit_id').isEmpty ? '保存整卷（可离线待发送）' : '更新整卷（版本冲突不覆盖）',
      () async {
        final edit = v('paper_edit_id');
        await write('/learning/papers${edit.isEmpty ? "" : "/$edit"}', {
          'id': edit.isEmpty ? id('paper_new_id') : edit,
          'name': v('paper_name'),
          'subject_id': number('paper_subject_id', 1),
          'kind': v('paper_kind', 'homework'),
          'occurred_on': v(
            'paper_occurred_on',
            DateTime.now().toIso8601String().substring(0, 10),
          ),
          'source_title': v('paper_source_title'),
          'materials': v('paper_materials'),
          'images': jsonDecode(v('paper_images', '[]')),
          'questions': questions(),
          if (edit.isNotEmpty) 'base_updated_at': v('paper_base'),
        }, method: edit.isEmpty ? 'POST' : 'PUT');
      },
    ),
    action('新建另一份整卷（保留本页输入）', () async {
      fields.remove('paper_edit_id');
      fields.remove('paper_new_id');
      fields.removeWhere((k, _) => RegExp(r'^q\d+_id$').hasMatch(k));
      await persist();
    }),
  ];
  List<Widget> work() => [
    action('开始下一次作答（保留待发送历史）', () async {
      fields.remove('work_new_id');
      fields.removeWhere((k, _) => k.startsWith('step_'));
      await persist();
    }),
    input('mistake_id', '关联错题 UUID（从错题详情自动填入）'),
    input('work_paper', '或整卷 UUID'),
    input('work_question', '整卷题目 UUID'),
    input('work_answer', '本次最终作答', lines: 3),
    choice('work_status', '作答状态：猜对也选 guessed；不会选 unable', [
      'answered',
      'guessed',
      'uncertain',
      'unable',
      'slow',
    ], 'uncertain'),
    input('work_confidence', '信心 0–100', fallback: '0'),
    input('work_duration', '耗时秒 0–86400', fallback: '0'),
    toggle('work_independent', '独立作答', true),
    toggle('work_hints', '使用提示'),
    input('work_steps', '分步过程（每行一步，保留原始历史）', lines: 5),
    input('work_images', '每步已上传图片对象引用（每行一个，可空；不是 OCR）', lines: 2),
    input('work_upload_step', '为第几步添加图片', fallback: '1'),
    action('选择步骤图片（复制到本机草稿，≤5 MB）', () async {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: '图片',
            extensions: ['jpg', 'jpeg', 'png', 'webp', 'heic'],
          ),
        ],
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (bytes.length > 5 * 1024 * 1024) {
        throw const FormatException('图片不能超过 5 MB');
      }
      fields['work_upload_base64'] = base64Encode(bytes);
      fields['work_upload_ext'] = file.name.split('.').last.toLowerCase();
      await persist();
    }),
    if (v('work_upload_base64').isNotEmpty) ...[
      const Text('已选择图片并保存在本机草稿；二进制不会自动进入待发送队列。'),
      action('明确上传选择图片 / 在线重试', () async {
        final upload = widget.uploadImage;
        if (upload == null || !await widget.sameAccount()) {
          throw StateError('请登录并联网上传');
        }
        final step = int.parse(v('work_upload_step', '1')) - 1;
        if (step < 0 || step > 99) throw const FormatException('步骤范围 1–100');
        final object = await upload(
          base64Decode(v('work_upload_base64')),
          v('work_upload_ext'),
        );
        final lines = v('work_images').split('\n');
        while (lines.length <= step) {
          lines.add('');
        }
        lines[step] = object;
        fields['work_images'] = lines.join('\n');
        fields.remove('work_upload_base64');
        await persist();
      }),
    ],
    action('追加本次作答历史', () async {
      final lines = v('work_steps').split('\n');
      final images = v('work_images').split('\n');
      final stepCount = lines.length > images.length
          ? lines.length
          : images.length;
      await write('/learning/works', {
        'id': id('work_new_id'),
        if (v('work_paper').isEmpty)
          'mistake_id': v('mistake_id')
        else ...{
          'paper_id': v('work_paper'),
          'question_id': v('work_question'),
        },
        'answer': v('work_answer'),
        'status': v('work_status', 'uncertain'),
        'confidence': number('work_confidence'),
        'duration_seconds': number('work_duration'),
        'independent': flag('work_independent', true),
        'hints_used': flag('work_hints'),
        'steps': [
          for (var i = 0; i < stepCount; i++)
            if ((i < lines.length && lines[i].trim().isNotEmpty) ||
                (i < images.length && images[i].trim().isNotEmpty))
              {
                'id': id('step_$i'),
                'text': i < lines.length ? lines[i] : '',
                'images': i < images.length && images[i].trim().isNotEmpty
                    ? [images[i].trim()]
                    : [],
              },
        ],
      });
    }),
    action(
      '读取作答历史',
      () => load(
        '/learning/works${v('mistake_id').isEmpty ? "" : "?mistake_id=${v('mistake_id')}"}',
      ),
    ),
    for (final item in items)
      action(
        '打开 ${item['status']} · ${item['created_at'] ?? item['id']} · ${item['independent'] == false ? '非独立 / 协助记录' : '本人记录'}',
        () async {
          fields['work_id'] = '${item['id']}';
          await load('/learning/works/${item['id']}');
          await persist();
        },
      ),
    input('work_id', '作答记录 UUID'),
    action('打开作答与逐步反馈', () => load('/learning/works/${v('work_id')}')),
    if (data['independent'] == false) const Text('此记录非独立作答，不应当作本人自主完成的掌握证据。'),
    if (rows('restored_coordination_audit').isNotEmpty)
      Text(
        '备份协作审计 ${rows('restored_coordination_audit').length} 条：backup_unverified，未认证；不会恢复教师共享、家长授权或自动接受提议。',
      ),
    for (final item in rows('coordination_history')) ...[
      Text(
        '协作来源 ${item['kind']} · 实际操作者 ${item['operator_id'] ?? item['actor_id']} · 协助 ${item['assistance'] ?? '无'}',
      ),
      if (item['kind'] == 'companion')
        const Text('家长陪伴，independent:false；不是学习者独立作答。'),
    ],
    for (final step in (data['steps'] as List? ?? []).whereType<Map>()) ...[
      Text('步骤：${step['text'] ?? ''}\n图片：${step['images'] ?? []}'),
      action('为此步骤添加本人反馈', () async {
        fields['step_id'] = '${step['id']}';
        await persist();
      }),
    ],
    for (final feedback in (data['feedback'] as List? ?? []).whereType<Map>())
      Text(
        '反馈：${feedback['comment']} · 来源 ${feedback['source']} · 已认证 ${feedback['verified'] == true}',
      ),
    for (final review
        in (data['review_requests'] as List? ?? []).whereType<Map>()) ...[
      Text(
        '复核记录：${review['reason']} · ${review['action']} · ${review['resolution'] ?? ''}（本人记录）',
      ),
      if (review['action'] == 'request' &&
          !(data['review_requests'] as List? ?? []).whereType<Map>().any(
            (entry) =>
                entry['request_id'] == review['request_id'] &&
                entry['action'] == 'resolve',
          ))
        action('准备记录此复核的解决说明', () async {
          fields['review_request_id'] = '${review['request_id']}';
          fields['review_action'] = 'resolve';
          await persist();
        }),
    ],
    const Text('反馈标记为本人自评，不是教师确认。申请复核仅表示已请求，不表示有人已答复。'),
    input('step_id', '步骤 UUID（从历史中复制）'),
    action('开始新的逐步反馈（保留待发送历史）', () async {
      fields.remove('feedback_id');
      await persist();
    }),
    input('feedback_comment', '逐步自评说明', lines: 2),
    choice('feedback_correct', '本步是否正确', [
      'unknown',
      'true',
      'false',
    ], 'unknown'),
    input('feedback_earned', '本步得分（可空）'),
    input('feedback_max', '本步满分（可空）'),
    action(
      '追加本人逐步反馈',
      () => write('/learning/works/${v('work_id')}/feedback', {
        'feedback_id': id('feedback_id'),
        'step_id': v('step_id'),
        'comment': v('feedback_comment'),
        'is_correct': v('feedback_correct', 'unknown') == 'unknown'
            ? null
            : flag('feedback_correct'),
        'earned_score': v('feedback_earned').isEmpty
            ? null
            : number('feedback_earned'),
        'max_score': v('feedback_max').isEmpty ? null : number('feedback_max'),
        'source': 'self_reported',
      }),
    ),
    input('review_reason', '复核原因', lines: 2),
    action('开始新的复核请求（保留待发送历史）', () async {
      fields.remove('request_id');
      fields.remove('review_request_id');
      fields['review_action'] = 'request';
      await persist();
    }),
    input('review_feedback', '关联反馈 UUID（可空）'),
    choice('review_action', '请求 / 解决', ['request', 'resolve'], 'request'),
    input('review_request_id', '解决已有请求 UUID（新请求留空）'),
    input('review_resolution', '解决说明（仅本人记录）'),
    action(
      '记录复核请求 / 解决',
      () => write('/learning/works/${v('work_id')}/review-requests', {
        'request_id': v('review_request_id').isEmpty
            ? id('request_id')
            : v('review_request_id'),
        'reason': v('review_reason'),
        'action': v('review_action', 'request'),
        if (v('review_feedback').isNotEmpty)
          'feedback_id': v('review_feedback'),
        if (v('review_resolution').isNotEmpty)
          'resolution': v('review_resolution'),
      }),
    ),
  ];
  List<Widget> checks() => [
    input('mistake_id', '原错题 UUID'),
    choice('check_kind', '迁移 / 延迟检查', ['transfer', 'delayed'], 'transfer'),
    input('check_delay', '延迟天数 1–30', fallback: '7'),
    const Text(
      '仅使用未见过的已审核新变式。题池为空时服务端请求新题；generating 请稍后刷新，failed 会显示失败。延迟检查到期前不展示题目。',
    ),
    const Text('混合自测：从下列不同原错题的检查中逐题打开；保留 transfer / delayed 区分。'),
    action(
      '安排检查',
      () => write('/learning/checks', {
        'id': id('check_new_id'),
        'mistake_id': v('mistake_id'),
        'kind': v('check_kind', 'transfer'),
        'delay_days': number('check_delay', 7),
      }),
    ),
    action('读取检查列表', () => load('/learning/checks')),
    for (final item in items)
      action(
        '${item['kind']} · ${item['status']} · 原题 ${item['mistake_id']} · 到期 ${item['available_at']}',
        () async {
          fields['check_id'] = '${item['id']}';
          await load('/learning/checks/${item['id']}');
          await persist();
        },
      ),
    input('check_id', '检查 UUID'),
    action(
      '刷新当前检查的生成状态（同一 UUID，不新建）',
      () => load('/learning/checks/${v('check_id')}'),
    ),
    if (data['status'] == 'generating') const Text('正在生成新检查题，请稍后点击下方刷新。'),
    if (data['status'] == 'generation_failed')
      Text('生成失败：${data['message'] ?? data['generation_status']}'),
    if (data['problem'] is Map) ...[
      Text(
        '${data['problem']['stem_text'] ?? data['problem']['stem_latex'] ?? ''}',
      ),
      Text('${data['problem']['options'] ?? ''}'),
    ],
    action('读取检查题目（不揭晓答案）', () => load('/learning/checks/${v('check_id')}')),
    input('check_answer', '本次作答', lines: 3),
    toggle('check_independent', '独立完成', true),
    toggle('check_hints', '使用提示'),
    choice('check_correct', '自由文本自评（非认证）', [
      'unknown',
      'true',
      'false',
    ], 'unknown'),
    action('提交检查', () async {
      if (data['id'] != v('check_id') || data['status'] != 'ready') {
        throw StateError('请先刷新并打开已就绪检查；生成中或未到期不可开始。');
      }
      await write('/learning/checks/${v('check_id')}/submit', {
        'submission_id': id('submission_id:${v('check_id')}'),
        'answer': v('check_answer'),
        'independent': flag('check_independent', true),
        'hints_used': flag('check_hints'),
        'self_correct': v('check_correct', 'unknown') == 'unknown'
            ? null
            : flag('check_correct'),
      });
    }),
    action('明确揭晓答案（失去独立证据资格）', () async {
      data = await widget.send(
        '/learning/checks/${v('check_id')}/reveal',
        method: 'POST',
        body: {},
      );
      revealed = true;
    }),
    action('读取原题学习证据', () => load('/mistakes/${v('mistake_id')}/evidence')),
    const Text('客观选项可自动核对；自由文本为待复核或本人自评，不会自动提升掌握度。'),
  ];
  List<Widget> materials() => [
    input('mistake_id', '原错题 UUID'),
    action(
      '读取补救路径与已确认知识点',
      () => load('/mistakes/${v('mistake_id')}/remediation'),
    ),
    const Text('只显示实际可用的解释和审核过的前置知识。个人材料不等于教师审核，完成不代表掌握。'),
    for (final kp
        in (data['knowledge_points'] as List? ?? []).whereType<Map>()) ...[
      Text('${kp['name']}\n${kp['summary'] ?? ''}\n${kp['detail'] ?? ''}'),
      ...reviewedLessons(kp),
      for (final pre
          in (kp['prerequisites'] as List? ?? []).whereType<Map>()) ...[
        Text(
          '先修：${pre['name']}\n${pre['summary'] ?? ''}\n${pre['detail'] ?? ''}',
        ),
        ...reviewedLessons(pre),
      ],
      for (final material in (kp['materials'] as List? ?? []).whereType<Map>())
        action(
          '学习材料：${material['title']}',
          () => openMaterial('${material['id']}'),
        ),
    ],
    action('读取个人补充材料', () => load('/learning/materials')),
    for (final item in items)
      action(
        '${item['title']} · ${item['completed'] == true ? "已完成" : "未完成"}',
        () => openMaterial('${item['id']}'),
      ),
    input('material_kp_id', '关联知识点 ID'),
    input('material_title', '个人材料标题'),
    input('material_explanation', '解释', lines: 3),
    input('material_worked_example', '例题讲解', lines: 3),
    input('material_practice_prompt', '短练习', lines: 3),
    if (revealed)
      input('material_practice_answer', '练习答案', lines: 3)
    else
      action('显示 / 编辑短练习答案', () async {
        revealed = true;
      }),
    input('material_source_title', '个人材料来源'),
    action('保存个人补充材料', () async {
      final edit = v('material_edit_id');
      await write('/learning/materials${edit.isEmpty ? "" : "/$edit"}', {
        'id': edit.isEmpty ? id('material_new_id') : edit,
        'kp_id': number('material_kp_id'),
        for (final k in [
          'title',
          'explanation',
          'worked_example',
          'practice_prompt',
          'practice_answer',
          'source_title',
        ])
          k: v('material_$k'),
        'provenance': 'personal_note',
        'completed': flag('material_completed'),
        if (edit.isNotEmpty) 'base_updated_at': v('material_base'),
      }, method: edit.isEmpty ? 'POST' : 'PUT');
    }),
    action(
      '标记当前材料已完成（不改变掌握度）',
      () => write('/learning/materials/${v('material_edit_id')}/complete', {}),
    ),
    action('新建另一份个人材料', () async {
      fields.remove('material_edit_id');
      fields['material_completed'] = 'false';
      await persist();
    }),
    action('回到原错题检查', () async {
      tab = 'checks';
      await persist();
    }),
  ];
  Future<void> openMaterial(String materialId) async {
    await load('/learning/materials/$materialId');
    fields['material_edit_id'] = materialId;
    fields['material_base'] = '${data['updated_at'] ?? ''}';
    for (final k in [
      'kp_id',
      'title',
      'explanation',
      'worked_example',
      'practice_prompt',
      'practice_answer',
      'source_title',
      'completed',
    ]) {
      fields['material_$k'] = '${data[k] ?? ''}';
    }
    await persist();
    if (!mounted) return;
    setState(() {});
    await WidgetsBinding.instance.endOfFrame;
    if (mounted &&
        tab == 'materials' &&
        v('material_edit_id') == materialId &&
        await widget.sameAccount()) {
      final events = materialEvents;
      if (events != null) {
        unawaited(events.opened(materialId).catchError((Object _) {}));
      }
    }
  }

  List<Widget> reviewedLessons(Map kp) => [
    Text(
      '已发布补学课程：${kp['reviewed_lessons_status'] ?? 'not_loaded'}（配置审核员批准，不代表法定教师资质）',
    ),
    for (final lesson
        in (kp['reviewed_lessons'] as List? ?? []).whereType<Map>())
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MaterialSpeech(
                sources: {
                  '此课程说明': '${lesson['explanation'] ?? ''}',
                  '此课程例题': '${lesson['worked_example'] ?? ''}',
                },
                sameAccount: widget.sameAccount,
              ),
              Text('${lesson['title']} · 发布版本 ${lesson['revision']}'),
              Text(
                '${lesson['explanation']}\n${lesson['worked_example']}\n练习：${lesson['practice_prompt']}',
              ),
              Text(
                '来源 ${lesson['source_title']} · 许可声明 ${lesson['license']} · ${lesson['source_url'] ?? ''}',
              ),
              if (revealed)
                Text('参考答案：${lesson['practice_answer']}')
              else
                action('明确查看此课程参考答案', () async {
                  revealed = true;
                }),
            ],
          ),
        ),
      ),
    action('查看 / 贡献此知识点内容', () async {
      tab = 'content';
      fields['content_kp_id'] = '${kp['kp_id'] ?? kp['id'] ?? ''}';
      fields['content_scope'] = 'published';
      await load(
        '/knowledge/content?scope=published&kp_id=${v('content_kp_id')}',
      );
      await persist();
    }),
  ];

  dynamic safeMaterial(dynamic value) {
    if (value is Map) {
      return {
        for (final e in value.entries)
          if (e.key != 'practice_answer') e.key: safeMaterial(e.value),
      };
    }
    if (value is List) return value.map(safeMaterial).toList();
    return value;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: widget.embedded
        ? null
        : AppBar(title: const Text('整卷 · 过程 · 检查 · 补救学习')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('草稿自动保存在本机；仅当前账号与服务环境可发送。不是旧同步协议，服务端备份不包含本机草稿。'),
        MaterialSpeech(
          sources: tab == 'materials' && v('material_edit_id').isNotEmpty
              ? {
                  '当前材料说明': v('material_explanation'),
                  '当前材料例题': v('material_worked_example'),
                }
              : {},
          sameAccount: widget.sameAccount,
        ),
        action('本人引导对话 / 暂定分步评估（不保存到草稿）', () async {
          await Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => AssistedLearningPage(
                send: widget.send,
                sameAccount: widget.sameAccount,
                store: widget.store,
                mistakeId: widget.mistakeId,
                loadImage: (reference) => AppScope.repositoryOf(
                  context,
                ).notebookImage(reference, widget.store.scope),
                onAssisted: (kind, source) {
                  if ((kind == 'mistake' && source == v('mistake_id')) ||
                      (kind == 'work' && source == v('work_id')) ||
                      (kind == 'paper' && source == v('work_paper'))) {
                    fields['work_independent'] = 'false';
                    fields['work_hints'] = 'true';
                    fields['check_independent'] = 'false';
                    fields['check_hints'] = 'true';
                    persist();
                  }
                },
              ),
            ),
          );
        }),
        action('学习会话与休息提醒（无需开启分析）', () async {
          final controller = AppScope.controllerOf(context);
          await controller.restoreFocus();
          if (!context.mounted) return;
          final session = controller.focusSession;
          if (session == null) {
            throw StateError(controller.focusError ?? '会话服务不可用');
          }
          await Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => FocusPage(session: session, managed: true),
            ),
          );
        }),
        action('本人可选分析 / 周月报（在线，不进入草稿队列）', () async {
          final source = await Navigator.push<(String, String?)>(
            context,
            MaterialPageRoute<(String, String?)>(
              builder: (_) => AnalyticsPage(
                session: AnalyticsSession(
                  widget.send,
                  widget.sameAccount,
                  materialEvents: materialEvents,
                ),
                openSource: (kind, sourceId) async {
                  analyticsSourcePath(kind, sourceId);
                  if (!await widget.sameAccount()) {
                    throw StateError('账号已改变');
                  }
                  if (context.mounted) {
                    Navigator.pop(context, (kind, sourceId));
                  }
                },
              ),
            ),
          );
          if (source == null || !context.mounted) return;
          final (kind, sourceId) = source;
          if (kind == 'mistake') {
            await Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => NotebookWorkspace(
                  mistakeId: sourceId,
                  request: widget.send,
                  store: widget.store,
                ),
              ),
            );
            return;
          }
          if (kind == 'work') {
            tab = 'works';
            fields['work_id'] = sourceId!;
          }
          if (kind == 'check') {
            tab = 'checks';
            fields['check_id'] = sourceId!;
          }
          if (kind == 'daily') tab = 'daily';
          if (kind == 'remediation') {
            tab = 'materials';
            fields['mistake_id'] = sourceId!;
          }
          await load(
            kind == 'daily'
                ? '/learning/daily?date=${Uri.encodeQueryComponent(v('daily_date', DateTime.now().toIso8601String().substring(0, 10)))}&time_zone=${Uri.encodeQueryComponent(v('daily_zone', 'Asia/Shanghai'))}&minutes=${number('daily_minutes', 30)}'
                : analyticsSourcePath(kind, sourceId),
          );
        }),
        Wrap(
          spacing: 8,
          children: [
            for (final e in {
              'papers': '整卷/作业',
              'works': '分步作答与反馈',
              'checks': '迁移/延迟检查',
              'materials': '补救与学习材料',
              'daily': '今日 / 进展 / 提议',
              'sharing': '明确教师共享',
              'content': '内容草稿与治理',
            }.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: tab == e.key,
                onSelected: busy
                    ? null
                    : (_) {
                        setState(() {
                          tab = e.key;
                          data = {};
                          revealed = false;
                        });
                        persist();
                      },
              ),
          ],
        ),
        if (busy) ...[
          const LinearProgressIndicator(),
          const Text('sending / 正在处理；未确认请求保留在本机'),
        ],
        if (error != null)
          Text(
            '输入与待发送请求均保留：$error',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        action('明确保存草稿', persist),
        toggle('compact_mode', '简明显示（折叠服务端证据明细）', true),
        action('丢弃当前学习草稿（不删除待发送历史）', () async {
          await widget.store.discardDraft(key);
          fields.clear();
          fields['mistake_id'] = widget.mistakeId ?? '';
          count = 1;
          data = {};
        }),
        action('重试待发送（冲突需丢弃旧请求、读取后手动合并）', () async {
          for (final e in widget.store.pending) {
            await widget.store.retry(e['id'] as String);
          }
          await widget.store.replay(widget.send, widget.sameAccount, limit: 20);
        }),
        for (final item in widget.store.pending) ...[
          Text('${item['state']} · ${item['path']}\n${item['error'] ?? ''}'),
          action(
            '丢弃待发送 ${item['id']}',
            () => widget.store.discard(item['id'] as String),
          ),
        ],
        ...switch (tab) {
          'works' => work(),
          'checks' => checks(),
          'materials' => materials(),
          'daily' => daily(),
          'sharing' => teacherSharing(),
          'content' => governance(),
          _ => paper(),
        },
        if ('${data['next_cursor'] ?? ''}'.isNotEmpty)
          action(
            '读取列表下一页',
            () => load(
              Uri.parse(lastPath)
                  .replace(
                    queryParameters: {
                      ...Uri.parse(lastPath).queryParameters,
                      'cursor': '${data['next_cursor']}',
                    },
                  )
                  .toString(),
            ),
          ),
        if (data['next_before_revision'] != null)
          action(
            '读取更早版本',
            () => load(
              '/knowledge/content/${v('content_edit_id')}/history?before_revision=${data['next_before_revision']}',
            ),
          ),
        if (data.isNotEmpty && !flag('compact_mode', true)) ...[
          const Divider(),
          const Text('服务端记录 / 评分来源 / 缺题与证据明细（原样展示，不推断认证）'),
          SelectableText(
            const JsonEncoder.withIndent('  ').convert(
              tab == 'materials' && !revealed ? safeMaterial(data) : data,
            ),
          ),
        ],
      ].map((w) => Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: w)).toList(),
    ),
  );
}
