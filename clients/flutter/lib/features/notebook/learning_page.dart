import 'dart:convert';
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'learning_store.dart';

class LearningPage extends StatefulWidget {
  const LearningPage({
    super.key,
    required this.store,
    required this.send,
    required this.sameAccount,
    this.uploadImage,
    this.mistakeId,
  });
  final LearningStore store;
  final LearningSend send;
  final Future<bool> Function() sameAccount;
  final Future<String> Function(Uint8List, String)? uploadImage;
  final String? mistakeId;
  @override
  State<LearningPage> createState() => _LearningPageState();
}

class _LearningPageState extends State<LearningPage>
    with WidgetsBindingObserver {
  final fields = <String, String>{};
  String tab = 'papers';
  Map<String, dynamic> data = {};
  String? error;
  bool busy = false;
  bool revealed = false;
  int count = 1;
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
    final saved = widget.store.drafts[key]?['fields'] as Map?;
    if (saved != null) {
      fields.addAll(saved.map((k, v) => MapEntry('$k', '$v')));
      count = int.tryParse(v('_count', '1')) ?? 1;
      tab = v('_tab', 'papers');
    }
    fields.putIfAbsent('mistake_id', () => widget.mistakeId ?? '');
    _resume();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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

  Future<void> persist() =>
      widget.store.saveDraft(key, {...fields, '_count': '$count', '_tab': tab});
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
    revealed = false;
  }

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
        '打开 ${item['status']} · ${item['created_at'] ?? item['id']}',
        () async {
          fields['work_id'] = '${item['id']}';
          await load('/learning/works/${item['id']}');
          await persist();
        },
      ),
    input('work_id', '作答记录 UUID'),
    action('打开作答与逐步反馈', () => load('/learning/works/${v('work_id')}')),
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
      for (final pre in (kp['prerequisites'] as List? ?? []).whereType<Map>())
        Text(
          '先修：${pre['name']}\n${pre['summary'] ?? ''}\n${pre['detail'] ?? ''}',
        ),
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
  }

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
    appBar: AppBar(title: const Text('整卷 · 过程 · 检查 · 补救学习')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('草稿自动保存在本机；仅当前账号与服务环境可发送。不是旧同步协议，服务端备份不包含本机草稿。'),
        Wrap(
          spacing: 8,
          children: [
            for (final e in {
              'papers': '整卷/作业',
              'works': '分步作答与反馈',
              'checks': '迁移/延迟检查',
              'materials': '补救与学习材料',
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
          _ => paper(),
        },
        if ('${data['next_cursor'] ?? ''}'.isNotEmpty)
          action(
            '读取列表下一页',
            () => load(
              '/learning/$tab?cursor=${Uri.encodeQueryComponent('${data['next_cursor']}')}'
              '${tab == 'works' && v('mistake_id').isNotEmpty ? '&mistake_id=${Uri.encodeQueryComponent(v('mistake_id'))}' : ''}',
            ),
          ),
        if (data.isNotEmpty) ...[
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
