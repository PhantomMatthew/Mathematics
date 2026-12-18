import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/review.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';
import 'package:math_mistakes/shared/math_formula.dart';

class ReviewPage extends StatefulWidget {
  const ReviewPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  AppRepository? _repository;
  int _loadedRevision = -1;
  int _loadGeneration = 0;
  bool _loading = true;
  bool _revealed = false;
  bool _submitting = false;
  Object? _error;
  List<DueReviewItem> _queue = const [];
  final Stopwatch _answerStopwatch = Stopwatch();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context);
    final revision = AppScope.controllerOf(context).dataRevision;
    if (_repository != repository || _loadedRevision != revision) {
      _repository = repository;
      _loadedRevision = revision;
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: widget.embedded ? null : AppBar(title: const Text('今日复习')),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_queue.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _error == null ? '今日没有到期复习' : friendlyErrorMessage(_error!),
          ),
        ),
      );
    }
    final item = _queue.first;
    final mistake = item.mistake;
    return SingleChildScrollView(
      key: ValueKey('reviewCard_${item.plan.id}'),
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '到期队列 · 剩余 ${_queue.length} 题',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('题干', style: Theme.of(context).textTheme.labelLarge),
                      const SizedBox(height: 8),
                      Text(
                        mistake.content.stemText,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      if (mistake.content.stemLatex.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        MathFormula(mistake.content.stemLatex),
                      ],
                      if (_revealed) ...[
                        const Divider(height: 32),
                        Text(
                          '答案',
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          mistake.content.answer,
                          key: const ValueKey('revealedAnswer'),
                        ),
                        if (mistake.content.analysis.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          Text(
                            '解析',
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                          const SizedBox(height: 8),
                          Text(mistake.content.analysis),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              if (!_revealed)
                FilledButton.tonal(
                  key: const ValueKey('revealAnswerButton'),
                  onPressed: _submitting ? null : _revealAnswer,
                  child: const Text('显示答案'),
                )
              else ...[
                Text(
                  '这道题记得怎么样？',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    OutlinedButton(
                      key: const ValueKey('gradeForgotButton'),
                      onPressed: _submitting
                          ? null
                          : () => _submit(Grade.forgot),
                      child: const Text('忘记'),
                    ),
                    OutlinedButton(
                      key: const ValueKey('gradeFuzzyButton'),
                      onPressed: _submitting
                          ? null
                          : () => _submit(Grade.fuzzy),
                      child: const Text('模糊'),
                    ),
                    FilledButton(
                      key: const ValueKey('gradeRememberedButton'),
                      onPressed: _submitting
                          ? null
                          : () => _submit(Grade.remembered),
                      child: _submitting
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('记得'),
                    ),
                  ],
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 16),
                Text(
                  friendlyErrorMessage(_error!),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _load() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    final generation = ++_loadGeneration;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final queue = await repository.fetchDueReviewQueue();
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        _queue = queue;
        _revealed = false;
        _answerStopwatch
          ..stop()
          ..reset();
      });
    } catch (error) {
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _error = error;
          _queue = const [];
        });
      }
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  void _revealAnswer() {
    setState(() {
      _revealed = true;
      _answerStopwatch.start();
    });
  }

  Future<void> _submit(String grade) async {
    if (_submitting || !_revealed || _queue.isEmpty) {
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    _answerStopwatch.stop();
    try {
      await AppScope.repositoryOf(context).submitReview(
        _queue.first.plan,
        grade,
        durationMs: _answerStopwatch.elapsedMilliseconds,
      );
      if (!mounted) {
        return;
      }
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('复习结果已保存')));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
        _answerStopwatch.start();
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }
}
