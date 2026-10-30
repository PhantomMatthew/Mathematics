import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';

int _speechEpoch = 0;

/// Only explicitly selected, visible learning text enters the speech engine.
class MaterialSpeech extends StatefulWidget {
  const MaterialSpeech({
    super.key,
    required this.sources,
    required this.sameAccount,
  });
  final Map<String, String> sources;
  final Future<bool> Function() sameAccount;
  @override
  State<MaterialSpeech> createState() => _MaterialSpeechState();
}

class _MaterialSpeechState extends State<MaterialSpeech>
    with WidgetsBindingObserver {
  final engine = FlutterTts();
  String? selected, status;
  double speed = .4;
  int generation = 0;
  bool routeCurrent = true;
  Timer? scopeGuard;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    scopeGuard = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!await widget.sameAccount()) await stop();
    });
  }

  Future<void> stop() async {
    generation++;
    _speechEpoch++;
    try {
      await engine.stop();
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) stop();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.isCurrentOf(context) ?? true;
    if (routeCurrent && !current) stop();
    routeCurrent = current;
  }

  @override
  void didUpdateWidget(covariant MaterialSpeech oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sources.toString() != widget.sources.toString()) stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    scopeGuard?.cancel();
    stop();
    super.dispose();
  }

  Future<void> speak() async {
    await stop();
    final token = generation;
    final speechToken = _speechEpoch;
    try {
      if (!await widget.sameAccount() ||
          !mounted ||
          !routeCurrent ||
          token != generation ||
          speechToken != _speechEpoch) {
        return;
      }
      final text = widget.sources[selected];
      if (text == null || text.trim().isEmpty) return;
      await engine.setLanguage('zh-CN');
      await engine.setSpeechRate(speed);
      if (!await widget.sameAccount()) {
        await stop();
        return;
      }
      if (!mounted ||
          !routeCurrent ||
          token != generation ||
          speechToken != _speechEpoch) {
        return;
      }
      final result = await engine.speak(
        text.length > 12000 ? text.substring(0, 12000) : text,
      );
      if (mounted) {
        setState(
          () => status = result == 1 ? '朗读所选可见文本；可随时停止' : '此平台无可用语音引擎，请阅读下方文本',
        );
      }
    } catch (_) {
      if (mounted) setState(() => status = '语音不可用，请阅读下方文本');
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text('朗读可见学习材料（不使用麦克风；低龄默认慢速）'),
      DropdownButton<String>(
        value: widget.sources.containsKey(selected) ? selected : null,
        hint: const Text('明确选择朗读内容'),
        items: widget.sources.keys
            .map((key) => DropdownMenuItem(value: key, child: Text(key)))
            .toList(),
        onChanged: (value) {
          stop();
          setState(() => selected = value);
        },
      ),
      Semantics(
        label: '朗读速度',
        child: Slider(
          value: speed,
          min: .2,
          max: .7,
          divisions: 5,
          label: speed.toStringAsFixed(1),
          onChanged: (value) {
            stop();
            setState(() => speed = value);
          },
        ),
      ),
      Wrap(
        children: [
          OutlinedButton(
            onPressed: selected == null ? null : speak,
            child: const Text('朗读所选文本'),
          ),
          OutlinedButton(onPressed: stop, child: const Text('停止朗读')),
        ],
      ),
      if (status != null) Text(status!),
      if (selected != null) SelectableText(widget.sources[selected] ?? ''),
    ],
  );
}
