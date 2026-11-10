import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/data/repository/competition_repository.dart';
import 'package:math_mistakes/features/classes/async_section.dart';
import 'package:math_mistakes/shared/error_message.dart';

class AssignmentAnswerReviewPage extends StatefulWidget {
  const AssignmentAnswerReviewPage({
    super.key,
    required this.repository,
    required this.assignmentId,
    required this.studentId,
    required this.studentName,
  });

  final CompetitionRepository repository;
  final String assignmentId;
  final String studentId;
  final String studentName;

  @override
  State<AssignmentAnswerReviewPage> createState() =>
      _AssignmentAnswerReviewPageState();
}

class _AssignmentAnswerReviewPageState
    extends State<AssignmentAnswerReviewPage> {
  PracticeSetResult? _result;
  final Map<String, TextEditingController> _scores = {};
  final Map<String, TextEditingController> _comments = {};
  bool _loading = true;
  bool _saving = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final controller in [..._scores.values, ..._comments.values]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.repository.assignmentAnswers(
        widget.assignmentId,
        widget.studentId,
      );
      for (final item in result.items) {
        _scores.putIfAbsent(item.itemId, () => TextEditingController());
        _comments.putIfAbsent(item.itemId, () => TextEditingController());
        _scores[item.itemId]!.text =
            '${((item.effectiveScoreRatio ?? 0) * 100).round()}';
        _comments[item.itemId]!.text = item.review?.comment ?? '';
      }
      if (mounted) setState(() => _result = result);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return Scaffold(
      appBar: AppBar(title: Text('${widget.studentName}的作答')),
      body: Column(
        children: [
          if (_loading || _saving) const LinearProgressIndicator(),
          if (_error != null)
            MaterialBanner(
              content: Text(friendlyErrorMessage(_error!)),
              actions: [TextButton(onPressed: _load, child: const Text('重试'))],
            ),
          Expanded(
            child: result == null
                ? const SizedBox.shrink()
                : ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Card(
                        child: ListTile(
                          title: Text(result.set.title),
                          subtitle: Text(
                            '总分 ${result.set.score ?? '待定'} / 满分 ${result.maxTotal ?? '待定'}；人工评分优先于自动得分',
                          ),
                        ),
                      ),
                      for (final item in result.items) _item(item),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _item(PracticeResultItem item) {
    final ratio = item.effectiveScoreRatio;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '第 ${item.seq} 题 ${item.partLabel} · 满分 ${item.maxScore}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(
              item.problem.content.partPromptText.isEmpty
                  ? item.problem.content.stemText
                  : item.problem.content.partPromptText,
            ),
            const SizedBox(height: 8),
            Text('学生答案：${item.userAnswer.isEmpty ? '（未作答）' : item.userAnswer}'),
            if (item.problem.content.answer.isNotEmpty)
              Text('参考答案：${item.problem.content.answer}'),
            if (item.problem.content.analysis.isNotEmpty)
              Text('解析：${item.problem.content.analysis}'),
            if (item.provisional) const Text('当前为暂定得分'),
            if (item.review != null) Text('人工评分版本 ${item.review!.version}'),
            TextField(
              controller: _scores[item.itemId],
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText:
                    '得分率（0–100，当前 ${ratio == null ? '未判' : (ratio * 100).round()}%）',
              ),
            ),
            TextField(
              controller: _comments[item.itemId],
              maxLines: 3,
              maxLength: 2000,
              decoration: const InputDecoration(labelText: '教师评语'),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _saving || item.attemptId.isEmpty
                  ? null
                  : () => _review(item),
              child: Text(item.review == null ? '提交评分' : '更新评分'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _review(PracticeResultItem item) async {
    final percent = double.tryParse(_scores[item.itemId]!.text.trim());
    if (percent == null || percent < 0 || percent > 100) {
      showMessage(context, '得分率须在 0–100 之间');
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.repository.reviewAssignmentAnswer(
        assignmentId: widget.assignmentId,
        studentId: widget.studentId,
        attemptId: item.attemptId,
        scoreRatio: percent / 100,
        comment: _comments[item.itemId]!.text.trim(),
        expectedVersion: item.review?.version ?? 0,
      );
      await _load();
      if (mounted) showMessage(context, '评分已保存');
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}
