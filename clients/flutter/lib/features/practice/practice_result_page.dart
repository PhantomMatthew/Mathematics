import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/data/repository/practice_repository.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';
import 'package:math_mistakes/shared/math_formula.dart';

class PracticeResultPage extends StatefulWidget {
  const PracticeResultPage({super.key, required this.setId, this.submission});

  final String setId;
  final SubmitAnswersResponse? submission;

  @override
  State<PracticeResultPage> createState() => _PracticeResultPageState();
}

class _PracticeResultPageState extends State<PracticeResultPage> {
  PracticeRepository? _repository;
  PracticeSetResult? _result;
  bool _loading = true;
  bool _acting = false;
  Object? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context).practice;
    if (_repository != repository) {
      _repository = repository;
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return Scaffold(
      appBar: AppBar(
        title: const Text('练习成绩'),
        actions: [
          IconButton(
            key: const ValueKey('refreshPracticeResultButton'),
            tooltip: '手动刷新成绩',
            onPressed: _loading || _acting ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : result == null
          ? _buildError()
          : _buildResult(result),
    );
  }

  Widget _buildError() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(friendlyErrorMessage(_error ?? '成绩加载失败')),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('retryPracticeResultButton'),
            onPressed: _load,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildResult(PracticeSetResult result) {
    final pending = result.items
        .where((item) => item.outcome == PracticeOutcome.pending)
        .length;
    final earned = result.earned;
    final total = result.total;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (result.fromCache)
          const MaterialBanner(
            content: Text('当前显示离线只读成绩缓存'),
            actions: [SizedBox.shrink()],
          ),
        if (widget.submission != null)
          Card(
            key: const ValueKey('practiceSubmissionSummary'),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '交卷概况：自动判分 ${widget.submission!.gradedAuto} 题，'
                'pending_llm=${widget.submission!.pendingLlm}，'
                '暂定得分 ${widget.submission!.preliminaryScore}',
              ),
            ),
          ),
        Card(
          child: ListTile(
            title: Text(
              result.set.score == null ? '暂未出分' : '得分 ${result.set.score}',
            ),
            subtitle: Text(
              '${result.set.status} · 已判 ${total ?? 0} 题 · 待判 $pending 题'
              '${pending == 0 ? '' : '（pending_llm=$pending）'}',
            ),
            trailing: earned != null
                ? Text(
                    '${result.set.source == PracticeSource.bank ? '得分' : '得分比例'} ${formatScoreNumber(earned)}/${formatScoreNumber(result.maxTotal ?? total?.toDouble() ?? 0)}',
                    key: const ValueKey('practiceScoreRatioText'),
                  )
                : null,
          ),
        ),
        if (result.set.status != PracticeSetStatus.finished)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('套卷尚未 FINISHED，答案与解析暂不显示；可手动刷新。'),
            ),
          ),
        for (final item in result.items) _buildItem(result, item),
      ],
    );
  }

  Widget _buildItem(PracticeSetResult result, PracticeResultItem item) {
    final finished = result.set.status == PracticeSetStatus.finished;
    final outcome = item.outcome;
    final status = outcomeLabel(item);
    final scheme = Theme.of(context).colorScheme;
    final statusColor = switch (outcome) {
      PracticeOutcome.partial => Colors.orange.shade800,
      PracticeOutcome.wrong => scheme.error,
      _ => null,
    };
    final statusIcon = switch (outcome) {
      PracticeOutcome.correct => Icons.check_circle_outline,
      PracticeOutcome.partial => Icons.timelapse,
      PracticeOutcome.wrong => Icons.cancel_outlined,
      PracticeOutcome.pending => Icons.hourglass_empty,
    };
    final showRubric = finished && item.rubric.isNotEmpty;
    return Card(
      key: ValueKey('practiceResultItem_${item.itemId}'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              label: '第 ${item.seq} 题，$status',
              excludeSemantics: true,
              child: Row(
                children: [
                  Icon(statusIcon, size: 18, color: statusColor),
                  const SizedBox(width: 6),
                  Text(
                    '第 ${item.seq} 题${item.partLabel.isEmpty ? '' : ' ${item.partLabel}'} · $status'
                    '${item.maxScore <= 0 ? '' : ' · ${formatScoreNumber((item.effectiveScoreRatio ?? 0) * item.maxScore)}/${formatScoreNumber(item.maxScore)} 分'}',
                    key: ValueKey('practiceOutcome_${item.itemId}'),
                    style: TextStyle(color: statusColor),
                  ),
                ],
              ),
            ),
            if (showRubric) ...[
              const SizedBox(height: 8),
              Text('得分点', style: Theme.of(context).textTheme.labelLarge),
              for (final point in item.rubric)
                Semantics(
                  label:
                      '${point.awarded ? '得分' : '未得分'}：${point.point}'
                      '${point.reason.isEmpty ? '' : '，${point.reason}'}',
                  excludeSemantics: true,
                  container: true,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        point.awarded
                            ? Icons.check_circle_outline
                            : Icons.cancel_outlined,
                        size: 16,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          point.reason.isEmpty
                              ? point.point
                              : '${point.point}（${point.reason}）',
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 8),
            Text(item.problem.content.stemText),
            if (item.problem.content.stemLatex.isNotEmpty) ...[
              const SizedBox(height: 8),
              MathFormula(item.problem.content.stemLatex),
            ],
            if (item.problem.content.partPromptText.isNotEmpty)
              Text('小问：${item.problem.content.partPromptText}'),
            for (final block in item.problem.content.codeBlocks)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: SelectableText(
                  block.source,
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
              ),
            const SizedBox(height: 8),
            Text('我的答案：${item.userAnswer}'),
            Text('判分方式：${item.gradedBy.isEmpty ? '待定' : item.gradedBy}'),
            if (item.provisional) const Text('暂定得分，可能仍需人工复核'),
            if (item.review != null)
              Text(
                '教师评分：${(item.review!.scoreRatio * 100).round()}% · ${item.review!.comment}',
              ),
            Text('耗时：${item.durationMs} ms'),
            if (finished) ...[
              const SizedBox(height: 8),
              if (outcome != PracticeOutcome.pending &&
                  item.gradingComment.trim().isNotEmpty)
                Text('判分反馈：${item.gradingComment}'),
              Text('参考答案：${item.problem.content.answer}'),
              if (item.problem.content.analysis.isNotEmpty)
                Text('解析：${item.problem.content.analysis}'),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (outcome == PracticeOutcome.wrong ||
                    outcome == PracticeOutcome.partial)
                  OutlinedButton.icon(
                    key: ValueKey('convertPracticeItem_${item.itemId}'),
                    onPressed: _acting ? null : () => _convert(item),
                    icon: const Icon(Icons.playlist_add),
                    label: const Text('转为错题'),
                  ),
                OutlinedButton.icon(
                  key: ValueKey('reportPracticeProblem_${item.itemId}'),
                  onPressed: _acting ? null : () => _report(item),
                  icon: const Icon(Icons.flag_outlined),
                  label: const Text('举报题目'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _load() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await repository.getPracticeResult(widget.setId);
      if (mounted) {
        setState(() => _result = result);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _convert(PracticeResultItem item) async {
    setState(() => _acting = true);
    try {
      await AppScope.repositoryOf(
        context,
      ).practice.convertPracticeItemToMistake(item.itemId);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已转为错题，等待同步下行')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    } finally {
      if (mounted) {
        setState(() => _acting = false);
      }
    }
  }

  Future<void> _report(PracticeResultItem item) async {
    if (item.problem.id.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('题目 ID 尚未同步，请稍后手动刷新')));
      return;
    }
    final report = await showDialog<({String reason, List<String> categories})>(
      context: context,
      builder: (context) => const _ReportProblemDialog(),
    );
    if (!mounted || report == null) {
      return;
    }
    setState(() => _acting = true);
    try {
      await AppScope.repositoryOf(context).practice.reportPracticeProblem(
        item.problem.id,
        reason: report.reason,
        categories: report.categories,
      );
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已提交题目举报')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    } finally {
      if (mounted) {
        setState(() => _acting = false);
      }
    }
  }
}

String formatScoreNumber(double value) {
  final fixed = value.toStringAsFixed(1);
  return fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed;
}

/// Label for an item's outcome; partial credit shows the percentage.
String outcomeLabel(PracticeResultItem item) {
  switch (item.outcome) {
    case PracticeOutcome.pending:
      return '判分中';
    case PracticeOutcome.correct:
      return '答对';
    case PracticeOutcome.wrong:
      return '答错';
    case PracticeOutcome.partial:
      final percent = (item.effectiveScoreRatio! * 100).round().clamp(1, 99);
      return '部分正确（得分 $percent%）';
  }
}

class _ReportProblemDialog extends StatefulWidget {
  const _ReportProblemDialog();

  @override
  State<_ReportProblemDialog> createState() => _ReportProblemDialogState();
}

class _ReportProblemDialogState extends State<_ReportProblemDialog> {
  final _reasonController = TextEditingController();
  final Set<String> _categories = {'OTHER'};

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const labels = {
      'WRONG_ANSWER': '答案错误',
      'BAD_STEM': '题干问题',
      'DUPLICATE': '重复题目',
      'OTHER': '其他',
    };
    return AlertDialog(
      title: const Text('举报题目'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final entry in labels.entries)
            CheckboxListTile(
              value: _categories.contains(entry.key),
              onChanged: (selected) => setState(() {
                selected ?? false
                    ? _categories.add(entry.key)
                    : _categories.remove(entry.key);
              }),
              title: Text(entry.value),
              controlAffinity: ListTileControlAffinity.leading,
            ),
          TextField(
            key: const ValueKey('reportReasonField'),
            controller: _reasonController,
            maxLines: 3,
            maxLength: 500,
            decoration: const InputDecoration(labelText: '补充说明（可选）'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('confirmReportProblemButton'),
          onPressed: _categories.isEmpty
              ? null
              : () => Navigator.pop(context, (
                  reason: _reasonController.text,
                  categories: _categories.toList(growable: false),
                )),
          child: const Text('提交举报'),
        ),
      ],
    );
  }
}
