import 'dart:convert';

import 'json_utils.dart';
import 'mistake.dart';

abstract final class PracticeSource {
  static const String manual = 'MANUAL';
  static const String kp = 'KP';
  static const String smart = 'SMART';
  static const String bank = 'BANK';

  static const List<String> values = [manual, kp, smart, bank];
}

abstract final class PracticeSetStatus {
  static const String generating = 'GENERATING';
  static const String ready = 'READY';
  static const String inProgress = 'IN_PROGRESS';
  static const String finished = 'FINISHED';
  static const String failed = 'FAILED';
}

abstract final class GradedBy {
  static const String auto = 'AUTO';
  static const String llm = 'LLM';
  static const String review = 'REVIEW';
  static const String manual = 'MANUAL';
}

class PracticeSet {
  PracticeSet({
    required this.id,
    this.title = '',
    this.source = '',
    this.subjectId = 0,
    this.status = '',
    this.totalCount = 0,
    this.timeLimitS,
    this.score,
    DateTime? createdAt,
    DateTime? finishedAt,
    this.syncSeq = 0,
  }) : createdAt = createdAt?.toUtc(),
       finishedAt = finishedAt?.toUtc();

  factory PracticeSet.fromJson(JsonObject json) {
    return PracticeSet(
      id: jsonString(json, 'id'),
      title: jsonString(json, 'title'),
      source: jsonString(json, 'source'),
      subjectId: jsonInt(json, 'subject_id'),
      status: jsonString(json, 'status'),
      totalCount: jsonInt(json, 'total_count'),
      timeLimitS: tryJsonInt(json['time_limit_s']),
      score: tryJsonDouble(json['score']),
      createdAt: parseRfc3339(json['created_at']),
      finishedAt: parseRfc3339(json['finished_at']),
      syncSeq: jsonInt(json, 'sync_seq'),
    );
  }

  final String id;
  final String title;
  final String source;
  final int subjectId;
  final String status;
  final int totalCount;
  final int? timeLimitS;
  final double? score;
  final DateTime? createdAt;
  final DateTime? finishedAt;
  final int syncSeq;

  JsonObject toJson() {
    return {
      'id': id,
      'title': title,
      'source': source,
      'subject_id': subjectId,
      'status': status,
      'total_count': totalCount,
      'time_limit_s': timeLimitS,
      'score': score,
      'created_at': formatRfc3339(createdAt),
      'finished_at': formatRfc3339(finishedAt),
      'sync_seq': syncSeq,
    };
  }
}

class PracticeProblemView {
  const PracticeProblemView({
    this.id = '',
    this.stemText = '',
    this.stemLatex = '',
    this.images = const <String>[],
    this.options = const <ChoiceOption>[],
    this.codeBlocks = const <ProblemCodeBlock>[],
    this.answerType = '',
    this.partPromptText = '',
    this.partPromptLatex = '',
  });

  factory PracticeProblemView.fromJson(JsonObject json) {
    return PracticeProblemView(
      id: jsonString(json, 'id'),
      stemText: jsonString(json, 'stem_text'),
      stemLatex: jsonString(json, 'stem_latex'),
      images: jsonStringList(json, 'images'),
      options: jsonList(json, 'options')
          .map((value) => ChoiceOption.fromJson(asJsonObject(value)))
          .toList(growable: false),
      codeBlocks: jsonList(json, 'code_blocks')
          .map((value) => ProblemCodeBlock.fromJson(asJsonObject(value)))
          .toList(growable: false),
      answerType: jsonString(json, 'answer_type'),
      partPromptText: jsonString(json, 'part_prompt_text'),
      partPromptLatex: jsonString(json, 'part_prompt_latex'),
    );
  }

  factory PracticeProblemView.fromContent(String id, MistakeContent content) {
    return PracticeProblemView(
      id: id,
      stemText: content.stemText,
      stemLatex: content.stemLatex,
      images: content.images,
      options: content.options,
      codeBlocks: content.codeBlocks,
      answerType: content.answerType,
      partPromptText: content.partPromptText,
      partPromptLatex: content.partPromptLatex,
    );
  }

  final String id;
  final String stemText;
  final String stemLatex;
  final List<String> images;
  final List<ChoiceOption> options;
  final List<ProblemCodeBlock> codeBlocks;
  final String answerType;
  final String partPromptText;
  final String partPromptLatex;
}

class PracticeItemView {
  const PracticeItemView({
    required this.itemId,
    this.seq = 0,
    this.problem = const PracticeProblemView(),
    this.partLabel = '',
    this.maxScore = 0,
    this.groupSeq = 0,
    this.bankContentId = '',
  });

  factory PracticeItemView.fromJson(JsonObject json) {
    return PracticeItemView(
      itemId: jsonString(json, 'item_id'),
      seq: jsonInt(json, 'seq'),
      problem: PracticeProblemView.fromJson(asJsonObject(json['problem'])),
      partLabel: jsonString(json, 'part_label'),
      maxScore: jsonDouble(json, 'max_score'),
      groupSeq: jsonInt(json, 'group_seq'),
      bankContentId: jsonString(json, 'bank_content_id'),
    );
  }

  final String itemId;
  final int seq;
  final PracticeProblemView problem;
  final String partLabel;
  final double maxScore;
  final int groupSeq;
  final String bankContentId;
}

class GeneratedProblem {
  GeneratedProblem({
    this.id = '',
    this.taskId = '',
    this.mistakeId = '',
    this.content = const MistakeContent(),
    this.confidenceScore = 0,
    this.verifyMethod = '',
    this.status = 'ACTIVE',
    this.simhash,
    this.aiGenerated = true,
    DateTime? createdAt,
    this.syncSeq = 0,
  }) : createdAt = createdAt?.toUtc();

  factory GeneratedProblem.fromJson(JsonObject json) {
    return GeneratedProblem(
      id: jsonString(json, 'id'),
      taskId: jsonString(json, 'task_id'),
      mistakeId: jsonString(json, 'mistake_id'),
      content: _problemContentFromJson(json['content']),
      confidenceScore: _flexibleDouble(json['confidence_score']) ?? 0,
      verifyMethod: _flexibleString(json['verify_method']),
      status: jsonString(json, 'status', 'ACTIVE'),
      simhash: _flexibleInt(json['simhash']),
      aiGenerated: json['ai_generated'] is bool
          ? json['ai_generated'] as bool
          : true,
      createdAt: parseRfc3339(json['created_at']),
      syncSeq: jsonInt(json, 'sync_seq'),
    );
  }

  final String id;
  final String taskId;
  final String mistakeId;
  final MistakeContent content;
  final double confidenceScore;
  final String verifyMethod;
  final String status;
  final int? simhash;
  final bool aiGenerated;
  final DateTime? createdAt;
  final int syncSeq;

  GeneratedProblem copyWith({String? id}) {
    return GeneratedProblem(
      id: id ?? this.id,
      taskId: taskId,
      mistakeId: mistakeId,
      content: content,
      confidenceScore: confidenceScore,
      verifyMethod: verifyMethod,
      status: status,
      simhash: simhash,
      aiGenerated: aiGenerated,
      createdAt: createdAt,
      syncSeq: syncSeq,
    );
  }
}

class PracticeItem {
  const PracticeItem({
    required this.id,
    this.setId = '',
    this.problemId = '',
    this.mistakeId = '',
    this.seq = 0,
    this.syncSeq = 0,
  });

  factory PracticeItem.fromJson(JsonObject json) {
    return PracticeItem(
      id: jsonString(json, 'id'),
      setId: jsonString(json, 'set_id'),
      problemId: jsonString(json, 'problem_id'),
      mistakeId: jsonString(json, 'mistake_id'),
      seq: jsonInt(json, 'seq'),
      syncSeq: jsonInt(json, 'sync_seq'),
    );
  }

  final String id;
  final String setId;
  final String problemId;
  final String mistakeId;
  final int seq;
  final int syncSeq;
}

class PracticeAttempt {
  PracticeAttempt({
    required this.id,
    this.itemId = '',
    this.problemId = '',
    this.userId = '',
    this.userAnswer = '',
    this.isCorrect,
    this.scoreRatio,
    this.gradedBy = '',
    this.gradingComment = '',
    this.durationMs = 0,
    this.reported = false,
    DateTime? attemptedAt,
    this.syncSeq = 0,
  }) : attemptedAt = attemptedAt?.toUtc();

  factory PracticeAttempt.fromJson(JsonObject json) {
    return PracticeAttempt(
      id: jsonString(json, 'id'),
      itemId: jsonString(json, 'item_id'),
      problemId: jsonString(json, 'problem_id'),
      userId: jsonString(json, 'user_id'),
      userAnswer: _flexibleString(json['user_answer']),
      isCorrect: _flexibleBool(json['is_correct']),
      scoreRatio: parseScoreRatio(json['score_ratio']),
      gradedBy: _flexibleString(json['graded_by']),
      gradingComment: jsonString(json, 'grading_comment'),
      durationMs: _flexibleInt(json['duration_ms']) ?? 0,
      reported: jsonBool(json, 'reported'),
      attemptedAt: parseRfc3339(json['attempted_at']),
      syncSeq: jsonInt(json, 'sync_seq'),
    );
  }

  final String id;
  final String itemId;
  final String problemId;
  final String userId;
  final String userAnswer;
  final bool? isCorrect;
  final double? scoreRatio;
  final String gradedBy;
  final String gradingComment;
  final int durationMs;
  final bool reported;
  final DateTime? attemptedAt;
  final int syncSeq;
}

/// Score ratios at or above this count as fully correct (matches the server).
const double fullScoreThreshold = 0.999;

/// Parses a 0..1 score ratio; missing/invalid values stay null (old behavior).
double? parseScoreRatio(Object? value) {
  final ratio = tryJsonDouble(value);
  if (ratio == null || ratio.isNaN || ratio < 0 || ratio > 1) {
    return null;
  }
  return ratio;
}

class RubricPoint {
  const RubricPoint({this.point = '', this.awarded = false, this.reason = ''});

  factory RubricPoint.fromJson(JsonObject json) {
    return RubricPoint(
      point: jsonString(json, 'point'),
      awarded: jsonBool(json, 'awarded'),
      reason: jsonString(json, 'reason'),
    );
  }

  final String point;
  final bool awarded;
  final String reason;
}

enum PracticeOutcome { pending, correct, partial, wrong }

class AttemptReview {
  const AttemptReview({
    this.attemptId = '',
    this.reviewerId = '',
    this.scoreRatio = 0,
    this.comment = '',
    this.version = 0,
  });

  factory AttemptReview.fromJson(JsonObject json) => AttemptReview(
    attemptId: jsonString(json, 'attempt_id'),
    reviewerId: jsonString(json, 'reviewer_id'),
    scoreRatio: jsonDouble(json, 'score_ratio'),
    comment: jsonString(json, 'comment'),
    version: jsonInt(json, 'version'),
  );

  final String attemptId;
  final String reviewerId;
  final double scoreRatio;
  final String comment;
  final int version;
}

class PracticeResultItem {
  const PracticeResultItem({
    required this.itemId,
    this.seq = 0,
    required this.problem,
    this.userAnswer = '',
    this.isCorrect,
    this.scoreRatio,
    this.rubric = const <RubricPoint>[],
    this.gradedBy = '',
    this.gradingComment = '',
    this.durationMs = 0,
    this.sourceMistakeId = '',
    this.partLabel = '',
    this.maxScore = 0,
    this.provisional = false,
    this.review,
    this.attemptId = '',
  });

  factory PracticeResultItem.fromJson(JsonObject json) {
    final rubric = json['rubric'];
    return PracticeResultItem(
      itemId: jsonString(json, 'item_id'),
      seq: jsonInt(json, 'seq'),
      problem: GeneratedProblem.fromJson(asJsonObject(json['problem'])),
      userAnswer: jsonString(json, 'user_answer'),
      isCorrect: json['is_correct'] as bool?,
      scoreRatio: parseScoreRatio(json['score_ratio']),
      rubric: rubric is List
          ? rubric
                .whereType<Map<Object?, Object?>>()
                .map((value) => RubricPoint.fromJson(asJsonObject(value)))
                .toList(growable: false)
          : const <RubricPoint>[],
      gradedBy: jsonString(json, 'graded_by'),
      gradingComment: jsonString(json, 'grading_comment'),
      durationMs: jsonInt(json, 'duration_ms'),
      sourceMistakeId: jsonString(json, 'source_mistake_id'),
      partLabel: jsonString(json, 'part_label'),
      maxScore: jsonDouble(json, 'max_score'),
      provisional: jsonBool(json, 'provisional'),
      review: json['review'] == null
          ? null
          : AttemptReview.fromJson(asJsonObject(json['review'])),
      attemptId: jsonString(json, 'attempt_id'),
    );
  }

  final String itemId;
  final int seq;
  final GeneratedProblem problem;
  final String userAnswer;
  final bool? isCorrect;
  final double? scoreRatio;
  final List<RubricPoint> rubric;
  final String gradedBy;
  final String gradingComment;
  final int durationMs;
  final String sourceMistakeId;
  final String partLabel;
  final double maxScore;
  final bool provisional;
  final AttemptReview? review;
  final String attemptId;

  double? get effectiveScoreRatio => review?.scoreRatio ?? scoreRatio;

  /// Partial only when a ratio strictly between 0 and full marks is present;
  /// without score_ratio this falls back to the is_correct behavior.
  PracticeOutcome get outcome {
    final ratio = effectiveScoreRatio;
    if (isCorrect == null && ratio == null) {
      return PracticeOutcome.pending;
    }
    if (ratio != null) {
      if (ratio >= fullScoreThreshold) return PracticeOutcome.correct;
      return ratio > 0 ? PracticeOutcome.partial : PracticeOutcome.wrong;
    }
    return isCorrect! ? PracticeOutcome.correct : PracticeOutcome.wrong;
  }

  PracticeResultItem copyWith({GeneratedProblem? problem}) {
    return PracticeResultItem(
      itemId: itemId,
      seq: seq,
      problem: problem ?? this.problem,
      userAnswer: userAnswer,
      isCorrect: isCorrect,
      scoreRatio: scoreRatio,
      rubric: rubric,
      gradedBy: gradedBy,
      gradingComment: gradingComment,
      durationMs: durationMs,
      sourceMistakeId: sourceMistakeId,
      partLabel: partLabel,
      maxScore: maxScore,
      provisional: provisional,
      review: review,
      attemptId: attemptId,
    );
  }
}

class CreatePracticeSetRequest {
  const CreatePracticeSetRequest({
    required this.source,
    this.mistakeIds = const <String>[],
    this.kpId,
    this.perMistake = 2,
    this.timeLimitS,
    this.bankPaperId = '',
    this.bankPaperRevision = 0,
    this.bankProblems = const <JsonObject>[],
    this.bankRequestId = '',
  });

  final String source;
  final List<String> mistakeIds;
  final int? kpId;
  final int perMistake;
  final int? timeLimitS;
  final String bankPaperId;
  final int bankPaperRevision;
  final List<JsonObject> bankProblems;
  final String bankRequestId;

  JsonObject toJson() {
    return {
      'source': source,
      if (source == PracticeSource.manual) 'mistake_ids': mistakeIds,
      if (source == PracticeSource.kp && kpId != null) 'kp_id': kpId,
      'per_mistake': perMistake,
      if (timeLimitS != null) 'time_limit_s': timeLimitS,
      if (source == PracticeSource.bank) ...{
        if (bankPaperId.isNotEmpty) 'bank_paper_id': bankPaperId,
        if (bankPaperId.isNotEmpty) 'bank_paper_revision': bankPaperRevision,
        if (bankProblems.isNotEmpty) 'bank_problems': bankProblems,
        'bank_request_id': bankRequestId,
      },
    };
  }
}

class CreatePracticeSetResponse {
  const CreatePracticeSetResponse({
    required this.setId,
    this.status = PracticeSetStatus.generating,
  });

  factory CreatePracticeSetResponse.fromJson(JsonObject json) {
    return CreatePracticeSetResponse(
      setId: jsonString(json, 'set_id'),
      status: jsonString(json, 'status', PracticeSetStatus.generating),
    );
  }

  final String setId;
  final String status;
}

class PracticeSetPage {
  const PracticeSetPage({
    this.items = const <PracticeSet>[],
    this.nextCursor = '',
    this.hasMore = false,
    this.fromCache = false,
  });

  factory PracticeSetPage.fromJson(JsonObject json) {
    return PracticeSetPage(
      items: jsonList(json, 'items')
          .map((value) => PracticeSet.fromJson(asJsonObject(value)))
          .toList(growable: false),
      nextCursor: jsonString(json, 'next_cursor'),
      hasMore: jsonBool(json, 'has_more'),
    );
  }

  final List<PracticeSet> items;
  final String nextCursor;
  final bool hasMore;
  final bool fromCache;
}

class PracticeSetDetail {
  const PracticeSetDetail({
    required this.set,
    this.items = const <PracticeItemView>[],
    this.fromCache = false,
  });

  factory PracticeSetDetail.fromJson(JsonObject json) {
    return PracticeSetDetail(
      set: PracticeSet.fromJson(asJsonObject(json['set'])),
      items: jsonList(json, 'items')
          .map((value) => PracticeItemView.fromJson(asJsonObject(value)))
          .toList(growable: false),
    );
  }

  final PracticeSet set;
  final List<PracticeItemView> items;
  final bool fromCache;
}

class PracticeAnswer {
  const PracticeAnswer({
    required this.itemId,
    this.userAnswer = '',
    this.durationMs = 0,
    this.attemptId,
  });

  final String itemId;
  final String userAnswer;
  final int durationMs;
  final String? attemptId;

  JsonObject toJson() {
    return {
      'item_id': itemId,
      'user_answer': userAnswer,
      'duration_ms': durationMs,
      if (attemptId != null && attemptId!.isNotEmpty) 'attempt_id': attemptId,
    };
  }
}

class SubmitAnswersResponse {
  const SubmitAnswersResponse({
    this.gradedAuto = 0,
    this.pendingLlm = 0,
    this.preliminaryScore = 0,
  });

  factory SubmitAnswersResponse.fromJson(JsonObject json) {
    return SubmitAnswersResponse(
      gradedAuto: jsonInt(json, 'graded_auto'),
      pendingLlm: jsonInt(json, 'pending_llm'),
      preliminaryScore: jsonDouble(json, 'preliminary_score'),
    );
  }

  final int gradedAuto;
  final int pendingLlm;
  final double preliminaryScore;
}

class PracticeSetResult {
  const PracticeSetResult({
    required this.set,
    this.items = const <PracticeResultItem>[],
    this.earned,
    this.total,
    this.maxTotal,
    this.fromCache = false,
  });

  factory PracticeSetResult.fromJson(JsonObject json) {
    return PracticeSetResult(
      set: PracticeSet.fromJson(asJsonObject(json['set'])),
      items: jsonList(json, 'items')
          .map((value) => PracticeResultItem.fromJson(asJsonObject(value)))
          .toList(growable: false),
      earned: tryJsonDouble(json['earned']),
      total: tryJsonInt(json['total']),
      maxTotal: tryJsonDouble(json['max_total']),
    );
  }

  /// Weighted points over graded items; null when the server omitted it.
  final double? earned;

  /// Number of graded items; null when the server omitted it.
  final int? total;

  /// Full weighted score of the paper.
  final double? maxTotal;
  final PracticeSet set;
  final List<PracticeResultItem> items;
  final bool fromCache;
}

MistakeContent _problemContentFromJson(Object? value) {
  if (value is String) {
    if (value.isEmpty) {
      return const MistakeContent();
    }
    final decoded = utf8.decode(base64Decode(value));
    return MistakeContent.fromJson(asJsonObject(jsonDecode(decoded)));
  }
  return MistakeContent.fromJson(asJsonObject(value));
}

String _flexibleString(Object? value) {
  if (value is Map) {
    final json = asJsonObject(value);
    return json['String'] as String? ?? json['string'] as String? ?? '';
  }
  return value is String ? value : '';
}

int? _flexibleInt(Object? value) {
  if (value is Map) {
    final json = asJsonObject(value);
    return tryJsonInt(
      json['Int64'] ?? json['Int32'] ?? json['int64'] ?? json['int32'],
    );
  }
  return tryJsonInt(value);
}

double? _flexibleDouble(Object? value) {
  if (value is Map) {
    final json = asJsonObject(value);
    return tryJsonDouble(
      json['Float64'] ?? json['Float32'] ?? json['float64'] ?? json['float32'],
    );
  }
  return tryJsonDouble(value);
}

bool? _flexibleBool(Object? value) {
  if (value is Map) {
    final json = asJsonObject(value);
    return (json['Bool'] ?? json['bool']) as bool?;
  }
  return value as bool?;
}
