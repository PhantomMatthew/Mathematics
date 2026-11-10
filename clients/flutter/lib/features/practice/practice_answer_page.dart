import 'dart:async';

import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/core/practice/practice_draft.dart';
import 'package:math_mistakes/data/repository/practice_repository.dart';
import 'package:math_mistakes/features/practice/practice_result_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';
import 'package:math_mistakes/shared/math_formula.dart';
import 'package:math_mistakes/shared/protected_image.dart';
import 'package:uuid/uuid.dart';

class PracticeAnswerPage extends StatefulWidget {
  const PracticeAnswerPage({super.key, required this.setId});

  final String setId;

  @override
  State<PracticeAnswerPage> createState() => _PracticeAnswerPageState();
}

class _PracticeAnswerPageState extends State<PracticeAnswerPage> {
  final _subjectiveController = TextEditingController();
  PracticeRepository? _repository;
  PracticeSetDetail? _detail;
  PracticeDraft? _draft;
  Timer? _timer;
  int _index = 0;
  bool _loading = true;
  bool _submitting = false;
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
  void dispose() {
    _timer?.cancel();
    _subjectiveController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    return Scaffold(
      appBar: AppBar(title: const Text('练习答题')),
      body: _loading
          ? const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 12),
                  Text('等待套卷生成（每 2.5 秒查询）…'),
                ],
              ),
            )
          : detail == null
          ? _buildError()
          : _buildAnswer(detail),
    );
  }

  Widget _buildError() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(friendlyErrorMessage(_error ?? '练习加载失败')),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('retryPracticeLoadButton'),
            onPressed: _load,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildAnswer(PracticeSetDetail detail) {
    if (detail.items.isEmpty) {
      return const Center(child: Text('套卷已就绪，但没有可作答题目'));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 720;
        final content = Column(
          children: [
            if (detail.fromCache)
              const MaterialBanner(
                content: Text('当前为离线只读题目缓存，交卷将等待网络同步'),
                actions: [SizedBox.shrink()],
              ),
            Expanded(
              child: wide
                  ? Row(
                      children: [
                        SizedBox(
                          width: 160,
                          child: _buildQuestionNavigation(detail),
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: _buildCurrentQuestion(detail)),
                      ],
                    )
                  : Column(
                      children: [
                        SizedBox(
                          height: 64,
                          child: _buildQuestionNavigation(detail),
                        ),
                        Expanded(child: _buildCurrentQuestion(detail)),
                      ],
                    ),
            ),
            _buildSubmissionBar(detail),
          ],
        );
        return content;
      },
    );
  }

  Widget _buildQuestionNavigation(PracticeSetDetail detail) {
    return ListView(
      scrollDirection: _isWide(context) ? Axis.vertical : Axis.horizontal,
      padding: const EdgeInsets.all(8),
      children: [
        for (var index = 0; index < detail.items.length; index += 1)
          Padding(
            padding: const EdgeInsets.all(4),
            child: ChoiceChip(
              key: ValueKey('practiceQuestionNumber_${index + 1}'),
              label: Text('${index + 1}'),
              selected: index == _index,
              onSelected: (_) => _focus(index),
            ),
          ),
      ],
    );
  }

  Widget _buildCurrentQuestion(PracticeSetDetail detail) {
    final item = detail.items[_index];
    final draft = _draft!;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '第 ${_index + 1} / ${detail.items.length} 题'
            '${item.partLabel.isEmpty ? '' : ' ${item.partLabel}'}'
            '${item.maxScore <= 0 ? '' : ' · ${item.maxScore} 分'}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 16),
          Text(
            item.problem.stemText.isEmpty ? '（无文字题干）' : item.problem.stemText,
            key: const ValueKey('practiceProblemStem'),
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          if (item.problem.stemLatex.isNotEmpty) ...[
            const SizedBox(height: 8),
            MathFormula(item.problem.stemLatex),
          ],
          if (item.problem.partPromptText.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              item.problem.partPromptText,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ],
          if (item.problem.partPromptLatex.isNotEmpty) ...[
            const SizedBox(height: 8),
            MathFormula(item.problem.partPromptLatex),
          ],
          for (final image in item.problem.images) ...[
            const SizedBox(height: 8),
            ProtectedImage(image),
          ],
          for (final block in item.problem.codeBlocks) ...[
            const SizedBox(height: 8),
            Card(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SelectableText(
                  '${block.caption.isEmpty ? block.language : block.caption}\n${block.source}',
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
              ),
            ),
          ],
          const SizedBox(height: 20),
          if (item.problem.options.isNotEmpty)
            for (final option in item.problem.options)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ChoiceChip(
                  key: ValueKey('practiceOption_${item.itemId}_${option.key}'),
                  label: Text('${option.key}. ${option.text}'),
                  selected: draft.answerOf(item.itemId) == option.key,
                  onSelected: _submitting
                      ? null
                      : (_) => setState(
                          () => draft.answer(item.itemId, option.key),
                        ),
                ),
              )
          else
            TextField(
              key: const ValueKey('practiceSubjectiveField'),
              controller: _subjectiveController,
              enabled: !_submitting,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: '输入答案',
                alignLabelWithHint: true,
              ),
              onChanged: (value) => draft.answer(item.itemId, value),
            ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              friendlyErrorMessage(_error!),
              key: const ValueKey('practiceAnswerError'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('previousPracticeItemButton'),
                  onPressed: _index == 0 || _submitting
                      ? null
                      : () => _focus(_index - 1),
                  child: const Text('上一题'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('nextPracticeItemButton'),
                  onPressed: _index >= detail.items.length - 1 || _submitting
                      ? null
                      : () => _focus(_index + 1),
                  child: const Text('下一题'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSubmissionBar(PracticeSetDetail detail) {
    final draft = _draft!;
    return Material(
      elevation: 8,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('已作答 ${draft.answeredCount} / ${detail.items.length}'),
            if (draft.hasTimeLimit)
              Text(
                '剩余 ${_formatRemaining(draft.remainingSeconds)}',
                key: const ValueKey('practiceCountdown'),
              ),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: const ValueKey('submitPracticeAnswersButton'),
              onPressed: _submitting ? null : () => _submit(),
              icon: _submitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send),
              label: Text(_submitting ? '正在交卷…' : '交卷'),
            ),
          ],
        ),
      ),
    );
  }

  void _focus(int index) {
    final detail = _detail;
    final draft = _draft;
    if (detail == null ||
        draft == null ||
        index < 0 ||
        index >= detail.items.length) {
      return;
    }
    final item = detail.items[index];
    draft.focus(item.itemId);
    setState(() {
      _index = index;
      _subjectiveController.text = draft.answerOf(item.itemId);
      _error = null;
    });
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
      final detail = await repository.waitForPracticeSet(widget.setId);
      if (!mounted) {
        return;
      }
      if (detail.set.status == PracticeSetStatus.finished) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => PracticeResultPage(setId: widget.setId),
          ),
        );
        return;
      }
      _detail = detail;
      _draft = PracticeDraft(
        nowMs: () => DateTime.now().millisecondsSinceEpoch,
        attemptIdGenerator: const Uuid().v4,
        timeLimitSeconds: detail.set.timeLimitS,
      );
      _focus(0);
      _startTimerIfNeeded();
      setState(() => _loading = false);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error;
          _loading = false;
        });
      }
    }
  }

  void _startTimerIfNeeded() {
    final draft = _draft;
    if (draft == null || !draft.hasTimeLimit) {
      return;
    }
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        return;
      }
      setState(() {});
      if (draft.isExpired && !_submitting) {
        _timer?.cancel();
        _submit(auto: true);
      }
    });
  }

  Future<void> _submit({bool auto = false}) async {
    final repository = _repository;
    final detail = _detail;
    final draft = _draft;
    if (repository == null ||
        detail == null ||
        draft == null ||
        _submitting ||
        !draft.tryBeginSubmit()) {
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final answers = draft.export(
        detail.items.map((item) => item.itemId).toList(growable: false),
      );
      final response = await repository.submitPracticeAnswers(detail, answers);
      draft.completeSubmit();
      _timer?.cancel();
      if (mounted) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) =>
                PracticeResultPage(setId: detail.set.id, submission: response),
          ),
        );
      }
    } catch (error) {
      draft.releaseSubmit();
      if (mounted) {
        setState(() => _error = error);
        if (auto && draft.hasTimeLimit) {
          _startTimerIfNeeded();
        }
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  bool _isWide(BuildContext context) {
    return MediaQuery.sizeOf(context).width >= 720;
  }

  static String _formatRemaining(int seconds) {
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    return '$minutes:${rest.toString().padLeft(2, '0')}';
  }
}
