import 'dart:convert';
import 'package:flutter/material.dart';
import '../../shared/app_controller.dart';
import '../family/family_controller.dart';

class LearnerLoginPage extends StatefulWidget {
  const LearnerLoginPage({super.key});
  @override
  State<LearnerLoginPage> createState() => _LearnerLoginPageState();
}

class _LearnerLoginPageState extends State<LearnerLoginPage> {
  final username = TextEditingController(),
      password = TextEditingController(),
      code = TextEditingController();
  Map<String, dynamic>? preview;
  final scopes = <String>{};
  bool accepting = false, confirmed = false, busy = false;
  bool recovering = false;
  String? error;
  @override
  void dispose() {
    username.dispose();
    password.clear();
    password.dispose();
    code.clear();
    code.dispose();
    super.dispose();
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
      error = '$e';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('独立学习账号')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text('孩子自己设置并保管密码，独立控制共享。家长不能重置密码。密码和交接码不保存到草稿。'),
        SwitchListTile(
          title: const Text('忘记密码：使用本人保管的恢复码'),
          value: recovering,
          onChanged: busy
              ? null
              : (value) => setState(() {
                  recovering = value;
                  accepting = false;
                  code.clear();
                  password.clear();
                  preview = null;
                }),
        ),
        if (recovering) ...[
          const Text('恢复会消费整批恢复码、撤销旧会话；不会恢复家庭共享。恢复成功后请重新生成恢复码。'),
          TextField(
            controller: code,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: '本人保管的恢复码'),
            enabled: !busy,
          ),
        ],
        if (!recovering)
          SwitchListTile(
            title: const Text('首次接收托管档案'),
            value: accepting,
            onChanged: busy
                ? null
                : (v) => setState(() {
                    accepting = v;
                    preview = null;
                    scopes.clear();
                    confirmed = false;
                  }),
          ),
        if (accepting) ...[
          TextField(
            controller: code,
            enabled: !busy,
            decoration: const InputDecoration(labelText: '一次性交接码'),
            onChanged: (_) => setState(() {
              preview = null;
              confirmed = false;
              scopes.clear();
            }),
          ),
          OutlinedButton(
            onPressed: busy
                ? null
                : () => run(() async {
                    final result = await AppScope.repositoryOf(
                      context,
                    ).previewLearnerHandoff(code.text.trim());
                    if (mounted) setState(() => preview = result);
                  }),
            child: const Text('预览交接对象'),
          ),
          if (preview != null) ...[
            Text(
              '${preview!['nickname']} · 来自 ${preview!['parent_name']} · 到期 ${preview!['expires_at']}',
            ),
            for (final scope
                in (preview!['requested_scopes'] as List? ?? []).cast<String>())
              CheckboxListTile(
                title: Text(familyScopes[scope] ?? scope),
                value: scopes.contains(scope),
                onChanged: busy
                    ? null
                    : (v) => setState(() {
                        if (v == true) {
                          scopes.add(scope);
                        } else {
                          scopes.remove(scope);
                        }
                      }),
              ),
            CheckboxListTile(
              title: const Text('我确认接收档案，仅共享所选权限'),
              value: confirmed,
              onChanged: busy
                  ? null
                  : (v) => setState(() => confirmed = v == true),
            ),
          ],
        ],
        TextField(
          controller: username,
          enabled: !busy,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: '用户名（6–40位 ASCII 字母、数字、_.-）',
          ),
        ),
        TextField(
          controller: password,
          enabled: !busy,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: recovering
                ? '新密码（12–128 UTF-8 字节）'
                : '密码（12–128 UTF-8 字节）',
          ),
        ),
        if (error != null) Text(error!),
        FilledButton(
          onPressed: busy || (accepting && (preview == null || !confirmed))
              ? null
              : () => run(() async {
                  final name = username.text.trim().toLowerCase();
                  if (!RegExp(r'^[a-z0-9][a-z0-9_.-]{5,39}$').hasMatch(name) ||
                      utf8.encode(password.text).length < 12 ||
                      utf8.encode(password.text).length > 128) {
                    throw const FormatException('请检查用户名和密码长度');
                  }
                  await AppScope.repositoryOf(context).learnerLogin({
                    'username': name,
                    if (recovering) ...{
                      'new_password': password.text,
                      'code': code.text.trim(),
                    } else
                      'password': password.text,
                    if (accepting) ...{
                      'code': code.text.trim(),
                      'confirmed': true,
                      'granted_scopes': scopes.toList(),
                    },
                  });
                  password.clear();
                  code.clear();
                  if (context.mounted) Navigator.pop(context);
                }),
          child: Text(
            recovering
                ? '使用恢复码设置新密码并登录'
                : accepting
                ? '接收档案并登录'
                : '独立账号登录',
          ),
        ),
      ],
    ),
  );
}
