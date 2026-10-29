import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class MistakeFormDialog extends StatefulWidget {
  const MistakeFormDialog({
    super.key,
    this.original,
    required this.subjects,
    this.knowledgePoints = const <KnowledgePoint>[],
    this.tags = const <Tag>[],
  });

  final Mistake? original;
  final List<Subject> subjects;
  final List<KnowledgePoint> knowledgePoints;
  final List<Tag> tags;

  @override
  State<MistakeFormDialog> createState() => _MistakeFormDialogState();
}

class _MistakeFormDialogState extends State<MistakeFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _stemController;
  late final TextEditingController _stemLatexController;
  late final TextEditingController _answerController;
  late final TextEditingController _myAnswerController;
  late final TextEditingController _analysisController;
  late final Set<String> _selectedTagIds;
  late final Set<int> _selectedKpIds;
  late int _difficulty;
  int? _subjectId;
  bool _saving = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    final original = widget.original;
    _stemController = TextEditingController(
      text: original?.content.stemText ?? '',
    );
    _stemLatexController = TextEditingController(
      text: original?.content.stemLatex ?? '',
    );
    _answerController = TextEditingController(
      text: original?.content.answer ?? '',
    );
    _myAnswerController = TextEditingController(
      text: original?.content.myAnswer ?? '',
    );
    _analysisController = TextEditingController(
      text: original?.content.analysis ?? '',
    );
    _selectedTagIds = (original?.tagIds ?? const <String>[]).toSet();
    _selectedKpIds = (original?.kpIds ?? const <int>[]).toSet();
    _difficulty = original == null || original.difficulty == 0
        ? 3
        : original.difficulty;
    _subjectId =
        original?.subjectId ??
        (widget.subjects.length == 1 ? widget.subjects.single.id : null);
    if (!widget.subjects.any((subject) => subject.id == _subjectId)) {
      _subjectId = null;
      _selectedKpIds.clear();
    }
    _selectedKpIds.removeWhere(
      (id) => !widget.knowledgePoints.any(
        (point) => point.id == id && point.subjectId == _subjectId,
      ),
    );
  }

  @override
  void dispose() {
    _stemController.dispose();
    _stemLatexController.dispose();
    _answerController.dispose();
    _myAnswerController.dispose();
    _analysisController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final subjects = [...widget.subjects];
    final original = widget.original;
    subjects.sort((left, right) {
      final byOrder = (left.sortOrder ?? 0).compareTo(right.sortOrder ?? 0);
      return byOrder != 0 ? byOrder : left.name.compareTo(right.name);
    });
    return AlertDialog(
      title: Text(original == null ? '新建错题' : '编辑错题'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<int>(
                  key: const ValueKey('mistakeSubjectField'),
                  initialValue: _subjectId,
                  decoration: const InputDecoration(labelText: '学科'),
                  items: [
                    for (final subject in subjects)
                      DropdownMenuItem(
                        value: subject.id,
                        child: Text(subject.name),
                      ),
                  ],
                  onChanged: _saving ? null : _setSubject,
                  validator: (value) =>
                      subjects.any((subject) => subject.id == value)
                      ? null
                      : '请选择有效学科，请先同步知识目录',
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('mistakeStemField'),
                  controller: _stemController,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: '题干',
                    alignLabelWithHint: true,
                  ),
                  validator: (value) =>
                      (value?.trim().isEmpty ?? true) ? '请输入题干' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('mistakeStemLatexField'),
                  controller: _stemLatexController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: '题干 LaTeX（可选）',
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('mistakeAnswerField'),
                  controller: _answerController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: '答案',
                    alignLabelWithHint: true,
                  ),
                  validator: (value) =>
                      (value?.trim().isEmpty ?? true) ? '请输入答案' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('mistakeMyAnswerField'),
                  controller: _myAnswerController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: '我的错误答案（可选）',
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('mistakeAnalysisField'),
                  controller: _analysisController,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: '解析（可选）',
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  key: const ValueKey('mistakeDifficultyField'),
                  initialValue: _difficulty,
                  decoration: const InputDecoration(labelText: '难度'),
                  items: [
                    for (var value = 1; value <= 5; value += 1)
                      DropdownMenuItem(
                        value: value,
                        child: Text('$value${_difficultyLabel(value)}'),
                      ),
                  ],
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _difficulty = value ?? 3),
                ),
                const SizedBox(height: 16),
                _buildKnowledgePointSelector(),
                const SizedBox(height: 12),
                _buildTagSelector(),
                if (subjects.isEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('暂无学科目录，请先同步知识目录'),
                ],
                if (_errorText != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _errorText!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('saveMistakeButton'),
          onPressed: _saving || subjects.isEmpty ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('保存'),
        ),
      ],
    );
  }

  Widget _buildKnowledgePointSelector() {
    final points = widget.knowledgePoints
        .where((point) => point.subjectId == _subjectId)
        .toList();
    points.sort((left, right) {
      final byOrder = (left.sortOrder ?? 0).compareTo(right.sortOrder ?? 0);
      if (byOrder != 0) {
        return byOrder;
      }
      final byName = left.name.compareTo(right.name);
      return byName != 0 ? byName : left.id.compareTo(right.id);
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('知识点', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        if (_subjectId == null)
          const Text('请先选择学科')
        else if (points.isEmpty)
          const Text('当前学科暂无知识点')
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final point in points)
                FilterChip(
                  key: ValueKey('mistakeKnowledgePoint_${point.id}'),
                  label: Text(point.name),
                  selected: _selectedKpIds.contains(point.id),
                  onSelected: _saving
                      ? null
                      : (selected) => setState(() {
                          selected
                              ? _selectedKpIds.add(point.id)
                              : _selectedKpIds.remove(point.id);
                        }),
                ),
            ],
          ),
      ],
    );
  }

  Widget _buildTagSelector() {
    final tags = [...widget.tags];
    for (final id in _selectedTagIds) {
      if (tags.every((tag) => tag.id != id)) {
        tags.add(Tag(id: id, userId: '', name: '标签 $id'));
      }
    }
    tags.sort((left, right) {
      final byOrder = left.sortOrder.compareTo(right.sortOrder);
      if (byOrder != 0) {
        return byOrder;
      }
      final byName = left.name.compareTo(right.name);
      return byName != 0 ? byName : left.id.compareTo(right.id);
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('标签', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        if (tags.isEmpty)
          const Text('暂无标签，可在标签管理中创建')
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final tag in tags)
                FilterChip(
                  key: ValueKey('mistakeTag_${tag.id}'),
                  label: Text(tag.name),
                  selected: _selectedTagIds.contains(tag.id),
                  onSelected: _saving
                      ? null
                      : (selected) => setState(() {
                          selected
                              ? _selectedTagIds.add(tag.id)
                              : _selectedTagIds.remove(tag.id);
                        }),
                ),
            ],
          ),
      ],
    );
  }

  void _setSubject(int? value) {
    setState(() {
      _subjectId = value;
      _selectedKpIds.removeWhere(
        (id) => !widget.knowledgePoints.any(
          (point) => point.id == id && point.subjectId == value,
        ),
      );
    });
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    setState(() {
      _saving = true;
      _errorText = null;
    });
    try {
      final repository = AppScope.repositoryOf(context);
      final original = widget.original;
      final mistake = original == null
          ? await repository.createMistake(
              subjectId: _subjectId!,
              stemText: _stemController.text,
              stemLatex: _stemLatexController.text,
              answer: _answerController.text,
              myAnswer: _myAnswerController.text,
              analysis: _analysisController.text,
              difficulty: _difficulty,
              tagIds: _selectedTagIds.toList(growable: false),
              kpIds: _selectedKpIds.toList(growable: false),
            )
          : await repository.updateMistake(
              original,
              subjectId: _subjectId,
              stemText: _stemController.text,
              stemLatex: _stemLatexController.text,
              answer: _answerController.text,
              myAnswer: _myAnswerController.text,
              analysis: _analysisController.text,
              difficulty: _difficulty,
              tagIds: _selectedTagIds.toList(growable: false),
              kpIds: _selectedKpIds.toList(growable: false),
            );
      if (mounted) {
        Navigator.pop(context, mistake);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _errorText = friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  static String _difficultyLabel(int value) {
    return switch (value) {
      1 => ' · 很简单',
      2 => ' · 简单',
      3 => ' · 中等',
      4 => ' · 困难',
      _ => ' · 很困难',
    };
  }
}
