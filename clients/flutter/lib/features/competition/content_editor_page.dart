import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/competition.dart';
import 'package:math_mistakes/core/models/json_utils.dart';
import 'package:math_mistakes/data/repository/competition_repository.dart';
import 'package:math_mistakes/shared/error_message.dart';
import 'package:uuid/uuid.dart';

class ContentEditorPage extends StatefulWidget {
  const ContentEditorPage({
    super.key,
    required this.repository,
    required this.kind,
    required this.tracks,
    required this.tags,
    this.original,
  });

  final CompetitionRepository repository;
  final String kind;
  final List<CompetitionTrack> tracks;
  final List<CompetitionTag> tags;
  final ContentDocument? original;

  @override
  State<ContentEditorPage> createState() => _ContentEditorPageState();
}

class _ContentEditorPageState extends State<ContentEditorPage> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _stem;
  late final TextEditingController _stemLatex;
  late final TextEditingController _kpIds;
  late final TextEditingController _year;
  late final TextEditingController _round;
  late final TextEditingController _number;
  late final TextEditingController _sourceTitle;
  late final TextEditingController _sourceUrl;
  late final TextEditingController _rightsHolder;
  late final TextEditingController _evidence;
  late final TextEditingController _duration;
  late final TextEditingController _instructions;
  late final TextEditingController _code;
  late final TextEditingController _proposals;
  late final TextEditingController _changeNote;
  late String _license;
  late String _stage;
  late int _difficulty;
  late int _subjectId;
  int? _trackId;
  String _level = '';
  int? _contestTagId;
  final Set<int> _tagIds = {};
  final Set<String> _paperProblemIds = {};
  List<_ProblemPartDraft> _parts = [];
  List<ContentDocument> _publishedProblems = const [];
  bool _saving = false;
  String? _error;

  bool get _isProblem => widget.kind == 'problem';

  @override
  void initState() {
    super.initState();
    final original = widget.original;
    final problem = original?.problem;
    final paper = original?.paper;
    _title = TextEditingController(text: problem?.title ?? paper?.title ?? '');
    _stem = TextEditingController(text: problem?.stem.text ?? '');
    _stemLatex = TextEditingController(text: problem?.stem.latex ?? '');
    _kpIds = TextEditingController(text: problem?.kpIds.join(',') ?? '');
    _year = TextEditingController(
      text:
          '${problem?.provenance['year'] ?? paper?.year ?? DateTime.now().year}',
    );
    _round = TextEditingController(
      text: '${problem?.provenance['round'] ?? paper?.round ?? ''}',
    );
    _number = TextEditingController(
      text: '${problem?.provenance['problem_number'] ?? ''}',
    );
    _sourceTitle = TextEditingController(
      text: '${problem?.provenance['source_title'] ?? ''}',
    );
    _sourceUrl = TextEditingController(
      text: '${problem?.provenance['source_url'] ?? ''}',
    );
    final rights =
        problem?.rights ?? paper?.rights ?? const <String, dynamic>{};
    _license = '${rights['license'] ?? 'original'}';
    _rightsHolder = TextEditingController(
      text: '${rights['rights_holder'] ?? ''}',
    );
    _evidence = TextEditingController(text: '${rights['evidence_note'] ?? ''}');
    _duration = TextEditingController(text: '${paper?.durationMinutes ?? 60}');
    _instructions = TextEditingController(text: paper?.instructions ?? '');
    _code = TextEditingController(
      text: problem?.codeBlocks.map((block) => block.source).join('\n') ?? '',
    );
    _proposals = TextEditingController(
      text:
          problem?.proposedTags
              .map((tag) => '${tag.facet}:${tag.name}')
              .join('\n') ??
          '',
    );
    _changeNote = TextEditingController();
    _stage =
        problem?.stages.firstOrNull ?? paper?.stages.firstOrNull ?? 'junior';
    _difficulty = problem?.difficulty ?? 3;
    _subjectId =
        original?.subjectId ?? widget.tracks.firstOrNull?.subjectId ?? 0;
    _trackId = paper?.trackId == 0 ? null : paper?.trackId;
    _level = problem?.competitionLevel ?? paper?.competitionLevel ?? '';
    _contestTagId =
        (problem?.provenance['contest_tag_id'] as num?)?.toInt() ??
        paper?.contestTagId;
    _tagIds.addAll(problem?.tagIds ?? const []);
    _paperProblemIds.addAll(
      paper?.sections.expand(
            (section) => section.items.map((item) => item.contentId),
          ) ??
          const [],
    );
    _parts =
        problem?.parts.map(_ProblemPartDraft.fromModel).toList() ??
        [_ProblemPartDraft()];
    if (!_isProblem) _loadPublishedProblems();
  }

  @override
  void dispose() {
    for (final controller in [
      _title,
      _stem,
      _stemLatex,
      _kpIds,
      _year,
      _round,
      _number,
      _sourceTitle,
      _sourceUrl,
      _rightsHolder,
      _evidence,
      _duration,
      _instructions,
      _code,
      _proposals,
      _changeNote,
    ]) {
      controller.dispose();
    }
    for (final part in _parts) {
      part.dispose();
    }
    super.dispose();
  }

  Future<void> _loadPublishedProblems() async {
    if (_subjectId < 1) return;
    try {
      final page = await widget.repository.listContent(
        kind: 'problem',
        subjectId: _subjectId,
      );
      if (mounted) setState(() => _publishedProblems = page.items);
    } catch (error) {
      if (mounted) setState(() => _error = friendlyErrorMessage(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tracks = widget.tracks
        .where((track) => track.subjectId == _subjectId)
        .toList();
    final tags = widget.tags
        .where((tag) => tag.subjectId == _subjectId)
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(
          '${widget.original == null ? '新建' : '编辑'}${_isProblem ? '题目' : '试卷'}投稿',
        ),
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Card(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Text('提交后仍是草稿，必须由具备相应范围的其他审核人独立审核发布。请仅录入原创或已有合法授权的内容。'),
              ),
            ),
            DropdownButtonFormField<int>(
              initialValue: _subjectId < 1 ? null : _subjectId,
              decoration: const InputDecoration(labelText: '学科'),
              items: [
                for (final entry in _subjects())
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              onChanged: widget.original == null
                  ? (value) => setState(() {
                      _subjectId = value ?? 0;
                      _trackId = null;
                      _contestTagId = null;
                      _tagIds.clear();
                      _paperProblemIds.clear();
                      if (!_isProblem) _loadPublishedProblems();
                    })
                  : null,
            ),
            TextFormField(
              controller: _title,
              maxLength: 160,
              decoration: const InputDecoration(labelText: '标题'),
              validator: _required,
            ),
            if (_isProblem)
              ..._problemFields(tracks, tags)
            else
              ..._paperFields(tracks, tags),
            const SizedBox(height: 12),
            Text('权利声明', style: Theme.of(context).textTheme.titleMedium),
            DropdownButtonFormField<String>(
              initialValue: _license,
              decoration: const InputDecoration(labelText: '许可类型'),
              items: const [
                DropdownMenuItem(value: 'original', child: Text('原创')),
                DropdownMenuItem(value: 'cc_by', child: Text('CC BY')),
                DropdownMenuItem(value: 'cc_by_sa', child: Text('CC BY-SA')),
                DropdownMenuItem(value: 'public_domain', child: Text('公有领域')),
                DropdownMenuItem(value: 'permission', child: Text('已获授权')),
                DropdownMenuItem(
                  value: 'official_authorized',
                  child: Text('官方授权题库'),
                ),
              ],
              onChanged: (value) =>
                  setState(() => _license = value ?? 'original'),
            ),
            TextFormField(
              controller: _rightsHolder,
              decoration: const InputDecoration(labelText: '权利人（非原创时必填）'),
            ),
            TextFormField(
              controller: _evidence,
              maxLines: 3,
              decoration: const InputDecoration(labelText: '授权证据说明（授权题库必填）'),
            ),
            TextFormField(
              controller: _changeNote,
              maxLength: 2000,
              decoration: const InputDecoration(labelText: '本次修改说明'),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.save_outlined),
              label: Text(_saving ? '保存中…' : '保存草稿'),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _problemFields(
    List<CompetitionTrack> tracks,
    List<CompetitionTag> tags,
  ) {
    return [
      TextFormField(
        controller: _stem,
        maxLines: 6,
        decoration: const InputDecoration(labelText: '题干文字'),
        validator: _required,
      ),
      TextFormField(
        controller: _stemLatex,
        maxLines: 3,
        decoration: const InputDecoration(labelText: '题干 LaTeX（可选）'),
      ),
      TextFormField(
        controller: _code,
        maxLines: 5,
        decoration: const InputDecoration(
          labelText: '代码文本（信息学笔试可选；保存为 text 代码块）',
        ),
      ),
      TextFormField(
        controller: _kpIds,
        decoration: const InputDecoration(
          labelText: '知识点 ID（逗号分隔，1–10 个）',
          helperText: '可从竞赛轨道第三级节点获取；服务端校验节点与学段',
        ),
        validator: _required,
      ),
      _trackAndLevel(tracks),
      _stageAndDifficulty(),
      _contestFields(tags),
      const SizedBox(height: 12),
      Row(
        children: [
          Text('小问', style: Theme.of(context).textTheme.titleMedium),
          const Spacer(),
          if (_parts.length < 12)
            TextButton.icon(
              onPressed: () => setState(
                () => _parts.add(
                  _ProblemPartDraft(label: '(${_parts.length + 1})'),
                ),
              ),
              icon: const Icon(Icons.add),
              label: const Text('添加小问'),
            ),
        ],
      ),
      for (var index = 0; index < _parts.length; index++) _partEditor(index),
      TextFormField(
        controller: _proposals,
        decoration: const InputDecoration(
          labelText: '新标签提议（可选，每行 contest:名称 或 topic:名称，最多 3 个）',
        ),
        maxLines: 2,
      ),
    ];
  }

  List<Widget> _paperFields(
    List<CompetitionTrack> tracks,
    List<CompetitionTag> tags,
  ) {
    return [
      TextFormField(
        controller: _duration,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(labelText: '时长（分钟，1–600）'),
        validator: _required,
      ),
      TextFormField(
        controller: _round,
        decoration: const InputDecoration(labelText: '轮次'),
        validator: _required,
      ),
      TextFormField(
        controller: _instructions,
        maxLines: 4,
        decoration: const InputDecoration(labelText: '作答说明'),
      ),
      _trackAndLevel(tracks),
      DropdownButtonFormField<String>(
        initialValue: _stage,
        decoration: const InputDecoration(labelText: '学段'),
        items: const [
          DropdownMenuItem(value: 'primary', child: Text('小学')),
          DropdownMenuItem(value: 'junior', child: Text('初中')),
          DropdownMenuItem(value: 'senior', child: Text('高中')),
        ],
        onChanged: (value) => setState(() => _stage = value ?? 'junior'),
      ),
      _contestFields(tags),
      const SizedBox(height: 12),
      Text(
        '选择已发布题目（同一节，最多 60 道）',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      if (_publishedProblems.isEmpty) const Text('暂无已发布题目，可先投稿并审核题目'),
      for (final problem in _publishedProblems)
        CheckboxListTile(
          value: _paperProblemIds.contains(problem.id),
          onChanged: (selected) => setState(() {
            selected ?? false
                ? _paperProblemIds.add(problem.id)
                : _paperProblemIds.remove(problem.id);
          }),
          title: Text(problem.title),
          subtitle: Text('修订 ${problem.publishedRevision ?? problem.revision}'),
        ),
    ];
  }

  Widget _trackAndLevel(List<CompetitionTrack> tracks) {
    final levels = tracks
        .where((track) => track.id == _trackId)
        .expand((track) => track.levels)
        .toList();
    return Column(
      children: [
        DropdownButtonFormField<int?>(
          initialValue: _trackId,
          decoration: const InputDecoration(labelText: '竞赛轨道（使用轨道知识点时必选）'),
          items: [
            const DropdownMenuItem<int?>(value: null, child: Text('不指定')),
            for (final track in tracks)
              DropdownMenuItem<int?>(value: track.id, child: Text(track.name)),
          ],
          onChanged: (value) => setState(() {
            _trackId = value;
            _level = '';
          }),
        ),
        DropdownButtonFormField<String>(
          initialValue: _level.isEmpty ? null : _level,
          decoration: const InputDecoration(labelText: '竞赛等级（轨道知识点必填）'),
          items: [
            const DropdownMenuItem(value: '', child: Text('不指定')),
            for (final level in levels)
              DropdownMenuItem(value: level.code, child: Text(level.name)),
          ],
          onChanged: (value) => setState(() => _level = value ?? ''),
        ),
      ],
    );
  }

  Widget _stageAndDifficulty() {
    return Row(
      children: [
        Expanded(
          child: DropdownButtonFormField<String>(
            initialValue: _stage,
            decoration: const InputDecoration(labelText: '学段'),
            items: const [
              DropdownMenuItem(value: 'primary', child: Text('小学')),
              DropdownMenuItem(value: 'junior', child: Text('初中')),
              DropdownMenuItem(value: 'senior', child: Text('高中')),
            ],
            onChanged: (value) => setState(() => _stage = value ?? 'junior'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: DropdownButtonFormField<int>(
            initialValue: _difficulty,
            decoration: const InputDecoration(labelText: '难度'),
            items: [
              for (var value = 1; value <= 5; value++)
                DropdownMenuItem(value: value, child: Text('$value')),
            ],
            onChanged: (value) => setState(() => _difficulty = value ?? 3),
          ),
        ),
      ],
    );
  }

  Widget _contestFields(List<CompetitionTag> tags) {
    final contests = tags.where((tag) => tag.facet == 'contest').toList();
    return Column(
      children: [
        DropdownButtonFormField<int>(
          initialValue: contests.any((tag) => tag.id == _contestTagId)
              ? _contestTagId
              : null,
          decoration: const InputDecoration(labelText: '赛事标签'),
          items: [
            for (final tag in contests)
              DropdownMenuItem(value: tag.id, child: Text(tag.name)),
          ],
          onChanged: (value) => setState(() => _contestTagId = value),
          validator: (value) => value == null ? '请选择赛事标签' : null,
        ),
        TextFormField(
          controller: _year,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: '年份'),
          validator: _required,
        ),
        if (_isProblem) ...[
          TextFormField(
            controller: _round,
            decoration: const InputDecoration(labelText: '轮次'),
          ),
          TextFormField(
            controller: _number,
            decoration: const InputDecoration(labelText: '题号'),
          ),
        ],
        if (_isProblem)
          TextFormField(
            controller: _sourceTitle,
            decoration: const InputDecoration(labelText: '来源名称'),
            validator: _required,
          ),
        if (_isProblem)
          TextFormField(
            controller: _sourceUrl,
            decoration: const InputDecoration(labelText: '来源 URL（可选）'),
          ),
        if (_isProblem)
          Wrap(
            spacing: 4,
            children: [
              for (final tag in tags.where((tag) => tag.facet == 'topic'))
                FilterChip(
                  label: Text(tag.name),
                  selected: _tagIds.contains(tag.id),
                  onSelected: (selected) => setState(() {
                    selected ? _tagIds.add(tag.id) : _tagIds.remove(tag.id);
                  }),
                ),
            ],
          ),
      ],
    );
  }

  Widget _partEditor(int index) {
    final part = _parts[index];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: part.label,
                    decoration: const InputDecoration(labelText: '小问标号'),
                    validator: _required,
                  ),
                ),
                if (_parts.length > 1)
                  IconButton(
                    onPressed: () =>
                        setState(() => _parts.removeAt(index).dispose()),
                    icon: const Icon(Icons.delete_outline),
                  ),
              ],
            ),
            TextFormField(
              controller: part.prompt,
              maxLines: 4,
              decoration: const InputDecoration(labelText: '小问题干'),
              validator: _required,
            ),
            TextFormField(
              controller: part.promptLatex,
              decoration: const InputDecoration(labelText: '小问 LaTeX（可选）'),
            ),
            DropdownButtonFormField<String>(
              initialValue: part.answerType,
              decoration: const InputDecoration(labelText: '作答类型'),
              items: const [
                DropdownMenuItem(value: 'choice', child: Text('选择')),
                DropdownMenuItem(value: 'numeric', child: Text('数值')),
                DropdownMenuItem(value: 'expression', child: Text('表达式')),
                DropdownMenuItem(value: 'short_text', child: Text('简答')),
                DropdownMenuItem(value: 'proof', child: Text('证明')),
                DropdownMenuItem(
                  value: 'program_output',
                  child: Text('程序输出（非代码评测）'),
                ),
              ],
              onChanged: (value) =>
                  setState(() => part.answerType = value ?? 'numeric'),
            ),
            if (part.answerType == 'choice')
              TextFormField(
                controller: part.options,
                maxLines: 4,
                decoration: const InputDecoration(labelText: '选项（每行一个，2–10 个）'),
                validator: _required,
              ),
            TextFormField(
              controller: part.answer,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: part.answerType == 'proof' ? '参考答案（证明题可留空）' : '参考答案',
              ),
              validator: part.answerType == 'proof' ? null : _required,
            ),
            TextFormField(
              controller: part.solution,
              maxLines: 4,
              decoration: const InputDecoration(labelText: '解析'),
              validator: _required,
            ),
            TextFormField(
              controller: part.maxScore,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: '满分（0–100）'),
              validator: _required,
            ),
            TextFormField(
              controller: part.rubric,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: '得分点（每行“描述|分值”；证明题必填，合计须等于满分）',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final body = _isProblem ? _problemBody() : _paperBody();
      final original = widget.original;
      final document = await widget.repository.saveContent(
        id: original?.id ?? const Uuid().v4(),
        kind: widget.kind,
        subjectId: _subjectId,
        baseRevision: original?.revision ?? 0,
        body: body,
      );
      if (mounted) Navigator.pop(context, document);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = friendlyErrorMessage(error);
          _saving = false;
        });
      }
    }
  }

  JsonObject _problemBody() {
    final kpIds = _kpIds.text
        .split(RegExp(r'[,，\s]+'))
        .where((value) => value.isNotEmpty)
        .map(int.tryParse)
        .whereType<int>()
        .toList();
    if (kpIds.isEmpty || kpIds.length > 10) {
      throw const FormatException('请输入 1–10 个有效知识点 ID');
    }
    final proposals = _proposals.text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (proposals.length > 3) throw const FormatException('最多提议 3 个新标签');
    final proposedTags = <JsonObject>[];
    for (var index = 0; index < proposals.length; index++) {
      final parts = proposals[index].split(':');
      if (parts.length != 2 ||
          !['contest', 'topic'].contains(parts[0]) ||
          parts[1].trim().isEmpty) {
        throw const FormatException('标签提议格式应为 contest:名称 或 topic:名称');
      }
      proposedTags.add({
        'key': 'proposal-${index + 1}',
        'facet': parts[0],
        'name': parts[1].trim(),
      });
    }
    final originalProblem = widget.original?.problem;
    final originalCode =
        originalProblem?.codeBlocks.map((block) => block.source).join('\n') ??
        '';
    return {
      'title': _title.text.trim(),
      'stem': {'text': _stem.text, 'latex': _stemLatex.text},
      'code_blocks': editorCodeBlocks(
        originalProblem,
        originalCode,
        _code.text,
      ),
      'images': originalProblem?.images ?? const <String>[],
      'parts': [for (final part in _parts) part.toJson()],
      'kp_ids': kpIds,
      if (_level.isNotEmpty) 'competition_level': _level,
      'stages': [_stage],
      'difficulty': _difficulty,
      'tag_ids': _tagIds.toList(),
      if (proposedTags.isNotEmpty) 'proposed_tags': proposedTags,
      'provenance': {
        'contest_tag_id': _contestTagId,
        'year': int.parse(_year.text.trim()),
        'round': _round.text.trim(),
        'problem_number': _number.text.trim(),
        'source_title': _sourceTitle.text.trim(),
        if (_sourceUrl.text.trim().isNotEmpty)
          'source_url': _sourceUrl.text.trim(),
      },
      'rights': _rightsBody(),
      'change_note': _changeNote.text.trim(),
    };
  }

  JsonObject _paperBody() {
    if (_paperProblemIds.isEmpty || _paperProblemIds.length > 60) {
      throw const FormatException('请选择 1–60 道已发布题目');
    }
    return {
      'title': _title.text.trim(),
      'contest_tag_id': _contestTagId,
      'year': int.parse(_year.text.trim()),
      'round': _round.text.trim(),
      'duration_minutes': int.parse(_duration.text.trim()),
      'stages': [_stage],
      if (_level.isNotEmpty) 'competition_level': _level,
      if (_trackId != null) 'track_id': _trackId,
      'sections': editorPaperSections(
        widget.original?.paper,
        _paperProblemIds,
        _publishedProblems,
      ),
      'instructions': _instructions.text,
      'rights': _rightsBody(),
      'change_note': _changeNote.text.trim(),
    };
  }

  JsonObject _rightsBody() => {
    'license': _license,
    if (_rightsHolder.text.trim().isNotEmpty)
      'rights_holder': _rightsHolder.text.trim(),
    if (_evidence.text.trim().isNotEmpty)
      'evidence_note': _evidence.text.trim(),
  };

  List<MapEntry<int, String>> _subjects() {
    final result = <int, String>{};
    for (final track in widget.tracks) {
      result[track.subjectId] = track.name;
    }
    if (widget.original != null) {
      result[widget.original!.subjectId] = '学科 ${widget.original!.subjectId}';
    }
    return result.entries.toList();
  }

  static String? _required(String? value) =>
      value == null || value.trim().isEmpty ? '必填' : null;
}

List<JsonObject> editorCodeBlocks(
  ContentProblem? original,
  String originalText,
  String editedText,
) {
  if (original != null && editedText == originalText) {
    return [
      for (final block in original.codeBlocks)
        {
          'language': block.language,
          'source': block.source,
          if (block.caption.isNotEmpty) 'caption': block.caption,
        },
    ];
  }
  if (editedText.trim().isEmpty) return <JsonObject>[];
  return [
    {'language': 'text', 'source': editedText},
  ];
}

List<JsonObject> editorPaperSections(
  ContentPaper? original,
  Set<String> selectedIds,
  List<ContentDocument> available,
) {
  final originalIds = <String>{
    if (original != null)
      for (final section in original.sections)
        for (final item in section.items) item.contentId,
  };
  if (original != null &&
      originalIds.length == selectedIds.length &&
      selectedIds.containsAll(originalIds)) {
    return [
      for (final section in original.sections)
        {
          'title': section.title,
          'items': [
            for (final item in section.items)
              {'content_id': item.contentId, 'revision': item.revision},
          ],
        },
    ];
  }
  final sections = <JsonObject>[];
  if (original != null) {
    for (final section in original.sections) {
      final items = [
        for (final item in section.items)
          if (selectedIds.contains(item.contentId))
            {'content_id': item.contentId, 'revision': item.revision},
      ];
      if (items.isNotEmpty) {
        sections.add({'title': section.title, 'items': items});
      }
    }
  }
  final additions = available.where(
    (document) =>
        selectedIds.contains(document.id) && !originalIds.contains(document.id),
  );
  if (additions.isNotEmpty) {
    if (sections.isEmpty) {
      sections.add({'title': '试题', 'items': <JsonObject>[]});
    }
    final existing = (sections.first['items'] as List).cast<JsonObject>();
    sections[0] = {
      'title': sections.first['title'],
      'items': [
        ...existing,
        for (final document in additions)
          {
            'content_id': document.id,
            'revision': document.publishedRevision ?? document.revision,
          },
      ],
    };
  }
  return sections;
}

class _ProblemPartDraft {
  _ProblemPartDraft({String label = '(1)'})
    : label = TextEditingController(text: label),
      prompt = TextEditingController(),
      promptLatex = TextEditingController(),
      options = TextEditingController(),
      answer = TextEditingController(),
      solution = TextEditingController(),
      maxScore = TextEditingController(text: '5'),
      rubric = TextEditingController();

  factory _ProblemPartDraft.fromModel(ContentProblemPart part) {
    final draft = _ProblemPartDraft(label: part.label);
    draft.prompt.text = part.prompt.text;
    draft.promptLatex.text = part.prompt.latex;
    draft.answerType = part.answerType.isEmpty ? 'numeric' : part.answerType;
    draft.options.text = part.options.join('\n');
    draft.answer.text = part.answer;
    draft.solution.text = part.solution;
    draft.maxScore.text = '${part.maxScore}';
    draft.rubric.text = part.rubric
        .map((item) => '${item.point}|${item.score}')
        .join('\n');
    return draft;
  }

  final TextEditingController label;
  final TextEditingController prompt;
  final TextEditingController promptLatex;
  final TextEditingController options;
  final TextEditingController answer;
  final TextEditingController solution;
  final TextEditingController maxScore;
  final TextEditingController rubric;
  String answerType = 'numeric';

  JsonObject toJson() {
    final score = double.tryParse(maxScore.text.trim());
    if (score == null || score <= 0 || score > 100) {
      throw const FormatException('小问满分须大于 0 且不超过 100');
    }
    final rubricItems = <JsonObject>[];
    var rubricScore = 0.0;
    for (final line
        in rubric.text
            .split('\n')
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)) {
      final separator = line.lastIndexOf('|');
      final value = separator < 0
          ? null
          : double.tryParse(line.substring(separator + 1));
      if (separator < 1 || value == null || value <= 0) {
        throw const FormatException('得分点格式应为“描述|正数分值”');
      }
      rubricItems.add({
        'point': line.substring(0, separator).trim(),
        'score': value,
      });
      rubricScore += value;
    }
    if (answerType == 'proof' && rubricItems.isEmpty ||
        rubricItems.isNotEmpty && rubricScore != score) {
      throw const FormatException('证明题必须有得分点，且得分点合计须等于小问满分');
    }
    final optionItems = options.text
        .split('\n')
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList();
    if (answerType == 'choice' &&
        (optionItems.length < 2 || optionItems.length > 10)) {
      throw const FormatException('选择题需要 2–10 个选项');
    }
    return {
      'label': label.text.trim(),
      'prompt': {'text': prompt.text, 'latex': promptLatex.text},
      'answer_type': answerType,
      if (optionItems.isNotEmpty) 'options': optionItems,
      'answer': answer.text,
      'solution': solution.text,
      'max_score': score,
      if (rubricItems.isNotEmpty) 'rubric': rubricItems,
    };
  }

  void dispose() {
    for (final controller in [
      label,
      prompt,
      promptLatex,
      options,
      answer,
      solution,
      maxScore,
      rubric,
    ]) {
      controller.dispose();
    }
  }
}
