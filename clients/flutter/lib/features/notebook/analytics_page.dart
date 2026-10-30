import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'analytics_session.dart';

const analyticsPrivacy =
    '仅本人可见的可选分析，默认关闭；复用已有业务记录。另行明确允许后，仅记录实际打开个人资料的必要事件；不采集点击流、注意力、屏幕或系统观察。'
    '自报、协助与未知不能当作独立掌握证据，不改变掌握度。保留90天，策略 in-app-v1，以在线设置为准。'
    '关闭或删除将清除派生报告、建议反馈、订阅和待发分析通知，不删除错题、作答、每日任务或正常进度。'
    '设置和反馈必须在线明确发送，不自动重试、不进入离线队列；结果仅在内存中。';

class AnalyticsPage extends StatefulWidget {
  const AnalyticsPage({
    super.key,
    required this.session,
    required this.openSource,
  });
  final AnalyticsSession session;
  final Future<void> Function(String kind, String? id) openSource;
  @override
  State<AnalyticsPage> createState() => _AnalyticsPageState();
}

class _AnalyticsPageState extends State<AnalyticsPage>
    with WidgetsBindingObserver {
  bool busy = false, weekly = false, monthly = false;
  String? error;
  String zone = 'Asia/Shanghai', note = '';
  int days = 30;
  Timer? scopeTimer;
  AnalyticsSession get s => widget.session;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    run(s.readPreferences);
    scopeTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!await s.validateScope() && mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    scopeTimer?.cancel();
    s.invalidate();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      setState(s.invalidate);
    } else {
      run(s.readPreferences);
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      error = '$e；未排队，请重新读取后手动重试。';
    }
    if (mounted) {
      setState(() {
        busy = false;
      });
    }
  }

  Widget button(String text, Future<void> Function() action) => OutlinedButton(
    onPressed: busy ? null : () => run(action),
    child: Text(text),
  );
  Future<bool> confirm(String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('本人确认'),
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
  List<Widget> payload(Map<String, dynamic> value) => [
    Text('状态：${value['status'] ?? '未知'} · 窗口：${value['window_days'] ?? '未知'}天'),
    Text('证据缺口 / 限制：${value['uncertainties'] ?? '未知'}'),
    for (final e in analyticsRows(value, 'evidence'))
      Card(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('依据 ${e['id']} · ${e['kind']} · ${e['at'] ?? '时间未知'}'),
              Text('证据类型（实际 / 自报 / 协助 / 未知）：${e['evidence_basis'] ?? '未知'}'),
              button(
                '打开证据来源',
                () => widget.openSource(
                  '${e['source_kind']}',
                  e['source_id'] as String?,
                ),
              ),
            ],
          ),
        ),
      ),
    for (final f in analyticsRows(value, 'findings'))
      Text(
        '${f['reason']}\n依据：${f['evidence_ids']}\n限制：${f['uncertainties'] ?? '未知'}',
      ),
    for (final r in analyticsRows(value, 'recommendations'))
      Card(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${r['title']} · ${r['status'] ?? '未知'}'),
              Text(
                '${r['reason']}\n依据：${r['evidence_ids']}\n限制：${r['uncertainties'] ?? '未知'}',
              ),
              if (r['action'] is Map)
                button('执行建议（打开原学习功能）', () {
                  final action = Map<String, dynamic>.from(r['action'] as Map);
                  return widget.openSource(
                    '${action['kind']}',
                    action['id'] as String?,
                  );
                }),
              if (r['status'] == 'active' && s.enabled) ...[
                button(
                  '拒绝此建议',
                  () => s.feedback('${r['id']}', 'dismiss', note),
                ),
                button(
                  '纠正此建议',
                  () => s.feedback('${r['id']}', 'correct', note),
                ),
              ],
            ],
          ),
        ),
      ),
  ];
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('本人证据分析与周月报')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(analyticsPrivacy),
        if (s.enabled) ...[
          const Text(
            '必要资料事件：仅材料 UUID、随机事件 UUID、打开时间、同一登录设备及同意版本；只证明打开，不证明注意力或掌握。最多100条待发、24小时过期。',
          ),
          button('允许必要资料事件（material-open-v1）', () async {
            if (await confirm('明确允许记录实际资料打开事件？原有分析同意不包含此项。')) {
              await s.setEnabled(true, eventsPolicy: 'material-open-v1');
            }
          }),
          button('撤销必要资料事件同意', () => s.setEnabled(true, eventsPolicy: '')),
          button('查看本人必要事件（最多50条）', () async {
            await s.listEvents();
          }),
          if (s.eventHistory != null)
            SelectableText(
              const JsonEncoder.withIndent('  ').convert(s.eventHistory),
            ),
          if (s.eventHistory?['next_cursor'] != null)
            button('下一页必要事件', () => s.listEvents(next: true)),
        ],
        Text('当前：${s.enabled ? '已开启' : '未开启 / 尚未在线确认'}'),
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        button('在线读取设置', s.readPreferences),
        if (s.preferences != null) ...[
          Text(
            '策略 ${s.preferences!['policy_version']} · 保留 ${s.preferences!['retention_days']}天 · 不收集原始事件',
          ),
          button(s.enabled ? '关闭并清除派生数据' : '本人明确开启分析', () async {
            if (await confirm(
              s.enabled
                  ? analyticsPrivacy
                  : '仅分析已有记录；本人同意开启可选分析。$analyticsPrivacy',
            )) {
              await s.setEnabled(!s.enabled);
            }
          }),
        ],
        button('删除全部派生数据（不删除正常学习）', () async {
          if (await confirm(analyticsPrivacy)) await s.deleteData();
        }),
        if (s.enabled) ...[
          DropdownButton<int>(
            value: days,
            items: [7, 30, 90]
                .map((d) => DropdownMenuItem(value: d, child: Text('$d天')))
                .toList(),
            onChanged: busy
                ? null
                : (d) => setState(() {
                    days = d!;
                  }),
          ),
          button('在线读取已有记录分析', () => s.analyze(days)),
          TextField(
            maxLength: 500,
            decoration: const InputDecoration(labelText: '拒绝 / 纠正说明（可选，不含原答案）'),
            onChanged: (v) => note = v,
          ),
          if (s.result != null) ...payload(s.result!),
          const Text(
            '服务器按所选 IANA 时区，在完整日历周 / 月结束后生成报告；不在本机伪造。'
            '站内提醒可选，沿用通知设置及免打扰；不扩大任何家长权限。',
          ),
          button('在线读取订阅', () async {
            await s.readSubscription();
            weekly = s.subscription?['weekly'] == true;
            monthly = s.subscription?['monthly'] == true;
            zone = '${s.subscription?['time_zone'] ?? 'Asia/Shanghai'}';
          }),
          if (s.subscription != null) ...[
            CheckboxListTile(
              value: weekly,
              title: const Text('每周报告'),
              onChanged: busy
                  ? null
                  : (v) => setState(() {
                      weekly = v!;
                    }),
            ),
            CheckboxListTile(
              value: monthly,
              title: const Text('每月报告'),
              onChanged: busy
                  ? null
                  : (v) => setState(() {
                      monthly = v!;
                    }),
            ),
            TextFormField(
              key: ValueKey(zone),
              initialValue: zone,
              decoration: const InputDecoration(labelText: 'IANA 时区'),
              onChanged: (v) => zone = v,
            ),
            button('明确保存在线订阅', () => s.subscribe(weekly, monthly, zone)),
          ],
          button('读取已生成报告', s.listReports),
          for (final r in s.reports)
            button(
              '${r['period']} · ${r['window_start']} — ${r['window_end']} · ${r['created_at']}',
              () => s.readReport('${r['id']}'),
            ),
          if (s.cursor != null) button('下一页', () => s.listReports(next: true)),
          if (s.report != null) ...[
            Text(
              '${s.report!['period']} · ${s.report!['window_start']} — ${s.report!['window_end']}',
            ),
            if (s.report!['payload'] is Map)
              ...payload(
                Map<String, dynamic>.from(s.report!['payload'] as Map),
              ),
            button('明确导出当前报告 JSON', () async {
              final reportId = '${s.report!['id']}';
              final location = await getSaveLocation(
                suggestedName: 'learning-report.json',
              );
              if (location == null) return;
              await s.readReport(reportId);
              await XFile.fromData(
                Uint8List.fromList(utf8.encode(jsonEncode(s.report))),
                mimeType: 'application/json',
              ).saveTo(location.path);
            }),
          ],
          const Text('报告不包含在既有笔记备份中；导出仅包含本人明确选择、服务器实际返回的报告。'),
        ],
      ],
    ),
  );
}
