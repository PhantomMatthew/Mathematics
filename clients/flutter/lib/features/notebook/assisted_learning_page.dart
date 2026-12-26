import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'learning_store.dart';
import 'material_speech.dart';

class _TutorRouteUnavailable implements Exception {
  const _TutorRouteUnavailable();
}

/// Online owner-only workspace. Sensitive prompts never enter drafts/outbox.
class AssistedLearningPage extends StatefulWidget {
  const AssistedLearningPage({
    super.key,
    required this.send,
    required this.sameAccount,
    this.store,
    this.mistakeId,
    this.loadImage,
    this.onAssisted,
    this.embedded = false,
    this.initialPrompt,
  });
  final LearningSend send;
  final Future<bool> Function() sameAccount;
  final LearningStore? store;
  final String? mistakeId;
  final Future<Uint8List> Function(String)? loadImage;
  final void Function(String, String)? onAssisted;
  final bool embedded;
  final String? initialPrompt;
  @override
  State<AssistedLearningPage> createState() => _AssistedLearningPageState();
}

class _AssistedLearningPageState extends State<AssistedLearningPage>
    with WidgetsBindingObserver {
  final fields = <String, TextEditingController>{};
  final requestIds = <String, String>{};
  String stableId(String key) {
    if (requestIds.length >= 100 && !requestIds.containsKey(key)) {
      requestIds.remove(requestIds.keys.first);
    }
    return requestIds.putIfAbsent(key, () => const Uuid().v4());
  }

  final sources = <Map<String, dynamic>>[];
  final rubric = <Map<String, dynamic>>[];
  final images = <String, Uint8List>{};
  List<Map<String, dynamic>> sourceChoices = [];
  List<Map<String, dynamic>> modelOptions = [];
  Map<String, dynamic> data = {},
      preview = {},
      tutor = {},
      assessment = {},
      sourceData = {};
  Map<String, dynamic> get visibleSource {
    if (kind == 'mistake') {
      return sourceData['content'] is Map
          ? Map<String, dynamic>.from(sourceData['content'] as Map)
          : sourceData;
    }
    if (kind == 'paper') {
      final question = (sourceData['questions'] as List? ?? [])
          .whereType<Map>()
          .where((q) => '${q['id']}' == f('question_id'));
      return {
        ...sourceData,
        if (question.isNotEmpty) ...Map<String, dynamic>.from(question.first),
      };
    }
    return sourceData;
  }

  List<String> get safeSourceKeys => switch (kind) {
    'mistake' => ['stem_text', 'material', 'images'],
    'work' => ['answer', 'steps'],
    'paper' => ['materials', 'stem_text', 'material'],
    _ => ['title', 'explanation', 'practice_prompt'],
  };
  void markAssisted() {
    for (final source in (tutor['sources'] as List? ?? []).whereType<Map>()) {
      widget.onAssisted?.call('${source['kind']}', '${source['id']}');
    }
  }

  String kind = 'mistake', mode = 'handwritten', decision = 'accepted';
  String previewKind = '', routeID = '';
  late String lastRouteID = widget.store?.tutorRouteID ?? '';
  String? previewRouteID;
  bool previewReveal = false;
  bool optIn = false,
      transcriptConfirmed = false,
      reveal = false,
      external = false,
      busy = false;
  String? error;
  int generation = 0;
  Timer? guard;
  String f(String key) =>
      fields.putIfAbsent(key, TextEditingController.new).text;
  String uuid() => const Uuid().v4();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    fields['source_id'] = TextEditingController(text: widget.mistakeId ?? '');
    fields['message'] = TextEditingController(text: widget.initialPrompt ?? '');
    guard = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!await widget.sameAccount() && mounted) setState(clear);
    });
  }

  void clear() {
    generation++;
    data = {};
    preview = {};
    tutor = {};
    assessment = {};
    sourceData = {};
    sources.clear();
    rubric.clear();
    optIn = external = reveal = transcriptConfirmed = false;
    images.clear();
    sourceChoices = [];
    modelOptions = [];
    routeID = '';
    lastRouteID = widget.store?.tutorRouteID ?? '';
    previewRouteID = null;
    requestIds.clear();
    for (final value in fields.values) {
      value.clear();
    }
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) setState(clear);
  }

  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    final token = generation;
    if (!await widget.sameAccount()) {
      clear();
      throw StateError('账号或环境已改变');
    }
    final value = await widget.send(path, method: method, body: body);
    if (!await widget.sameAccount() || token != generation) {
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
    } on _TutorRouteUnavailable {
      error = '所选模型已下线，请重新选择导师模型';
    } catch (_) {
      error = '请求未完成。请刷新后手动重试；不会自动发送或保存敏感内容。';
    }
    if (mounted) {
      setState(() {
        busy = false;
      });
    }
  }

  Widget button(String label, Future<void> Function() action) => OutlinedButton(
    onPressed: busy ? null : () => run(action),
    child: Text(label),
  );
  Widget input(String key, String label, {int lines = 1, bool secret = false}) {
    final controller = fields.putIfAbsent(key, TextEditingController.new);
    return TextField(
      controller: controller,
      obscureText: secret,
      minLines: lines,
      maxLines: lines,
      enabled: !busy,
      decoration: InputDecoration(labelText: label),
      onChanged: (_) {
        setState(() {
          preview = {};
          external = false;
          if (key == 'transcript') transcriptConfirmed = false;
        });
      },
    );
  }

  Map<String, dynamic> selectedSource() => {
    'kind': kind,
    'id': f('source_id').trim(),
    'text': f('excerpt'),
    if (f('question_id').isNotEmpty) 'question_id': f('question_id').trim(),
  };
  String tutorPath([String suffix = '']) =>
      '/learning/tutor/sessions/${Uri.encodeComponent('${tutor['id']}')}$suffix';
  bool get routeAvailable =>
      modelOptions.any((item) => item['route_id'] == routeID);
  String get routeLabel {
    for (final item in modelOptions) {
      if (item['route_id'] == routeID) return '${item['label']}';
    }
    if (routeID.isEmpty) return '跟随系统设置';
    return modelOptions.isEmpty ? '已保存的模型（加载模型列表后显示名称）' : '所选模型已下线，请重新选择';
  }

  Future<void> loadTutorModels() async {
    final response = await request('/learning/tutor/models');
    modelOptions = (response['items'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    if (tutor.isEmpty) routeID = lastRouteID;
  }

  /// A saved route may have been removed on the server. Recheck before use and
  /// let the learner choose again instead of silently switching models.
  Future<void> ensureTutorRoute(String id) async {
    if (id.isEmpty) return;
    await loadTutorModels();
    if (!modelOptions.any((item) => item['route_id'] == id)) {
      throw const _TutorRouteUnavailable();
    }
  }

  Future<void> selectTutorModel(String value) async {
    if (tutor.isNotEmpty) {
      tutor = await request(
        tutorPath('/model'),
        method: 'PUT',
        body: {'route_id': value},
      );
    }
    await widget.store?.saveTutorRouteID(value);
    routeID = lastRouteID = value;
    preview = {};
    previewRouteID = null;
    external = false;
  }

  String assessmentPath([String suffix = '']) =>
      '/learning/assessments/${Uri.encodeComponent('${assessment['id']}')}$suffix';
  Future<bool> confirm(String text) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('明确确认'),
          content: Text(text),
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
  Widget json(dynamic value) =>
      SelectableText(const JsonEncoder.withIndent('  ').convert(value));
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: widget.embedded
        ? null
        : AppBar(title: const Text('本人引导对话 / 暂定分步评估')),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text(
          '仅本人在线使用；默认不向 AI 发送。每次先预览完整外发载荷并确认。AI 辅助、人工自审与认证评阅不同，绝不改变认证掌握度。历史最多20轮，90天保留；每日共享40次模型调用。离开或后台清除本机敏感内容。',
        ),
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
        input('message', '本轮问题（最多2000字）', lines: 3),
        CheckboxListTile(
          value: optIn,
          title: const Text('本人明确选择使用 AI 引导（不代表已同意外发）'),
          onChanged: busy
              ? null
              : (value) => setState(() {
                  optIn = value == true;
                  preview = {};
                  external = false;
                }),
        ),
        DropdownButton<String>(
          value: kind,
          items: ['mistake', 'work', 'paper', 'lesson']
              .map(
                (value) => DropdownMenuItem(value: value, child: Text(value)),
              )
              .toList(),
          onChanged: busy
              ? null
              : (value) => setState(() {
                  kind = value!;
                  sourceData = {};
                  preview = {};
                  external = false;
                }),
        ),
        input('source_id', '本人授权来源 UUID（评估仅当前本人错题）'),
        input('question_id', '试卷题目 UUID（仅 paper）'),
        button('列出可选择的本人授权来源（最多20条）', () async {
          final root = {
            'mistake': '/mistakes',
            'work': '/learning/works',
            'paper': '/learning/papers',
            'lesson': '/knowledge/content',
          }[kind]!;
          final page = await request(
            '$root?limit=20${kind == 'lesson' ? '&scope=published' : ''}',
          );
          sourceChoices = (page['items'] as List? ?? [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }),
        for (final choice in sourceChoices)
          button(
            '选择 ${choice['title'] ?? choice['name'] ?? choice['id']}',
            () async {
              fields.putIfAbsent('source_id', TextEditingController.new).text =
                  '${choice['id']}';
              sourceData = {};
              preview = {};
              external = false;
            },
          ),
        button('在线读取并检查所选来源', () async {
          final root = {
            'mistake': '/mistakes',
            'work': '/learning/works',
            'paper': '/learning/papers',
            'lesson': '/knowledge/content',
          }[kind]!;
          sourceData = await request(
            '$root/${Uri.encodeComponent(f('source_id').trim())}',
          );
          preview = {};
          external = false;
        }),
        if (sourceData.isNotEmpty) ...[
          const Text('只选择已显示的题干 / 材料 / 本人过程；不自动包含参考答案或图像。'),
          for (final key in safeSourceKeys)
            if (visibleSource[key] != null) ...[
              Text(key),
              json(visibleSource[key]),
            ],
        ],
        input('excerpt', '明确选取的授权原文（最多4000字）', lines: 4),
        button('加入对话来源（最多4个 / 共8000字）', () async {
          if (sourceData.isEmpty ||
              f('excerpt').isEmpty ||
              f('excerpt').length > 4000 ||
              sources.length >= 4 ||
              sources.fold<int>(
                        0,
                        (n, source) => n + (source['text'] as String).length,
                      ) +
                      f('excerpt').length >
                  8000) {
            throw StateError('请检查授权来源和长度');
          }
          sources.add(selectedSource());
          preview = {};
          external = false;
        }),
        if (sources.isNotEmpty) ...[
          json(sources),
          button('清空已选来源', () async {
            sources.clear();
            preview = {};
            external = false;
          }),
        ],
        button('加载 / 刷新导师模型', loadTutorModels),
        if (modelOptions.isNotEmpty)
          DropdownButton<String>(
            key: const ValueKey('tutorModelSelector'),
            value: routeAvailable ? routeID : null,
            hint: const Text('所选模型已下线，请重新选择'),
            isExpanded: true,
            items: modelOptions
                .map(
                  (item) => DropdownMenuItem<String>(
                    value: '${item['route_id'] ?? ''}',
                    child: Text(
                      '${item['label']} · ${item['provider']}/${item['model']}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
                .toList(),
            onChanged: busy
                ? null
                : (value) {
                    if (value != null) run(() => selectTutorModel(value));
                  },
          ),
        button('创建本人引导对话', () async {
          if (!optIn || sources.isEmpty) throw StateError('须本人明确选择与添加来源');
          await ensureTutorRoute(lastRouteID);
          final key = 'tutor:${jsonEncode(sources)}';
          tutor = await request(
            '/learning/tutor/sessions',
            method: 'POST',
            body: {
              'id': stableId(key),
              'sources': sources,
              'opt_in': true,
              'route_id': lastRouteID,
            },
          );
          routeID = '${tutor['route_id'] ?? ''}';
          requestIds.remove(key);
          preview = {};
          external = false;
        }),
        button('读取本人对话历史', () async {
          data = await request('/learning/tutor/sessions');
        }),
        for (final item in (data['items'] as List? ?? []).whereType<Map>())
          if (item['id'] != null && item['mode'] == null)
            button('打开对话 ${item['id']}', () async {
              tutor = await request(
                '/learning/tutor/sessions/${Uri.encodeComponent('${item['id']}')}',
              );
              routeID = '${tutor['route_id'] ?? ''}';
              preview = {};
              external = false;
            }),
        if (tutor.isNotEmpty) ...[
          Text('本人对话 ${tutor['id']} · AI 辅助，不计认证掌握'),
          Text('当前路由：$routeLabel；消息 provenance 展示实际模型'),
          for (final message
              in (tutor['messages'] as List? ?? [])
                  .take(40)
                  .whereType<Map>()) ...[
            json(message),
            if (message['response'] is Map || message['assistant'] is Map)
              const Text('请核对引用来源与不确定性；模型回答可能有误。'),
          ],
          MaterialSpeech(
            sources: {
              for (final message
                  in (tutor['messages'] as List? ?? [])
                      .take(40)
                      .whereType<Map>())
                if (message['role'] == 'assistant' && message['text'] is String)
                  '对话 ${message['id'] ?? message['request_id']}':
                      '${message['text']}',
            },
            sameAccount: widget.sameAccount,
          ),
          CheckboxListTile(
            value: reveal,
            title: const Text('本轮明确请求揭示答案（默认只引导）'),
            onChanged: busy
                ? null
                : (value) => setState(() {
                    reveal = value == true;
                    preview = {};
                    external = false;
                  }),
          ),
          button('预览本轮完整外发载荷', () async {
            if (!optIn) throw StateError('先由本人明确选择使用 AI 引导');
            await ensureTutorRoute(routeID);
            preview = await request(
              tutorPath('/preview'),
              method: 'POST',
              body: {'message': f('message'), 'reveal_answer': reveal},
            );
            previewKind = 'tutor';
            previewRouteID = routeID;
            previewReveal = reveal;
            external = false;
          }),
          input('message_id', '需纠正 / 标记的消息 request UUID'),
          input('correction', '纠正或问题说明（最多2000字）', lines: 2),
          button('提交明确纠正', () async {
            await request(
              tutorPath('/feedback'),
              method: 'POST',
              body: {
                'message_id': f('message_id'),
                'kind': 'correction',
                'text': f('correction'),
              },
            );
          }),
          button('删除当前对话', () async {
            if (await confirm('删除当前本人对话及内容？')) {
              await request(tutorPath(), method: 'DELETE');
              tutor = {};
              preview = {};
              external = false;
            }
          }),
        ],
        const Divider(),
        const Text(
          '当前本人错题：图片仅作为原始证据显示引用，不自动外发；先人工核对 OCR 文本再评分。口述 / 实验 / 实践只做人工检查清单，不支持 AI 自动评分，不录音。',
        ),
        DropdownButton<String>(
          value: mode,
          items: ['handwritten', 'oral', 'lab', 'practical']
              .map(
                (value) => DropdownMenuItem(value: value, child: Text(value)),
              )
              .toList(),
          onChanged: busy
              ? null
              : (value) => setState(() {
                  mode = value!;
                  preview = {};
                  external = false;
                }),
        ),
        button('创建当前本人错题暂定评估', () async {
          if (kind != 'mistake' || sourceData.isEmpty || f('excerpt').isEmpty) {
            throw StateError('先读取本人错题并明确选择原文');
          }
          final key = 'assessment:${jsonEncode(selectedSource())}:$mode';
          assessment = await request(
            '/learning/assessments',
            method: 'POST',
            body: {
              'id': stableId(key),
              'source': selectedSource(),
              'mode': mode,
            },
          );
          requestIds.remove(key);
          fields.putIfAbsent('transcript', TextEditingController.new).text =
              '${assessment['transcript'] ?? assessment['original_transcript'] ?? ''}';
          transcriptConfirmed = false;
          preview = {};
          external = false;
          rubric.clear();
        }),
        button('读取本人暂定评估列表', () async {
          data = await request('/learning/assessments');
        }),
        for (final item in (data['items'] as List? ?? []).whereType<Map>())
          if (item['id'] != null && item['mode'] != null)
            button('打开评估 ${item['id']}', () async {
              assessment = await request(
                '/learning/assessments/${Uri.encodeComponent('${item['id']}')}',
              );
              fields.putIfAbsent('transcript', TextEditingController.new).text =
                  '${assessment['transcript'] ?? ''}';
              rubric.clear();
              rubric.addAll(
                (assessment['rubric'] as List? ?? []).whereType<Map>().map(
                  (e) => Map<String, dynamic>.from(e),
                ),
              );
              transcriptConfirmed = false;
              preview = {};
              external = false;
            }),
        if (assessment.isNotEmpty) ...[
          const Text('暂定步骤结果（非认证）；原始图像 / OCR 来源 / 不确定性 / 人工结论分别展示'),
          const Text(
            'OCR 可能来自模拟 / 未知供应商，手写能力未经验证。无已完成 OCR 时必须本人录入；人工输入不是识别结果。',
          ),
          json(assessment),
          for (final image
              in (assessment['images'] as List? ?? []).whereType<String>()) ...[
            Text('本人原始图像：$image（不会发送给模型）'),
            if (images[image] != null)
              Image.memory(
                images[image]!,
                height: 260,
                fit: BoxFit.contain,
                semanticLabel: '本人错题原始证据，核对文字后再确认',
              )
            else
              button('明确读取受保护原始图像', () async {
                final token = generation;
                final data = await widget.loadImage?.call(image);
                if (data != null &&
                    token == generation &&
                    await widget.sameAccount()) {
                  images[image] = data;
                }
              }),
          ],
          input('transcript', '可编辑 OCR / 本人确认文字，先逐字核对（最多12000字）', lines: 5),
          CheckboxListTile(
            value: transcriptConfirmed,
            title: const Text('我已对照原图 / 原始证据核对文字'),
            onChanged: busy
                ? null
                : (value) => setState(() {
                    transcriptConfirmed = value == true;
                  }),
          ),
          button('提交本人确认的文本', () async {
            if (!transcriptConfirmed) throw StateError('需核对文字');
            assessment = await request(
              assessmentPath('/transcription'),
              method: 'PUT',
              body: {'text': f('transcript'), 'confirmed': true},
            );
            preview = {};
            external = false;
          }),
          input('criterion', '用户声明的步骤评分标准 / 检查项', lines: 2),
          input('max_points', '此项满分（0–1000）'),
          button('添加评分步骤（最多30项）', () async {
            final points = num.parse(f('max_points'));
            if (rubric.length >= 30 ||
                !points.isFinite ||
                points < 0 ||
                points > 1000 ||
                f('criterion').trim().isEmpty ||
                f('criterion').length > 2000) {
              throw StateError('检查标准与分值');
            }
            rubric.add({
              'id': uuid(),
              'criterion': f('criterion'),
              'max_points': points,
            });
            preview = {};
            external = false;
          }),
          json(rubric),
          button('保存用户声明的量规 / 检查清单', () async {
            assessment = await request(
              assessmentPath('/rubric'),
              method: 'PUT',
              body: {'steps': rubric, 'declaration': 'user_declared'},
            );
            preview = {};
            external = false;
          }),
          if (assessment['mode'] == 'handwritten')
            button('预览 AI 暂定分步评分完整载荷', () async {
              if (!transcriptConfirmed ||
                  f('transcript') != '${assessment['transcript'] ?? ''}') {
                throw StateError('先逐字核对并提交当前文字');
              }
              preview = await request(
                assessmentPath('/preview'),
                method: 'POST',
                body: {},
              );
              previewKind = 'assessment';
              previewRouteID = null;
              external = false;
            }),
          input('assessment_feedback', '对暂定评估的纠正 / 问题', lines: 2),
          button('提交评估反馈', () async {
            await request(
              assessmentPath('/feedback'),
              method: 'POST',
              body: {'text': f('assessment_feedback')},
            );
          }),
          DropdownButton<String>(
            value: decision,
            items: ['accepted', 'rejected', 'revised']
                .map(
                  (value) => DropdownMenuItem(
                    value: value,
                    child: Text('本人手动决定：$value'),
                  ),
                )
                .toList(),
            onChanged: busy
                ? null
                : (value) => setState(() => decision = value!),
          ),
          input('manual_note', '本人手动复核说明（不是教师 / 专家认证）', lines: 2),
          for (var i = 0; i < rubric.length; i++) ...[
            Text(
              '步骤 ${rubric[i]['criterion']} · 满分 ${rubric[i]['max_points']}',
            ),
            input('manual_points_$i', '本人暂定分数（留空表示未知）'),
            input('manual_evidence_$i', '此步骤原始证据 / 人工检查说明', lines: 2),
          ],
          button('明确保存本人手动复核（与 AI 暂定分数分开）', () async {
            if (!transcriptConfirmed ||
                f('transcript') != '${assessment['transcript'] ?? ''}') {
              throw StateError('先逐字核对并提交当前文字');
            }
            assessment = await request(
              assessmentPath('/finalize'),
              method: 'POST',
              body: {
                'decision': decision,
                'note': f('manual_note'),
                'steps': [
                  for (var i = 0; i < rubric.length; i++)
                    {
                      'id': rubric[i]['id'],
                      'points': f('manual_points_$i').trim().isEmpty
                          ? null
                          : num.parse(f('manual_points_$i')),
                      'evidence': f('manual_evidence_$i'),
                    },
                ],
              },
            );
            preview = {};
            external = false;
          }),
          button('删除当前评估', () async {
            if (await confirm('删除当前暂定评估？不删除原错题。')) {
              await request(assessmentPath(), method: 'DELETE');
              assessment = {};
              preview = {};
              external = false;
            }
          }),
        ],
        if (preview.isNotEmpty) ...[
          const Text('以下是服务器生成的本次实际外发预览（包含上下文、选定来源与模型披露）'),
          if (previewKind == 'tutor')
            Text(
              '本次模型：${preview['model_label']} · ${preview['provider']}/${preview['model']}',
            ),
          json(preview),
          CheckboxListTile(
            value: external,
            title: const Text('我已检查本次载荷，明确同意本次外发'),
            onChanged: busy
                ? null
                : (value) => setState(() => external = value == true),
          ),
          button('仅发送本次已预览请求', () async {
            if (!external || preview['preview_token'] == null) {
              throw StateError('需预览并确认');
            }
            final isTutor = previewKind == 'tutor';
            if (isTutor &&
                (previewRouteID != routeID ||
                    previewReveal != reveal ||
                    '${preview['route_id'] ?? ''}' != routeID)) {
              throw StateError('模型或回答模式已变化，请重新预览');
            }
            if (isTutor) {
              tutor = await request(
                tutorPath('/messages'),
                method: 'POST',
                body: {
                  'request_id': stableId('send:${preview['preview_token']}'),
                  'message': f('message'),
                  'reveal_answer': reveal,
                  'preview_token': preview['preview_token'],
                  'external_consent': true,
                },
              );
              markAssisted();
            } else {
              assessment = await request(
                assessmentPath('/grade'),
                method: 'POST',
                body: {
                  'request_id': stableId('grade:${preview['preview_token']}'),
                  'preview_token': preview['preview_token'],
                  'external_consent': true,
                },
              );
              final source = assessment['source'];
              if (source is Map) {
                widget.onAssisted?.call('${source['kind']}', '${source['id']}');
              }
            }
            preview = {};
            previewRouteID = null;
            external = false;
          }),
        ],
        button('删除全部本人对话', () async {
          if (await confirm('永久删除本人全部引导对话？')) {
            await request('/learning/tutor/sessions', method: 'DELETE');
            clear();
          }
        }),
        button('删除全部本人暂定评估', () async {
          if (await confirm('永久删除本人全部暂定评估？原错题不删除。')) {
            await request('/learning/assessments', method: 'DELETE');
            clear();
          }
        }),
        button('清除本机当前敏感内容', () async {
          clear();
        }),
      ],
    ),
  );
}
