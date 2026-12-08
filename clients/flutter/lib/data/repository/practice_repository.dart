import 'dart:async';

import 'package:dio/dio.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/core/sync/sync_api.dart';
import 'package:math_mistakes/core/sync/sync_engine.dart';
import 'package:math_mistakes/data/db/local_store.dart';

abstract interface class PracticeApi implements SyncApi {
  Future<CreatePracticeSetResponse> createPracticeSet(
    CreatePracticeSetRequest request, {
    CancelToken? cancelToken,
  });

  Future<PracticeSetPage> listPracticeSets({
    String status = '',
    String cursor = '',
    int limit = 20,
    CancelToken? cancelToken,
  });

  Future<PracticeSetDetail> getPracticeSet(
    String id, {
    CancelToken? cancelToken,
  });

  Future<SubmitAnswersResponse> submitPracticeAnswers(
    String setId,
    List<PracticeAnswer> answers, {
    CancelToken? cancelToken,
  });

  Future<PracticeSetResult> getPracticeResult(
    String setId, {
    CancelToken? cancelToken,
  });

  Future<Mistake> convertPracticeItemToMistake(
    String itemId, {
    CancelToken? cancelToken,
  });

  Future<void> reportPracticeProblem(
    String problemId, {
    String reason = '',
    List<String> categories = const <String>['OTHER'],
    CancelToken? cancelToken,
  });
}

class PracticeException implements Exception {
  const PracticeException(this.message);

  final String message;

  @override
  String toString() => message;
}

class PracticeSubmissionException implements Exception {
  const PracticeSubmissionException(this.message, {required this.queued});

  final String message;
  final bool queued;

  @override
  String toString() => message;
}

class PracticeRepository {
  PracticeRepository({
    required PracticeApi api,
    required LocalStore store,
    SyncEngine? syncEngine,
    DateTime Function()? clock,
    Future<void> Function(Duration delay)? sleeper,
    void Function()? onLocalChange,
  }) : _api = api,
       _store = store,
       _syncEngine = syncEngine ?? SyncEngine(api: api, store: store),
       _clock = clock ?? DateTime.now,
       _sleeper = sleeper ?? ((delay) => Future<void>.delayed(delay)),
       _onLocalChange = onLocalChange;

  final PracticeApi _api;
  final LocalStore _store;
  final SyncEngine _syncEngine;
  final DateTime Function() _clock;
  final Future<void> Function(Duration delay) _sleeper;
  final void Function()? _onLocalChange;

  Future<CreatePracticeSetResponse> createPracticeSet(
    CreatePracticeSetRequest request, {
    CancelToken? cancelToken,
  }) async {
    _validateCreateRequest(request);
    final subjects = await _store.fetchSubjects();
    if (subjects.isEmpty) {
      throw const PracticeException('暂无学科目录，请先同步知识目录');
    }
    if (request.source == PracticeSource.manual) {
      final mistakes = await _store.fetchMistakes();
      if (request.mistakeIds.any(
        (id) => !mistakes.any(
          (mistake) =>
              mistake.id == id &&
              subjects.any((subject) => subject.id == mistake.subjectId),
        ),
      )) {
        throw const PracticeException('来源错题或学科不可用，请同步后重新选择错题');
      }
    }
    if (request.source == PracticeSource.kp) {
      final points = await _store.fetchKnowledgePoints();
      if (!points.any(
        (point) =>
            point.id == request.kpId &&
            subjects.any((subject) => subject.id == point.subjectId),
      )) {
        throw const PracticeException('知识点不可用，请同步知识目录后重新选择');
      }
    }
    return _api.createPracticeSet(request, cancelToken: cancelToken);
  }

  Future<PracticeSetPage> listPracticeSets({
    String status = '',
    String cursor = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    try {
      return await _api.listPracticeSets(
        status: status,
        cursor: cursor,
        limit: limit,
        cancelToken: cancelToken,
      );
    } catch (_) {
      if (cursor.isEmpty) {
        return PracticeSetPage(
          items: await _store.fetchPracticeSets(),
          fromCache: true,
        );
      }
      rethrow;
    }
  }

  Future<List<PracticeSet>> listAllPracticeSets({
    String status = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final result = <PracticeSet>[];
    final seenCursors = <String>{};
    var cursor = '';
    while (true) {
      final page = await _api.listPracticeSets(
        status: status,
        cursor: cursor,
        limit: limit,
        cancelToken: cancelToken,
      );
      result.addAll(page.items);
      final nextCursor = page.nextCursor;
      if (nextCursor.isEmpty || !seenCursors.add(nextCursor)) {
        return List.unmodifiable(result);
      }
      cursor = nextCursor;
    }
  }

  Future<PracticeSetDetail> getPracticeSet(
    String id, {
    CancelToken? cancelToken,
  }) async {
    try {
      return await _api.getPracticeSet(id, cancelToken: cancelToken);
    } catch (_) {
      final cached = await _cachedPracticeSet(id);
      if (cached != null) {
        return cached;
      }
      rethrow;
    }
  }

  Future<PracticeSetDetail> waitForPracticeSet(
    String id, {
    Duration timeout = const Duration(seconds: 60),
    Duration pollInterval = const Duration(milliseconds: 2500),
    CancelToken? cancelToken,
  }) async {
    if (timeout < Duration.zero || pollInterval <= Duration.zero) {
      throw ArgumentError('Invalid practice polling duration.');
    }
    final stopwatch = Stopwatch()..start();
    while (true) {
      _throwIfCancelled(cancelToken);
      final detail = await getPracticeSet(id, cancelToken: cancelToken);
      _throwIfCancelled(cancelToken);
      if (detail.set.status == PracticeSetStatus.ready ||
          detail.set.status == PracticeSetStatus.inProgress ||
          detail.set.status == PracticeSetStatus.finished) {
        return detail;
      }
      if (detail.set.status == PracticeSetStatus.failed) {
        throw const PracticeException('练习生成失败，请重新创建');
      }
      final remaining = timeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('等待练习生成超时', timeout);
      }
      await _sleepCancelable(
        remaining < pollInterval ? remaining : pollInterval,
        cancelToken,
      );
    }
  }

  Future<SubmitAnswersResponse> submitPracticeAnswers(
    PracticeSetDetail detail,
    List<PracticeAnswer> answers, {
    CancelToken? cancelToken,
  }) async {
    var queued = 0;
    final attemptedAt = _clock().toUtc();
    for (final answer in answers) {
      final attemptId = answer.attemptId;
      if (attemptId == null || attemptId.isEmpty) {
        continue;
      }
      final problemId = detail.items
          .where((item) => item.itemId == answer.itemId)
          .map((item) => item.problem.id)
          .firstWhere((id) => true, orElse: () => '');
      if (problemId.isEmpty) {
        continue;
      }
      await _store.applyLocalMutation(
        SyncScopes.practiceData,
        Mutation(
          mutationId: attemptId,
          entityType: detail.set.source == PracticeSource.bank
              ? 'bank_practice_attempt'
              : 'practice_attempt',
          entityId: attemptId,
          op: SyncOps.create,
          clientUpdatedAt: attemptedAt,
          payload: {
            'item_id': answer.itemId,
            'problem_id': problemId,
            'user_answer': answer.userAnswer,
            'duration_ms': answer.durationMs,
            'attempted_at': _formatRfc3339(attemptedAt),
          },
        ),
      );
      queued += 1;
    }
    if (queued > 0) {
      _onLocalChange?.call();
    }
    try {
      final response = await _api.submitPracticeAnswers(
        detail.set.id,
        answers,
        cancelToken: cancelToken,
      );
      await _trySyncPracticeData();
      return response;
    } catch (_) {
      throw PracticeSubmissionException(
        queued > 0 ? '交卷失败，作答已保存在本地，可稍后重试' : '交卷失败，请检查网络后重试',
        queued: queued > 0,
      );
    }
  }

  Future<PracticeSetResult> getPracticeResult(
    String setId, {
    CancelToken? cancelToken,
  }) async {
    try {
      final result = await _api.getPracticeResult(
        setId,
        cancelToken: cancelToken,
      );
      final problemIds = <String, String>{};
      try {
        final detail = await _api.getPracticeSet(
          setId,
          cancelToken: cancelToken,
        );
        for (final item in detail.items) {
          problemIds[item.itemId] = item.problem.id;
        }
      } catch (_) {}
      return PracticeSetResult(
        set: result.set,
        earned: result.earned,
        total: result.total,
        maxTotal: result.maxTotal,
        items: result.items
            .map((item) {
              final problemId = problemIds[item.itemId] ?? '';
              if (item.problem.id.isNotEmpty || problemId.isEmpty) {
                return item;
              }
              return item.copyWith(
                problem: item.problem.copyWith(id: problemId),
              );
            })
            .toList(growable: false),
      );
    } catch (_) {
      final cached = await _cachedPracticeResult(setId);
      if (cached != null) {
        return cached;
      }
      rethrow;
    }
  }

  Future<Mistake> convertPracticeItemToMistake(
    String itemId, {
    CancelToken? cancelToken,
  }) async {
    final mistake = await _api.convertPracticeItemToMistake(
      itemId,
      cancelToken: cancelToken,
    );
    try {
      await _syncEngine.syncScope(SyncScopes.userData);
    } catch (_) {}
    return mistake;
  }

  Future<void> reportPracticeProblem(
    String problemId, {
    String reason = '',
    List<String> categories = const <String>['OTHER'],
    CancelToken? cancelToken,
  }) {
    if (reason.trim().runes.length > 500) {
      throw ArgumentError.value(reason, 'reason', 'Must be at most 500 runes.');
    }
    return _api.reportPracticeProblem(
      problemId,
      reason: reason.trim(),
      categories: categories,
      cancelToken: cancelToken,
    );
  }

  Future<void> refreshPracticeData() {
    return _syncEngine.syncScope(SyncScopes.practiceData);
  }

  Future<PracticeSetDetail?> _cachedPracticeSet(String setId) async {
    final sets = await _store.fetchPracticeSets();
    PracticeSet? set;
    for (final candidate in sets) {
      if (candidate.id == setId) {
        set = candidate;
        break;
      }
    }
    if (set == null) {
      return null;
    }
    final items = await _store.fetchPracticeItems(setId);
    final problems = await _store.generatedProblemsByIds(
      items.map((item) => item.problemId),
    );
    final problemById = {for (final problem in problems) problem.id: problem};
    return PracticeSetDetail(
      set: set,
      items: items
          .map((item) {
            final content = problemById[item.problemId]?.content;
            return PracticeItemView(
              itemId: item.id,
              seq: item.seq,
              problem: content == null
                  ? PracticeProblemView(id: item.problemId)
                  : PracticeProblemView.fromContent(item.problemId, content),
            );
          })
          .toList(growable: false),
      fromCache: true,
    );
  }

  Future<PracticeSetResult?> _cachedPracticeResult(String setId) async {
    final cached = await _cachedPracticeSet(setId);
    if (cached == null || cached.set.status != PracticeSetStatus.finished) {
      return null;
    }
    final items = await _store.fetchPracticeItems(setId);
    final problems = await _store.generatedProblemsByIds(
      items.map((item) => item.problemId),
    );
    final attempts = await _store.fetchPracticeAttempts();
    final latestAttemptByItem = <String, PracticeAttempt>{};
    for (final attempt in attempts) {
      latestAttemptByItem.putIfAbsent(attempt.itemId, () => attempt);
    }
    final problemById = {for (final problem in problems) problem.id: problem};
    return PracticeSetResult(
      set: cached.set,
      items: items
          .map((item) {
            final problem = problemById[item.problemId] ?? GeneratedProblem();
            final attempt = latestAttemptByItem[item.id];
            return PracticeResultItem(
              itemId: item.id,
              seq: item.seq,
              problem: problem,
              userAnswer: attempt?.userAnswer ?? '',
              isCorrect: attempt?.isCorrect,
              scoreRatio: attempt?.scoreRatio,
              gradedBy: attempt?.gradedBy ?? '',
              durationMs: attempt?.durationMs ?? 0,
              sourceMistakeId: item.mistakeId,
            );
          })
          .toList(growable: false),
      fromCache: true,
    );
  }

  Future<void> _trySyncPracticeData() async {
    try {
      await _syncEngine.syncScope(SyncScopes.practiceData);
    } catch (_) {}
  }

  Future<void> _sleepCancelable(
    Duration delay,
    CancelToken? cancelToken,
  ) async {
    if (cancelToken == null) {
      await _sleeper(delay);
      return;
    }
    await Future.any<void>([
      _sleeper(delay),
      cancelToken.whenCancel.then<void>((_) {}),
    ]);
    _throwIfCancelled(cancelToken);
  }

  static void _throwIfCancelled(CancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      throw const PracticeException('已取消等待练习生成');
    }
  }

  static void _validateCreateRequest(CreatePracticeSetRequest request) {
    if (!PracticeSource.values.contains(request.source)) {
      throw ArgumentError.value(
        request.source,
        'source',
        'Unsupported source.',
      );
    }
    if (request.source == PracticeSource.manual && request.mistakeIds.isEmpty) {
      throw ArgumentError('MANUAL requires at least one mistake.');
    }
    if (request.source == PracticeSource.kp &&
        (request.kpId == null || request.kpId! <= 0)) {
      throw ArgumentError('KP requires a knowledge point.');
    }
    if (request.source == PracticeSource.bank) {
      final byPaper = request.bankPaperId.isNotEmpty;
      if (request.bankRequestId.isEmpty ||
          byPaper == request.bankProblems.isNotEmpty ||
          (byPaper && request.bankPaperRevision < 1) ||
          request.bankProblems.length > 30) {
        throw ArgumentError(
          'BANK requires one paper or 1-30 problems and a stable request id.',
        );
      }
    }
    if (request.perMistake < 1 || request.perMistake > 5) {
      throw ArgumentError.value(
        request.perMistake,
        'perMistake',
        'Must be from 1 to 5.',
      );
    }
    if (request.timeLimitS != null && request.timeLimitS! <= 0) {
      throw ArgumentError.value(
        request.timeLimitS,
        'timeLimitS',
        'Must be positive.',
      );
    }
  }

  static String _formatRfc3339(DateTime value) {
    return value.toUtc().toIso8601String();
  }
}
