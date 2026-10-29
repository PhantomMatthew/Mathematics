import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/features/classes/async_section.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class JoinClassPage extends StatefulWidget {
  const JoinClassPage({super.key});

  @override
  State<JoinClassPage> createState() => _JoinClassPageState();
}

class _JoinClassPageState extends State<JoinClassPage> {
  final _codeController = TextEditingController();
  InvitePreview? _preview;
  String _previewedCode = '';
  bool _consent = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  String get _code => _codeController.text.trim().toUpperCase();

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final needsConsent = preview?.requiresConsent ?? false;
    final canJoin =
        preview != null &&
        preview.isActive &&
        !preview.alreadyMember &&
        (!needsConsent || _consent) &&
        !_busy;
    return Scaffold(
      appBar: AppBar(title: const Text('加入班级')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            key: const ValueKey('inviteCodeField'),
            controller: _codeController,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              labelText: '邀请码',
              hintText: '向老师获取 8 位邀请码',
            ),
            onChanged: (_) => setState(() {
              _preview = null;
              _consent = false;
              _error = null;
            }),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('previewInviteButton'),
            onPressed: _busy || _code.isEmpty ? null : _previewInvite,
            child: const Text('查看邀请'),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                _error!,
                key: const ValueKey('joinError'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (preview != null) ..._buildPreview(preview, needsConsent),
          if (preview != null) ...[
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey('joinClassButton'),
              onPressed: canJoin ? _join : null,
              child: Text(_busy ? '加入中…' : '确认加入'),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildPreview(InvitePreview preview, bool needsConsent) {
    return [
      const SizedBox(height: 16),
      Card(
        key: const ValueKey('invitePreviewCard'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                preview.className.isEmpty ? preview.orgName : preview.className,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (preview.className.isNotEmpty) Text('机构：${preview.orgName}'),
              Text('身份：${OrgRole.label(preview.role)}'),
              if (preview.teacherNicknames.isNotEmpty)
                Text('老师：${preview.teacherNicknames.join('、')}'),
              if (!preview.isActive)
                Text(
                  _statusText(preview.status),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (preview.alreadyMember) const Text('你已经是该班级成员'),
            ],
          ),
        ),
      ),
      if (needsConsent) ...[
        if (preview.sharedWithTeacher.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '加入后将向老师共享：${preview.sharedWithTeacher.join('、')}',
              key: const ValueKey('sharedWithTeacherText'),
            ),
          ),
        CheckboxListTile(
          key: const ValueKey('joinConsentCheckbox'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _consent,
          onChanged: _busy
              ? null
              : (value) => setState(() => _consent = value ?? false),
          title: const Text('我已了解并同意向老师共享聚合学习统计（可随时退出班级撤销）'),
        ),
      ],
    ];
  }

  static String _statusText(String status) {
    switch (status) {
      case 'EXPIRED':
        return backendErrorMessage('INVITE_EXPIRED')!;
      case 'REVOKED':
        return backendErrorMessage('INVITE_REVOKED')!;
      case 'EXHAUSTED':
        return backendErrorMessage('INVITE_EXHAUSTED')!;
    }
    return '邀请码不可用';
  }

  Future<void> _previewInvite() async {
    final code = _code;
    setState(() {
      _busy = true;
      _error = null;
      _preview = null;
    });
    try {
      final preview = await AppScope.repositoryOf(
        context,
      ).org.api.previewInvite(code);
      if (mounted) {
        setState(() {
          _preview = preview;
          _previewedCode = code;
          _consent = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _join() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await AppScope.repositoryOf(
        context,
      ).org.api.joinByInvite(_previewedCode, consent: _consent);
      if (mounted) {
        showMessage(context, '已加入');
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = friendlyErrorMessage(error);
          _busy = false;
        });
      }
    }
  }
}
