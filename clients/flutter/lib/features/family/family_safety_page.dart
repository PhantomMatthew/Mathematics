import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'family_controller.dart';

class FamilySafetyPage extends StatefulWidget {
  const FamilySafetyPage({super.key, required this.model});
  final FamilyController model;
  @override
  State<FamilySafetyPage> createState() => _FamilySafetyPageState();
}

class _FamilySafetyPageState extends State<FamilySafetyPage>
    with WidgetsBindingObserver {
  final fields = <String, TextEditingController>{};
  final requestIds = <String, String>{};
  String stableId(String key) {
    if (requestIds.length >= 100 && !requestIds.containsKey(key)) {
      requestIds.remove(requestIds.keys.first);
    }
    return requestIds.putIfAbsent(key, () => const Uuid().v4());
  }

  Map<String, dynamic> status = {}, capabilities = {}, selected = {};
  List<Map<String, dynamic>> cases = [];
  List<String> codes = [];
  String? cursor, error;
  bool busy = false, operatorQueue = false;
  int generation = 0;
  Timer? guard;
  String f(String key) =>
      fields.putIfAbsent(key, TextEditingController.new).text;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    guard = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!widget.model.valid && mounted) setState(clear);
    });
  }

  void clear() {
    operatorQueue = false;
    requestIds.clear();
    generation++;
    codes = [];
    status = {};
    capabilities = {};
    selected = {};
    cases = [];
    cursor = null;
    for (final value in fields.values) {
      value.clear();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) setState(clear);
  }

  @override
  void dispose() {
    guard?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    generation++;
    for (final value in fields.values) {
      value.clear();
      value.dispose();
    }
    super.dispose();
  }

  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    final token = generation;
    final value = await widget.model.request(path, method: method, body: body);
    if (token != generation || !widget.model.valid) {
      clear();
      throw StateError('账号或环境已改变');
    }
    return value;
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (_) {
      error = '请求未完成。请刷新后手动重试；不会自动保存密码、恢复码或争议信息。';
    }
    if (mounted) setState(() => busy = false);
  }

  Widget button(String label, Future<void> Function() action) => OutlinedButton(
    onPressed: busy ? null : () => run(action),
    child: Text(label),
  );
  Widget input(String key, String label, {bool secret = false}) => TextField(
    controller: fields.putIfAbsent(key, TextEditingController.new),
    obscureText: secret,
    enabled: !busy,
    autocorrect: !secret,
    enableSuggestions: !secret,
    decoration: InputDecoration(labelText: label),
  );
  Widget json(dynamic value) =>
      SelectableText(const JsonEncoder.withIndent('  ').convert(value));
  Future<bool> confirm(String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('本人明确确认'),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认'),
            ),
          ],
        ),
      ) ??
      false;
  Future<void> list({bool next = false}) async {
    if (next && cursor == null) return;
    final root = operatorQueue ? '/family/operator/cases' : '/family/cases';
    final value = await request(
      '$root?limit=20${next ? '&cursor=${Uri.encodeQueryComponent(cursor!)}' : ''}',
    );
    cases = [if (next) ...cases, ...familyItems(value)];
    cursor = value['next_cursor'] as String?;
  }

  Future<void> mutate(String suffix, {String? decision}) async {
    final reason = f('reason').trim(),
        reference = f('external_reference').trim();
    if (reason.isEmpty ||
        reason.length > 2000 ||
        !RegExp(r'^[A-Za-z0-9._:-]{0,200}$').hasMatch(reference)) {
      throw const FormatException('说明1–2000字，外部参考仅不含文档/URL的短编号');
    }
    final root = operatorQueue ? '/family/operator/cases' : '/family/cases';
    selected = await request(
      '$root/${Uri.encodeComponent('${selected['id']}')}/$suffix',
      method: 'POST',
      body: {
        'request_id': stableId(
          '$root:${selected['id']}:${selected['revision']}:$suffix:$reason:$reference:$decision',
        ),
        'expected_revision': selected['revision'],
        'reason': reason,
        if (suffix != 'request-information') 'external_reference': reference,
        if (decision != null) 'decision': decision,
      },
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('本人恢复码 / 有界家庭争议')),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text(
          '恢复码仅本人独立账号管理；当前密码验证。只显示一次，不保存、不自动复制、不同步、不写日志。请本人离线安全保管；家长不能重置。',
        ),
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
        button('读取本人恢复码状态', () async {
          status = await request('/family/recovery');
        }),
        if (status.isNotEmpty)
          Text(
            '剩余 ${status['remaining']} · 需重新生成 ${status['regenerate_required']}',
          ),
        input('password', '本人当前密码', secret: true),
        button('本人验证当前密码并生成 / 替换恢复码', () async {
          if (!await confirm('旧恢复码立即失效；新码仅此刻显示一次，请本人保管。')) return;
          codes = [];
          try {
            final value = await request(
              '/family/recovery-codes',
              method: 'POST',
              body: {'current_password': f('password')},
            );
            codes = (value['codes'] as List? ?? []).cast<String>();
            status = {...value}..remove('codes');
          } finally {
            fields['password']?.clear();
          }
        }),
        if (codes.isNotEmpty) ...[
          const Text('仅显示本次；关闭、后台、清除或账号改变后无法再查看。不要发给家长或他人。'),
          for (final code in codes) SelectableText(code),
          button('我已自行安全保管，立即隐藏', () async {
            codes = [];
          }),
        ],
        button('本人验证当前密码并撤销全部恢复码', () async {
          if (!await confirm('撤销所有恢复码，不生成新码？')) return;
          codes = [];
          try {
            status = await request(
              '/family/recovery-codes/revoke',
              method: 'POST',
              body: {'current_password': f('password')},
            );
          } finally {
            fields['password']?.clear();
          }
        }),
        const Divider(),
        const Text(
          '有界家庭争议记录：不核验法律身份、不提交原始证件、不承诺外部调查。决定和申诉永远不会恢复共享权限。保留最多365天；仅参与人及实际配置操作员可访问。',
        ),
        button('读取实际人工处理能力', () async {
          capabilities = await request('/family/cases/capabilities');
        }),
        if (capabilities.isNotEmpty) ...[
          Text(
            '人工处理可用 ${capabilities['human_review_ready']} · ${capabilities['blocked_message'] ?? ''}',
          ),
          if (capabilities['human_review_ready'] == true &&
              capabilities['is_operator'] == true)
            SwitchListTile(
              title: const Text('实际配置操作员工作队列'),
              value: operatorQueue,
              onChanged: busy
                  ? null
                  : (value) => setState(() {
                      operatorQueue = value;
                      cases = [];
                      selected = {};
                      cursor = null;
                    }),
            ),
        ],
        button(operatorQueue ? '刷新实际操作员队列' : '读取本人争议案件', () async {
          await list();
        }),
        for (final item in cases)
          button(
            '${item['id']} · ${item['status']} · 版本 ${item['revision']}',
            () async {
              selected = await request(
                '/family/cases/${Uri.encodeComponent('${item['id']}')}',
              );
            },
          ),
        if (cursor != null)
          button('下一页（每页20条）', () async {
            await list(next: true);
          }),
        input('dispute_id', '已有家庭争议 UUID（创建案件）'),
        input('reason', '本次事实说明（1–2000字；不含证件或秘密）'),
        input('external_reference', '可选外部参考编号（不含URL/原始文档，最多200字符）'),
        if (!operatorQueue)
          button('明确提交本人已有争议案件', () async {
            final reason = f('reason').trim(),
                reference = f('external_reference').trim();
            if (reason.isEmpty ||
                reason.length > 2000 ||
                !RegExp(r'^[A-Za-z0-9._:-]{0,200}$').hasMatch(reference)) {
              throw const FormatException('检查说明与参考编号');
            }
            selected = await request(
              '/family/cases',
              method: 'POST',
              body: {
                'id': stableId('case:${f('dispute_id')}:$reason:$reference'),
                'request_id': stableId(
                  'create:${f('dispute_id')}:$reason:$reference',
                ),
                'dispute_id': f('dispute_id').trim(),
                'reason': reason,
                'external_reference': reference,
              },
            );
          }),
        if (selected.isNotEmpty) ...[
          json(selected),
          const Text('结果不代表法律核验；共享权限保持关闭，不自动恢复。每位参与人最多一次申诉。'),
          if (!operatorQueue) ...[
            button('明确补充事实', () async {
              await mutate('information');
            }),
            button('明确申诉（一次）', () async {
              if (await confirm('提交本人的一次有界申诉？')) await mutate('appeals');
            }),
          ],
          if (operatorQueue &&
              capabilities['human_review_ready'] == true &&
              capabilities['is_operator'] == true) ...[
            button('操作员受理当前版本', () async {
              selected = await request(
                '/family/operator/cases/${selected['id']}/accept',
                method: 'POST',
                body: {
                  'request_id': stableId(
                    'accept:${selected['id']}:${selected['revision']}',
                  ),
                  'expected_revision': selected['revision'],
                },
              );
            }),
            button('操作员要求补充信息', () async {
              await mutate('request-information');
            }),
            button('操作员决定：维持限制', () async {
              if (await confirm('保存有界处理决定；绝不恢复共享权限？')) {
                await mutate('decision', decision: 'uphold_restriction');
              }
            }),
            button('操作员决定：未作认定并关闭', () async {
              if (await confirm('关闭案件，不作法律认定；绝不恢复共享权限？')) {
                await mutate('decision', decision: 'close_no_finding');
              }
            }),
          ],
        ],
        button('清除本机敏感内容', () async {
          clear();
        }),
      ],
    ),
  );
}
