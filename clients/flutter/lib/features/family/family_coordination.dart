import 'package:flutter/material.dart';
import 'family_controller.dart';

class FamilyCredentialChangeDialog extends StatefulWidget {
  const FamilyCredentialChangeDialog({super.key, required this.model});
  final FamilyController model;
  @override
  State<FamilyCredentialChangeDialog> createState() =>
      _FamilyCredentialChangeDialogState();
}

class _FamilyCredentialChangeDialogState
    extends State<FamilyCredentialChangeDialog> {
  final current = TextEditingController(),
      next = TextEditingController(),
      confirmation = TextEditingController();
  bool busy = false, changed = false;
  String? error;
  void clear() {
    current.clear();
    next.clear();
    confirmation.clear();
  }

  @override
  void dispose() {
    clear();
    current.dispose();
    next.dispose();
    confirmation.dispose();
    super.dispose();
  }

  Widget password(TextEditingController control, String label) => TextField(
    controller: control,
    obscureText: true,
    autocorrect: false,
    enableSuggestions: false,
    enabled: !busy && !changed,
    decoration: InputDecoration(labelText: label),
    onChanged: (_) => setState(() {}),
  );
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('修改我自己的独立账号密码'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '当前登录账号：${widget.model.scope.split('|').last}。仅限已设置独立密码的本人账号，不能替孩子修改或找回密码。',
          ),
          const Text('必须在线；密码不保存、不排队。修改后全部刷新会话被撤销，当前访问令牌可能暂时仍有效，请退出并重新登录。'),
          if (!changed) ...[
            password(current, '当前密码'),
            password(next, '新密码（12–128 UTF-8 字节）'),
            password(confirmation, '再次输入新密码'),
            if (confirmation.text.isNotEmpty && confirmation.text != next.text)
              const Text('两次新密码不一致'),
          ],
          if (error != null) Text(error!),
          if (busy) const LinearProgressIndicator(),
          if (changed) const Text('密码已修改，输入已清除。请到设置退出并用新密码重新登录。'),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(changed ? '完成' : '取消（清除输入）'),
      ),
      if (!changed)
        FilledButton(
          onPressed:
              busy ||
                  current.text.isEmpty ||
                  next.text.isEmpty ||
                  confirmation.text != next.text
              ? null
              : () async {
                  setState(() {
                    busy = true;
                    error = null;
                  });
                  try {
                    await widget.model.changeCredentials(
                      current.text,
                      next.text,
                    );
                    if (!mounted) return;
                    clear();
                    changed = true;
                  } catch (_) {
                    if (!mounted) return;
                    error = '修改未确认，请检查当前密码、新密码长度与网络；未自动重试。若已修改，请用新密码重新登录。';
                  }
                  if (mounted) setState(() => busy = false);
                },
          child: const Text('在线修改我的密码'),
        ),
    ],
  );
}

class FamilyCoordination extends StatefulWidget {
  const FamilyCoordination({super.key, required this.model});
  final FamilyController model;
  @override
  State<FamilyCoordination> createState() => _FamilyCoordinationState();
}

class _FamilyCoordinationState extends State<FamilyCoordination> {
  FamilyController get m => widget.model;
  final fields = <String, TextEditingController>{};
  Map<String, dynamic> report = {};
  List<Map<String, dynamic>> proposals = [], disputes = [];
  String assistance = 'none';
  bool participated = false;
  final seenAcknowledgements = <String, int>{};
  @override
  void initState() {
    super.initState();
    assistance = m.drafts['companion:${m.childId}:assistance'] ?? 'none';
  }

  String key(String name) => '$name:${m.childId}';
  TextEditingController c(String name) => fields.putIfAbsent(
    name,
    () => TextEditingController(text: m.drafts[name]),
  );
  String v(String name) => c(name).text.trim();
  Widget field(
    String name,
    String label, {
    bool locked = false,
    int lines = 1,
  }) => TextField(
    controller: c(name),
    maxLines: lines,
    enabled: !m.busy && !locked,
    decoration: InputDecoration(labelText: label),
    onChanged: (value) => m.saveField(name, value),
  );
  Widget action(
    String label,
    Future<void> Function() work, {
    bool allowed = true,
  }) => OutlinedButton(
    onPressed: m.busy || !allowed ? null : () => m.run(work),
    child: Text(label),
  );
  @override
  void dispose() {
    for (final c in fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    for (final entry in m.acknowledged.entries) {
      if (seenAcknowledgements[entry.key] == entry.value) continue;
      seenAcknowledgements[entry.key] = entry.value;
      for (final control in fields.entries) {
        if (control.key.startsWith('${entry.key}:')) control.value.clear();
      }
    }
    final companion = key('companion'), proposal = key('proposal');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExpansionTile(
          title: const Text('共享争议与暂停'),
          children: [
            const Text('报告争议将撤销这对关系的共享访问；不是法律监护核验或裁定。'),
            field('relationship_id', '关系 UUID'),
            field('dispute_reason', '争议原因（不保存草稿）', lines: 2),
            action('报告争议并停止共享', () async {
              if (v('dispute_reason').isEmpty) throw StateError('请填写原因');
              await m.stableWrite('dispute', '/family/disputes', {
                'relationship_id': v('relationship_id'),
                'reason': v('dispute_reason'),
              });
              c('dispute_reason').clear();
              await m.refresh();
            }),
            action('查看我的争议', () async {
              disputes = familyItems(await m.request('/family/disputes'));
            }),
            for (final d in disputes)
              ListTile(
                title: Text('${d['reason']}'),
                subtitle: Text('${d['created_at']} · ${d['relationship_id']}'),
              ),
          ],
        ),
        if (m.child != null) ...[
          ExpansionTile(
            title: const Text('孩子独立登录交接'),
            children: [
              const Text('仅未认领的托管档案可交接。孩子自行设密码并控制共享，家长没有密码重置后门。交接码不落盘。'),
              action('确认生成一次性交接码', () async {
                final child = m.childId;
                final result = await m.request(
                  '/family/handoffs',
                  method: 'POST',
                  body: {'child_id': child, 'confirmed': true},
                );
                if (!context.mounted || child != m.childId) return;
                await showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('交给孩子后由其独立接收'),
                    content: SelectableText(
                      '${result['code']}\n到期 ${result['expires_at']}\n对象 ${result['child_id']}',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () async {
                          await m.request(
                            '/family/handoffs/${result['id']}',
                            method: 'DELETE',
                          );
                          if (context.mounted) Navigator.pop(context);
                        },
                        child: const Text('撤销此码'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('关闭（码不保存）'),
                      ),
                    ],
                  ),
                );
              }, allowed: m.child?['managed_child'] == true),
            ],
          ),
          ExpansionTile(
            title: const Text('聚合进展 / 反馈 / 诊断'),
            children: [
              const Text('不显示孩子私密原始答案或图片；时间投入不等于掌握度。'),
              for (final entry in {
                'progress': 'read_progress',
                'diagnosis': 'read_progress',
                'feedback': 'read_feedback',
              }.entries)
                action('读取 ${entry.key}', () async {
                  report = await m.request(
                    '/family/children/${m.childId}/${entry.key}',
                  );
                }, allowed: m.can(entry.value)),
              ...familyReport(report),
            ],
          ),
          ExpansionTile(
            title: const Text('陪伴作答（非独立）'),
            children: [
              const Text('实际操作者为当前家长。陪伴记录不是孩子自主作答，不用于掌握度证明。'),
              field(
                '$companion:mistake_id',
                '孩子错题 UUID',
                locked: m.locked('companion'),
              ),
              field(
                '$companion:paper_id',
                '或整卷 UUID（填写时使用试卷题目）',
                locked: m.locked('companion'),
              ),
              field(
                '$companion:question_id',
                '试卷题目 UUID',
                locked: m.locked('companion'),
              ),
              field(
                '$companion:answer',
                '共同讨论后的作答',
                lines: 3,
                locked: m.locked('companion'),
              ),
              DropdownButton<String>(
                value: assistance,
                items: [
                  for (final a in [
                    'none',
                    'reading',
                    'hint',
                    'worked_example',
                    'dictated',
                  ])
                    DropdownMenuItem(value: a, child: Text(a)),
                ],
                onChanged: m.locked('companion')
                    ? null
                    : (v) {
                        setState(() => assistance = v!);
                        m.saveField('$companion:assistance', assistance);
                      },
              ),
              CheckboxListTile(
                value: participated,
                title: const Text('孩子确实参与了本次作答（不保存确认）'),
                onChanged: (v) => setState(() => participated = v == true),
              ),
              action(
                m.locked('companion') ? '按原内容重试陪伴记录' : '明确保存陪伴记录',
                () async {
                  if (!m.locked('companion') &&
                      (!participated || v('$companion:answer').isEmpty)) {
                    throw StateError('需有作答且孩子实际参与');
                  }
                  await m.stableWrite(
                    'companion',
                    '/family/children/${m.childId}/companion-works',
                    {
                      if (v('$companion:paper_id').isEmpty)
                        'mistake_id': v('$companion:mistake_id')
                      else ...{
                        'paper_id': v('$companion:paper_id'),
                        'question_id': v('$companion:question_id'),
                      },
                      'answer': v('$companion:answer'),
                      'status': 'answered',
                      'assistance': assistance,
                      'learner_participated': true,
                    },
                  );
                },
                allowed:
                    m.can('companion_work') &&
                    (participated || m.locked('companion')),
              ),
              if (m.locked('companion'))
                action('明确放弃待确认陪伴请求', () => m.abandon(companion)),
            ],
          ),
          ExpansionTile(
            title: const Text('提议 / 调整共享计划'),
            children: [
              const Text('提议由孩子接受或拒绝，展示原计划版本；不代完成任务。调整需先读取当前版本，409保留原提议。'),
              action('读取可调整的孩子计划', () async {
                m.plans = familyItems(
                  await m.request('/family/children/${m.childId}/plans'),
                );
              }, allowed: m.can('manage_plans')),
              for (final plan in m.plans)
                action(
                  '调整 ${plan['name']} · 版本 ${plan['updated_at']}',
                  () async {
                    for (final entry in {
                      'plan_id': plan['id'],
                      'base_updated_at': plan['updated_at'],
                      for (final name in [
                        'name',
                        'exam_date',
                        'time_zone',
                        'minutes_per_day',
                      ])
                        name: plan[name],
                    }.entries) {
                      final name = '$proposal:${entry.key}';
                      c(name).text = '${entry.value ?? ''}';
                      await m.saveField(name, c(name).text);
                    }
                  },
                  allowed: !m.locked('proposal'),
                ),
              action('读取计划提议', () async {
                proposals = familyItems(
                  await m.request(
                    '/family/children/${m.childId}/plan-proposals',
                  ),
                );
              }, allowed: m.can('manage_plans')),
              for (final p in proposals)
                ListTile(
                  title: Text(
                    '${(p['settings'] as Map?)?['name']} · ${p['state']}',
                  ),
                  subtitle: Text(
                    '版本 ${p['updated_at']}\n原计划 ${p['base_updated_at'] ?? '新计划'}',
                  ),
                ),
              for (final entry in {
                'plan_id': '调整已有计划 UUID（新建留空）',
                'base_updated_at': '原计划版本 RFC3339（调整必填）',
                'name': '计划名称',
                'exam_date': '考试日期 YYYY-MM-DD',
                'time_zone': 'IANA 时区（如 Asia/Shanghai）',
                'minutes_per_day': '每天分钟 5–240',
                'note': '提议说明',
              }.entries)
                field(
                  '$proposal:${entry.key}',
                  entry.value,
                  locked: m.locked('proposal'),
                ),
              action(m.locked('proposal') ? '按原版本重试提议' : '发送提议给孩子决定', () async {
                final minutes =
                    int.tryParse(v('$proposal:minutes_per_day')) ?? 0;
                if (!m.locked('proposal') &&
                    (minutes < 5 ||
                        minutes > 240 ||
                        v('$proposal:name').isEmpty)) {
                  throw StateError('请检查名称和分钟数');
                }
                await m.stableWrite(
                  'proposal',
                  '/family/children/${m.childId}/plan-proposals',
                  {
                    if (v('$proposal:plan_id').isNotEmpty)
                      'plan_id': v('$proposal:plan_id'),
                    if (v('$proposal:base_updated_at').isNotEmpty)
                      'base_updated_at': v('$proposal:base_updated_at'),
                    'settings': {
                      'name': v('$proposal:name'),
                      'exam_date': v('$proposal:exam_date'),
                      'time_zone': v('$proposal:time_zone'),
                      'minutes_per_day': minutes,
                    },
                    'note': v('$proposal:note'),
                  },
                );
              }, allowed: m.can('manage_plans')),
              if (m.locked('proposal'))
                action('明确放弃待确认计划提议', () => m.abandon(proposal)),
            ],
          ),
        ],
      ],
    );
  }
}

List<Widget> familyReport(Map<String, dynamic> report) => [
  for (final entry in report.entries)
    if (!['answer', 'images', 'steps', 'raw_answer'].contains(entry.key))
      if (entry.value is Map)
        ExpansionTile(
          title: Text(entry.key),
          children: familyReport(Map<String, dynamic>.from(entry.value as Map)),
        )
      else if (entry.value is List) ...[
        for (final value in entry.value as List)
          if (value is Map)
            ...familyReport(Map<String, dynamic>.from(value))
          else
            Text('${entry.key}: $value'),
      ] else
        Text('${entry.key}: ${entry.value ?? '尚无证据'}'),
];
