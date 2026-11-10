import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/competition.dart';
import 'package:math_mistakes/core/models/json_utils.dart';
import 'package:math_mistakes/data/repository/competition_repository.dart';
import 'package:math_mistakes/features/classes/async_section.dart';
import 'package:math_mistakes/shared/error_message.dart';

class ContentDetailPage extends StatefulWidget {
  const ContentDetailPage({
    super.key,
    required this.repository,
    required this.document,
    required this.reviewing,
    required this.tags,
    this.onStartPaper,
    this.onAssignPaper,
    this.onEdit,
  });

  final CompetitionRepository repository;
  final ContentDocument document;
  final bool reviewing;
  final List<CompetitionTag> tags;
  final VoidCallback? onStartPaper;
  final VoidCallback? onAssignPaper;
  final VoidCallback? onEdit;

  @override
  State<ContentDetailPage> createState() => _ContentDetailPageState();
}

class _ContentDetailPageState extends State<ContentDetailPage> {
  late ContentDocument _document = widget.document;
  bool _loading = false;
  bool _acting = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _reload(reveal: false);
  }

  Future<void> _reload({required bool reveal}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final document = await widget.repository.getContent(
        _document.id,
        _document.kind,
        reveal: reveal,
      );
      if (mounted) setState(() => _document = document);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final document = _document;
    return Scaffold(
      appBar: AppBar(
        title: Text(document.title),
        actions: [
          IconButton(
            onPressed: _loading ? null : () => _reload(reveal: false),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            onPressed: _history,
            tooltip: '版本历史',
            icon: const Icon(Icons.history),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading || _acting) const LinearProgressIndicator(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  document.title,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    Chip(label: Text(document.kind == 'paper' ? '试卷' : '题目')),
                    Chip(label: Text('修订 ${document.revision}')),
                    Chip(label: Text(document.status)),
                    if (document.origin.isNotEmpty)
                      Chip(label: Text(document.origin)),
                  ],
                ),
                if (document.reviewNote.isNotEmpty)
                  Card(
                    child: ListTile(
                      title: const Text('审核意见'),
                      subtitle: Text(document.reviewNote),
                    ),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      friendlyErrorMessage(_error!),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                if (document.problem != null) _problem(document.problem!),
                if (document.paper != null) _paper(document.paper!),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (document.problem != null)
                      OutlinedButton.icon(
                        onPressed: _loading
                            ? null
                            : () => _reload(reveal: true),
                        icon: const Icon(Icons.visibility_outlined),
                        label: const Text('展开答案与解析'),
                      ),
                    if (widget.onStartPaper != null)
                      FilledButton.icon(
                        onPressed: widget.onStartPaper,
                        icon: const Icon(Icons.quiz_outlined),
                        label: const Text('开始整套练习'),
                      ),
                    if (widget.onAssignPaper != null)
                      OutlinedButton.icon(
                        onPressed: widget.onAssignPaper,
                        icon: const Icon(Icons.assignment_outlined),
                        label: const Text('布置为作业'),
                      ),
                    if (widget.onEdit != null &&
                        (document.status == 'draft' ||
                            document.status == 'changes_requested'))
                      OutlinedButton.icon(
                        onPressed: widget.onEdit,
                        icon: const Icon(Icons.edit),
                        label: const Text('编辑新修订'),
                      ),
                    if (!widget.reviewing &&
                        (document.status == 'draft' ||
                            document.status == 'changes_requested'))
                      FilledButton(
                        onPressed: _acting ? null : _submit,
                        child: const Text('提交独立审核'),
                      ),
                    if (widget.reviewing && document.status == 'in_review')
                      FilledButton(
                        onPressed: _acting ? null : _review,
                        child: const Text('审核'),
                      ),
                    if (widget.reviewing && document.status == 'approved')
                      FilledButton(
                        onPressed: _acting ? null : _publish,
                        child: const Text('发布'),
                      ),
                    if (document.publishedRevision != null)
                      OutlinedButton(
                        onPressed: _acting ? null : _withdraw,
                        child: const Text('下架'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _problem(ContentProblem problem) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        Text(problem.stem.text, style: Theme.of(context).textTheme.titleMedium),
        if (problem.stem.latex.isNotEmpty) SelectableText(problem.stem.latex),
        for (final block in problem.codeBlocks)
          Card(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                '${block.language}\n${block.source}',
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ),
          ),
        for (final part in problem.parts)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${part.label}（${part.maxScore} 分 · ${part.answerType}）',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Text(part.prompt.text),
                  if (part.prompt.latex.isNotEmpty)
                    SelectableText(part.prompt.latex),
                  if (part.options.isNotEmpty)
                    Text('选项：${part.options.join(' / ')}'),
                  if (part.answer.isNotEmpty) Text('参考答案：${part.answer}'),
                  if (part.solution.isNotEmpty) Text('解析：${part.solution}'),
                  for (final rubric in part.rubric)
                    Text('得分点：${rubric.point}（${rubric.score} 分）'),
                ],
              ),
            ),
          ),
        _rights(problem.rights, problem.provenance),
        if (problem.proposedTags.isNotEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                '待审核标签提议：${problem.proposedTags.map((tag) => '${tag.facet}:${tag.name}').join('、')}',
              ),
            ),
          ),
      ],
    );
  }

  Widget _paper(ContentPaper paper) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        Text('${paper.year} · ${paper.round} · ${paper.durationMinutes} 分钟'),
        if (paper.instructions.isNotEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(paper.instructions),
            ),
          ),
        for (var index = 0; index < paper.sections.length; index++)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${index + 1}. ${paper.sections[index].title}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  for (final item in paper.sections[index].items)
                    Text(
                      '题目 ${item.contentId} · 修订 ${item.revision}',
                      style: const TextStyle(fontFamily: 'monospace'),
                    ),
                ],
              ),
            ),
          ),
        _rights(paper.rights, {'year': paper.year, 'round': paper.round}),
      ],
    );
  }

  Widget _rights(JsonObject rights, JsonObject provenance) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('来源与权利', style: Theme.of(context).textTheme.titleSmall),
            if ('${provenance['source_title'] ?? ''}'.isNotEmpty)
              Text('来源：${provenance['source_title']}'),
            if (provenance['year'] != null) Text('年份：${provenance['year']}'),
            Text('许可：${rights['license'] ?? '未填写'}'),
            if ('${rights['rights_holder'] ?? ''}'.isNotEmpty)
              Text('权利人：${rights['rights_holder']}'),
            if ('${rights['evidence_note'] ?? ''}'.isNotEmpty)
              Text('权利证据：${rights['evidence_note']}'),
          ],
        ),
      ),
    );
  }

  Future<void> _submit() async {
    setState(() => _acting = true);
    try {
      final document = await widget.repository.submitContent(_document);
      if (mounted) {
        setState(() => _document = document);
        showMessage(context, '已提交独立审核');
      }
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _review() async {
    final result = await showDialog<_ReviewDecision>(
      context: context,
      builder: (_) => _ReviewDialog(document: _document, tags: widget.tags),
    );
    if (result == null) return;
    setState(() => _acting = true);
    try {
      final document = await widget.repository.reviewContent(
        _document,
        decision: result.decision,
        comment: result.comment,
        tagResolutions: result.resolutions,
      );
      if (mounted) setState(() => _document = document);
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _publish() async {
    setState(() => _acting = true);
    try {
      final document = await widget.repository.publishContent(_document);
      if (mounted) {
        setState(() => _document = document);
        showMessage(context, '已发布');
      }
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _withdraw() async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('下架内容'),
        content: TextField(
          controller: controller,
          maxLines: 3,
          decoration: const InputDecoration(labelText: '原因（必填）'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('下架'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null || reason.isEmpty) return;
    setState(() => _acting = true);
    try {
      final document = await widget.repository.withdrawContent(
        _document,
        reason,
      );
      if (mounted) setState(() => _document = document);
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _history() async {
    try {
      final items = await widget.repository.contentHistory(_document);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('版本历史'),
          content: SizedBox(
            width: 480,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final item in items)
                  ListTile(
                    title: Text('修订 ${item['revision']} · ${item['status']}'),
                    subtitle: Text(
                      '${item['review_note'] ?? item['change_note'] ?? ''} ${item['created_at'] ?? ''}',
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    }
  }
}

class _ReviewDecision {
  const _ReviewDecision(this.decision, this.comment, this.resolutions);
  final String decision;
  final String comment;
  final List<JsonObject> resolutions;
}

class _ReviewDialog extends StatefulWidget {
  const _ReviewDialog({required this.document, required this.tags});
  final ContentDocument document;
  final List<CompetitionTag> tags;

  @override
  State<_ReviewDialog> createState() => _ReviewDialogState();
}

class _ReviewDialogState extends State<_ReviewDialog> {
  final _comment = TextEditingController();
  final Map<String, String> _decisions = {};
  final Map<String, int?> _mergeIds = {};

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final proposed =
        widget.document.problem?.proposedTags ?? const <ContentProposedTag>[];
    return AlertDialog(
      title: const Text('独立审核'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _comment,
              maxLines: 4,
              maxLength: 2000,
              decoration: const InputDecoration(labelText: '审核意见（必填）'),
            ),
            for (final tag in proposed) ...[
              Text('标签提议：${tag.facet} / ${tag.name}'),
              DropdownButtonFormField<String>(
                initialValue: _decisions[tag.key] ?? 'accept',
                items: const [
                  DropdownMenuItem(value: 'accept', child: Text('接受为新标签')),
                  DropdownMenuItem(value: 'merge', child: Text('合并到已有标签')),
                  DropdownMenuItem(value: 'reject', child: Text('拒绝提议')),
                ],
                onChanged: (value) =>
                    setState(() => _decisions[tag.key] = value ?? 'accept'),
              ),
              if ((_decisions[tag.key] ?? 'accept') == 'merge')
                DropdownButtonFormField<int>(
                  initialValue: _mergeIds[tag.key],
                  decoration: const InputDecoration(labelText: '已有标签'),
                  items: [
                    for (final existing in widget.tags.where(
                      (item) => item.facet == tag.facet,
                    ))
                      DropdownMenuItem(
                        value: existing.id,
                        child: Text(existing.name),
                      ),
                  ],
                  onChanged: (value) =>
                      setState(() => _mergeIds[tag.key] = value),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        OutlinedButton(
          onPressed: () => _finish('request_changes'),
          child: const Text('要求修改'),
        ),
        FilledButton(
          onPressed: () => _finish('approve'),
          child: const Text('批准'),
        ),
      ],
    );
  }

  void _finish(String decision) {
    final comment = _comment.text.trim();
    if (comment.isEmpty) return;
    final resolutions = <JsonObject>[];
    if (decision == 'approve') {
      for (final tag
          in widget.document.problem?.proposedTags ??
              const <ContentProposedTag>[]) {
        final resolution = _decisions[tag.key] ?? 'accept';
        if (resolution == 'merge' && _mergeIds[tag.key] == null) return;
        resolutions.add({
          'key': tag.key,
          'decision': resolution,
          if (resolution == 'merge') 'tag_id': _mergeIds[tag.key],
        });
      }
    }
    Navigator.pop(context, _ReviewDecision(decision, comment, resolutions));
  }
}
