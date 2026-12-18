import 'dart:async';
import 'package:flutter/material.dart';
import 'focus_session.dart';

const focusPrivacy =
    '可选手动学习会话；分析关闭也可使用，不开启分析或报告订阅。'
    '仅显示服务器确认的近似会话时间，不代表专注或掌握度。后台、锁屏、休眠和关闭应用停止学习心跳；'
    '离线暂停失败由45秒服务器租约保守暂停，不补造缺失时间。休息按墙钟继续，到期必须本人继续。'
    '应用内切换页面继续本次会话，顶部可随时控制；提醒仅在应用前台显示，遵守服务器免打扰与开关，不申请系统通知权限。';

class FocusPage extends StatefulWidget {
  const FocusPage({
    super.key,
    required this.session,
    this.managed = false,
    this.initialWork,
  });
  final FocusSession session;
  final bool managed;

  /// 侧栏「专注模式」卡片选的专注分钟数；已有进行中的会话时以会话为准。
  final String? initialWork;
  @override
  State<FocusPage> createState() => _FocusPageState();
}

class _FocusPageState extends State<FocusPage> with WidgetsBindingObserver {
  FocusSession get s => widget.session;
  Timer? timer;
  bool busy = false, reminders = false;
  String goal = '', zone = 'Asia/Shanghai', work = '25', rest = '5';
  String? error;
  @override
  void initState() {
    super.initState();
    work = widget.initialWork ?? work;
    final current = s.session;
    if (current != null && s.status != 'ended') {
      goal = current['goal'] as String? ?? '';
      work = '${current['work_minutes'] ?? 25}';
      rest = '${current['break_minutes'] ?? 5}';
      zone = current['time_zone'] as String? ?? 'Asia/Shanghai';
      reminders = current['reminders_enabled'] == true;
    }
    if (!widget.managed) {
      WidgetsBinding.instance.addObserver(this);
      run(s.reload);
    }
    timer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (busy) return;
      try {
        if (!widget.managed) await s.tick();
      } catch (e) {
        error = '$e；请刷新后手动继续';
      }
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    if (!widget.managed) {
      WidgetsBinding.instance.removeObserver(this);
      unawaited(s.background().whenComplete(s.invalidate));
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      run(s.foregrounded);
    } else {
      unawaited(s.background());
      if (mounted) setState(() {});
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
      error = '$e；未排队，请刷新后手动重试';
    }
    if (mounted) {
      setState(() {
        busy = false;
      });
    }
  }

  Widget button(String text, Future<void> Function() action) => OutlinedButton(
    onPressed: busy || s.busy || !s.foreground ? null : () => run(action),
    child: Text(text),
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('学习会话与休息提醒')),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text(focusPrivacy),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (busy) const LinearProgressIndicator(),
        TextFormField(
          initialValue: goal,
          maxLength: 200,
          decoration: const InputDecoration(labelText: '本次目标'),
          onChanged: (v) => goal = v,
        ),
        TextFormField(
          decoration: const InputDecoration(labelText: '学习分钟（5–120）'),
          initialValue: work,
          keyboardType: TextInputType.number,
          onChanged: (v) => work = v,
        ),
        Text('学习设置：$work 分钟；默认25'),
        TextFormField(
          decoration: const InputDecoration(labelText: '休息分钟（1–30）'),
          initialValue: rest,
          keyboardType: TextInputType.number,
          onChanged: (v) => rest = v,
        ),
        Text('休息设置：$rest 分钟；默认5'),
        TextFormField(
          initialValue: zone,
          decoration: const InputDecoration(labelText: 'IANA 时区'),
          onChanged: (v) => zone = v,
        ),
        SwitchListTile(
          title: const Text('本次站内休息提醒（默认关闭）'),
          value: reminders,
          onChanged: (v) => setState(() => reminders = v),
        ),
        button('刷新本人会话（不会自动继续）', s.reload),
        if (s.session == null || s.status == 'ended')
          button(
            '明确开始学习',
            () => s.start(
              goal: goal,
              work: int.parse(work),
              rest: int.parse(rest),
              reminders: reminders,
              zone: zone,
            ),
          ),
        if (s.session != null) ...[
          Text(
            '${s.session!['goal']}',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          Text(
            '状态：${switch (s.status) {
              'working' => '学习中',
              'resting' => '休息中',
              'paused' => '已暂停',
              'ended' => '已结束',
              _ => '未知',
            }}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          Text(
            '已确认约 ${s.confirmedSeconds} 秒 · ${s.status == 'resting' ? '休息剩余 ${s.breakSeconds}' : '学习剩余 ${s.remainingSeconds}'} 秒',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          Text(
            '本次设置：学习 ${s.session!['work_minutes']} 分钟 / 休息 ${s.session!['break_minutes']} 分钟 · ${s.session!['time_zone']}',
          ),
          if (!s.owner) const Text('另一设备拥有计时；此处只读。明确暂停或继续可接管，不会自动抢回。'),
          if (!s.active && s.status == 'working')
            const Text('计时尚未继续；恢复或刷新不会自动计时，请明确继续。'),
          if (s.prompt != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  s.prompt!,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
          if (s.status != 'ended') ...[
            button(
              s.owner ? '继续学习（休息中可提前继续）' : '明确继续并接管此会话',
              () => s.command('resume'),
            ),
            if (s.status == 'working') button('暂停学习', () => s.command('pause')),
            if (s.owner) ...[
              button('切换任务（确认后暂停，需明确继续）', () async {
                var newGoal = '';
                final next = await showDialog<String>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('切换任务'),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('仅更新本次目标并暂停；保留累计会话时间，不修改任何学习记录。必须再明确继续。'),
                        TextField(
                          onChanged: (value) => newGoal = value,
                          maxLength: 200,
                          decoration: const InputDecoration(labelText: '新任务目标'),
                        ),
                      ],
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('取消'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(context, newGoal.trim()),
                        child: const Text('确认切换并暂停'),
                      ),
                    ],
                  ),
                );
                if (next != null) await s.command('switch_task', goal: next);
              }),
              if (s.status == 'working')
                button('现在休息', () => s.command('start_break')),
              if (s.status == 'resting' || s.status == 'working')
                button('跳过本次休息（仍需明确继续）', () => s.command('skip_break')),
              if (s.status == 'working' && s.active)
                button('稍后5分钟提醒', () => s.command('snooze', minutes: 5)),
              button(
                '明确保存本次设置',
                () => s.command(
                  'configure',
                  work: int.parse(work),
                  rest: int.parse(rest),
                  reminders: reminders,
                  zone: zone,
                ),
              ),
            ],
            button('结束本次会话', () => s.command('end')),
          ],
        ],
        button('清除本人全部会话数据', () async {
          final yes = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('清除本人会话？'),
              content: const Text('停止会话并删除本人的会话数据；不删除正常学习记录。'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('确认清除'),
                ),
              ],
            ),
          );
          if (yes == true) await s.deleteData();
        }),
      ],
    ),
  );
}
