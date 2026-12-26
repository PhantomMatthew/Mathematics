import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:exercitare/core/models/json_utils.dart';
import 'package:exercitare/core/models/mnemonic.dart';
import 'package:exercitare/core/models/practice.dart';
import 'package:exercitare/features/practice/practice_create_page.dart';
import 'package:exercitare/shared/app_controller.dart';
import 'package:exercitare/shared/error_message.dart';

class MnemonicPage extends StatefulWidget {
  const MnemonicPage({super.key, required this.pointId});

  final int pointId;

  @override
  State<MnemonicPage> createState() => _MnemonicPageState();
}

enum _RecallStage { recall, hint, revealed, reconstruct }

class _MnemonicPageState extends State<MnemonicPage> {
  static const _strategies = {
    'rhyme': '口诀押韵',
    'chunking': '分块记忆',
    'comparison': '对比辨析',
    'story': '故事联想',
    'association': '形象联想',
  };

  List<MnemonicContent> _published = [];
  MnemonicContent? _current;
  String _strategy = 'rhyme';
  _RecallStage _stage = _RecallStage.recall;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _notice;
  final _answerController = TextEditingController();
  bool _showAnswer = false;
  String _delayBucket = 'same_day';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _answerController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final repository = AppScope.repositoryOf(context);
      final response = await repository.notebookRequest(
        '/knowledge/content?kind=mnemonic&kp_id=${widget.pointId}&scope=published',
      );
      final items = jsonList(
        response,
        'items',
      ).map((item) => MnemonicContent.fromJson(asJsonObject(item))).toList();
      if (!mounted) return;
      setState(() {
        _published = items;
        _current = items.firstOrNull;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = friendlyErrorMessage(error);
        _loading = false;
      });
    }
  }

  Future<void> _generate() async {
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      final repository = AppScope.repositoryOf(context);
      final preview = await repository.notebookRequest(
        '/learning/mnemonics/preview',
        method: 'POST',
        body: {'kp_id': widget.pointId, 'strategy': _strategy},
      );
      if (!mounted) return;
      final consent = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('确认发送给模型'),
          content: SingleChildScrollView(
            child: Text(
              'Provider：${preview['provider'] ?? ''}\n模型：${preview['model'] ?? ''}\n\n'
              '仅发送下方预览内容，请确认其中没有个人敏感信息。\n\n${preview['messages'] ?? ''}',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('mnemonicConsentButton'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认生成'),
            ),
          ],
        ),
      );
      if (consent != true) {
        setState(() => _busy = false);
        return;
      }
      final response = await repository.notebookRequest(
        '/learning/mnemonics/generate',
        method: 'POST',
        body: {
          'kp_id': widget.pointId,
          'strategy': _strategy,
          'request_id': const Uuid().v4(),
          'preview_token': preview['preview_token'],
          'external_consent': true,
        },
      );
      final generated = MnemonicContent.fromJson(
        asJsonObject(response['contribution']),
      );
      if (!mounted) return;
      setState(() {
        _current = generated;
        _stage = _RecallStage.recall;
        _showAnswer = false;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = friendlyErrorMessage(error);
        _busy = false;
      });
    }
  }

  Future<void> _save() async {
    final current = _current;
    if (current == null || current.id.isNotEmpty) return;
    setState(() => _busy = true);
    try {
      final response = await AppScope.repositoryOf(context).notebookRequest(
        '/knowledge/content',
        method: 'POST',
        body: {
          'id': const Uuid().v4(),
          'kp_id': widget.pointId,
          'kind': 'mnemonic',
          ...current.toJson(),
        },
      );
      if (!mounted) return;
      setState(() {
        _current = MnemonicContent.fromJson(response);
        _notice = '已保存为个人草稿，可提交独立审核';
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = friendlyErrorMessage(error);
        _busy = false;
      });
    }
  }

  Future<void> _recordRecall(String result) async {
    final current = _current;
    if (current == null || current.id.isEmpty) {
      setState(() => _notice = '先保存草稿，再记录回忆结果');
      return;
    }
    try {
      final repository = AppScope.repositoryOf(context);
      final preferences = await repository.notebookRequest(
        '/learning/analytics/preferences',
      );
      if (preferences['mnemonic_recalls_enabled'] != true) {
        setState(() => _notice = '已记录本页自评；未开启助记回忆分析，不上传');
        return;
      }
      final deviceId = repository.deviceId;
      if (deviceId == null) return;
      final response = await repository.notebookRequest(
        '/learning/mnemonics/recalls',
        method: 'POST',
        body: {
          'id': const Uuid().v4(),
          'device_id': deviceId,
          'consent_revision': preferences['revision'],
          'content_id': current.id,
          'strategy': current.body.strategy,
          'delay_bucket': _delayBucket,
          'result': result,
          'hints_used': _stage != _RecallStage.recall,
          'occurred_at': DateTime.now().toUtc().toIso8601String(),
        },
      );
      if (!mounted) return;
      setState(
        () => _notice = response['accepted'] == true
            ? '回忆结果已记录，不影响掌握度'
            : '本次回忆未重复上传',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _notice = '回忆上传失败，学习记录不受影响');
    }
  }

  void _select(MnemonicContent? value) {
    setState(() {
      _current = value;
      _stage = _RecallStage.recall;
      _showAnswer = false;
      _answerController.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    return Scaffold(
      appBar: AppBar(title: const Text('知识点助记')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null)
                  Card(
                    color: Theme.of(context).colorScheme.errorContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(_error!),
                    ),
                  ),
                if (_notice != null)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(_notice!),
                    ),
                  ),
                if (_published.isNotEmpty)
                  DropdownButtonFormField<MnemonicContent>(
                    initialValue: _published.contains(_current)
                        ? _current
                        : null,
                    decoration: const InputDecoration(labelText: '已审核助记'),
                    items: [
                      for (final item in _published)
                        DropdownMenuItem(
                          value: item,
                          child: Text(item.body.title),
                        ),
                    ],
                    onChanged: _busy ? null : _select,
                  ),
                if (_published.isEmpty)
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('暂无已审核助记'),
                    subtitle: Text('可以生成个人草稿，保存后再提交独立审核'),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _strategy,
                        decoration: const InputDecoration(labelText: '助记策略'),
                        items: [
                          for (final entry in _strategies.entries)
                            DropdownMenuItem(
                              value: entry.key,
                              child: Text(entry.value),
                            ),
                        ],
                        onChanged: _busy
                            ? null
                            : (value) => setState(() => _strategy = value!),
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton(
                      key: const ValueKey('generateMnemonicButton'),
                      onPressed: _busy ? null : _generate,
                      child: Text(_busy ? '处理中' : '生成'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (current != null) ...[
                  Text(
                    current.body.title,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  if (current.body.aiAssistance != null)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('AI 辅助生成 · 未经专业审核'),
                    ),
                  const SizedBox(height: 12),
                  _buildRecall(current),
                  if (current.id.isEmpty)
                    OutlinedButton.icon(
                      key: const ValueKey('saveMnemonicButton'),
                      onPressed: _busy ? null : _save,
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('保存为个人草稿'),
                    ),
                  const SizedBox(height: 8),
                  FilledButton.tonalIcon(
                    key: const ValueKey('mnemonicPracticeButton'),
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => PracticeCreatePage(
                          initialSource: PracticeSource.kp,
                          initialKpId: widget.pointId,
                        ),
                      ),
                    ),
                    icon: const Icon(Icons.quiz_outlined),
                    label: const Text('做一道应用练习'),
                  ),
                ],
              ],
            ),
    );
  }

  Widget _buildRecall(MnemonicContent current) {
    final body = current.body;
    final firstCard = body.recallCards.first;
    switch (_stage) {
      case _RecallStage.recall:
        return Card(
          child: ListTile(
            title: const Text('先独立回想'),
            subtitle: Text(firstCard.cue),
            trailing: FilledButton(
              key: const ValueKey('mnemonicHintButton'),
              onPressed: () => setState(() => _stage = _RecallStage.hint),
              child: const Text('提示'),
            ),
          ),
        );
      case _RecallStage.hint:
        return Card(
          child: ListTile(
            title: Text(body.lines.first.text),
            subtitle: const Text('先只看一句提示，继续回想'),
            trailing: FilledButton(
              key: const ValueKey('mnemonicRevealButton'),
              onPressed: () => setState(() => _stage = _RecallStage.revealed),
              child: const Text('展开'),
            ),
          ),
        );
      case _RecallStage.revealed:
        return Column(
          children: [
            for (final line in body.lines)
              Card(
                child: ListTile(
                  title: Text(line.text),
                  subtitle: Text(line.meaning),
                ),
              ),
            for (final caution in body.cautions)
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: Text(caution),
              ),
            FilledButton(
              key: const ValueKey('mnemonicReconstructButton'),
              onPressed: () =>
                  setState(() => _stage = _RecallStage.reconstruct),
              child: const Text('遮住并重建'),
            ),
          ],
        );
      case _RecallStage.reconstruct:
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(firstCard.cue),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('mnemonicAnswerField'),
                  controller: _answerController,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: '写下你的回忆',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  key: const ValueKey('mnemonicCheckAnswerButton'),
                  onPressed: () => setState(() => _showAnswer = true),
                  child: const Text('核对参考答案'),
                ),
                if (_showAnswer) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text('参考答案：${firstCard.answer}'),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: _delayBucket,
                    decoration: const InputDecoration(labelText: '距离上次回忆'),
                    items: const [
                      DropdownMenuItem(value: 'same_day', child: Text('当天')),
                      DropdownMenuItem(value: '1_3_days', child: Text('1–3 天')),
                      DropdownMenuItem(value: '4_7_days', child: Text('4–7 天')),
                      DropdownMenuItem(value: '8_plus', child: Text('8 天以上')),
                    ],
                    onChanged: (value) => setState(() => _delayBucket = value!),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton(
                        key: const ValueKey('recallRememberedButton'),
                        onPressed: () => _recordRecall('remembered'),
                        child: const Text('记住了'),
                      ),
                      OutlinedButton(
                        onPressed: () => _recordRecall('fuzzy'),
                        child: const Text('模糊'),
                      ),
                      OutlinedButton(
                        onPressed: () => _recordRecall('forgot'),
                        child: const Text('忘记了'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
    }
  }
}
