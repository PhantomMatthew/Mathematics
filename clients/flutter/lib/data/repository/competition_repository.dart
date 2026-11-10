import 'package:math_mistakes/core/models/competition.dart';
import 'package:math_mistakes/core/models/json_utils.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/core/models/practice.dart';

typedef CompetitionRequest =
    Future<JsonObject> Function(
      String path, {
      String method,
      JsonObject? body,
      String? expectedScope,
    });

class CompetitionRepository {
  const CompetitionRepository(this._request, this._scope);

  final CompetitionRequest _request;
  final String? Function() _scope;

  Future<JsonObject> _call(
    String path, {
    String method = 'GET',
    JsonObject? body,
  }) {
    return _request(path, method: method, body: body, expectedScope: _scope());
  }

  Future<CompetitionTrackPage> listTracks({int subjectId = 0}) async {
    final query = subjectId > 0 ? '?subject_id=$subjectId' : '';
    return CompetitionTrackPage.fromJson(
      await _call('/competition/tracks$query'),
    );
  }

  Future<CompetitionTrack> setEnrollment(int trackId, bool joined) async {
    final json = await _call(
      '/competition/tracks/$trackId/enrollment',
      method: 'PUT',
      body: {'joined': joined},
    );
    return CompetitionTrack.fromJson(asJsonObject(json['track']));
  }

  Future<CompetitionTree> getTree(int trackId) async {
    return CompetitionTree.fromJson(
      await _call('/competition/tracks/$trackId/tree'),
    );
  }

  Future<CompetitionTagPage> listTags({
    int subjectId = 0,
    String facet = '',
    String cursor = '',
  }) async {
    final query = Uri(
      queryParameters: {
        if (subjectId > 0) 'subject_id': '$subjectId',
        if (facet.isNotEmpty) 'facet': facet,
        if (cursor.isNotEmpty) 'cursor': cursor,
        'limit': '200',
      },
    ).query;
    return CompetitionTagPage.fromJson(await _call('/competition/tags?$query'));
  }

  Future<ContentPage> listContent({
    required String kind,
    String scope = 'published',
    int subjectId = 0,
    int trackId = 0,
    int tagId = 0,
    int kpId = 0,
    int year = 0,
    String level = '',
    String stage = '',
    String cursor = '',
  }) async {
    final query = Uri(
      queryParameters: {
        'kind': kind,
        'scope': scope,
        'limit': '50',
        if (subjectId > 0) 'subject_id': '$subjectId',
        if (trackId > 0) 'track_id': '$trackId',
        if (tagId > 0) 'tag_id': '$tagId',
        if (kpId > 0) 'kp_id': '$kpId',
        if (year > 0) 'year': '$year',
        if (level.isNotEmpty) 'level': level,
        if (stage.isNotEmpty) 'stage': stage,
        if (cursor.isNotEmpty) 'cursor': cursor,
      },
    ).query;
    return ContentPage.fromJson(await _call('/knowledge/content?$query'));
  }

  Future<ContentDocument> getContent(
    String id,
    String kind, {
    bool reveal = false,
  }) async {
    final query = Uri(
      queryParameters: {'kind': kind, if (reveal) 'reveal': 'true'},
    ).query;
    return ContentDocument.fromJson(
      await _call('/knowledge/content/$id?$query'),
    );
  }

  Future<ContentDocument> saveContent({
    required String id,
    required String kind,
    required int subjectId,
    required JsonObject body,
    int baseRevision = 0,
  }) async {
    return ContentDocument.fromJson(
      await _call(
        baseRevision == 0 ? '/knowledge/content' : '/knowledge/content/$id',
        method: baseRevision == 0 ? 'POST' : 'PUT',
        body: {
          'id': id,
          'kind': kind,
          'subject_id': subjectId,
          'base_revision': baseRevision,
          kind: body,
        },
      ),
    );
  }

  Future<ContentDocument> submitContent(ContentDocument document) async {
    return ContentDocument.fromJson(
      await _call(
        '/knowledge/content/${document.id}/submit',
        method: 'POST',
        body: {'kind': document.kind, 'base_revision': document.revision},
      ),
    );
  }

  Future<ContentDocument> reviewContent(
    ContentDocument document, {
    required String decision,
    required String comment,
    List<JsonObject> tagResolutions = const [],
  }) async {
    return ContentDocument.fromJson(
      await _call(
        '/knowledge/content/${document.id}/review',
        method: 'POST',
        body: {
          'kind': document.kind,
          'base_revision': document.revision,
          'decision': decision,
          'comment': comment,
          if (tagResolutions.isNotEmpty) 'tag_resolutions': tagResolutions,
        },
      ),
    );
  }

  Future<ContentDocument> publishContent(ContentDocument document) async {
    return ContentDocument.fromJson(
      await _call(
        '/knowledge/content/${document.id}/publish',
        method: 'POST',
        body: {'kind': document.kind, 'base_revision': document.revision},
      ),
    );
  }

  Future<ContentDocument> withdrawContent(
    ContentDocument document,
    String reason,
  ) async {
    return ContentDocument.fromJson(
      await _call(
        '/knowledge/content/${document.id}/withdraw',
        method: 'POST',
        body: {
          'kind': document.kind,
          'base_revision': document.revision,
          'reason': reason,
        },
      ),
    );
  }

  Future<List<JsonObject>> contentHistory(ContentDocument document) async {
    final json = await _call(
      '/knowledge/content/${document.id}/history?kind=${document.kind}',
    );
    return jsonList(json, 'items').map(asJsonObject).toList(growable: false);
  }

  Future<CreatePracticeSetResponse> createBankPractice({
    String paperId = '',
    int paperRevision = 0,
    List<JsonObject> problems = const [],
    required String requestId,
  }) async {
    final json = await _call(
      '/practice/sets',
      method: 'POST',
      body: {
        'source': 'BANK',
        'bank_request_id': requestId,
        if (paperId.isNotEmpty) 'bank_paper_id': paperId,
        if (paperId.isNotEmpty) 'bank_paper_revision': paperRevision,
        if (problems.isNotEmpty) 'bank_problems': problems,
      },
    );
    return CreatePracticeSetResponse.fromJson(json);
  }

  Future<Assignment> createBankAssignment({
    required String classId,
    required String title,
    required String paperId,
    required int paperRevision,
    int? timeLimitSeconds,
    DateTime? dueAt,
    bool answerReviewEnabled = false,
  }) async {
    return Assignment.fromJson(
      await _call(
        '/classes/$classId/assignments',
        method: 'POST',
        body: {
          'title': title,
          'kind': 'bank_paper',
          'bank_paper_id': paperId,
          'bank_paper_revision': paperRevision,
          'answer_review_enabled': answerReviewEnabled,
          if (timeLimitSeconds != null) 'time_limit_s': timeLimitSeconds,
          if (dueAt != null) 'due_at': dueAt.toUtc().toIso8601String(),
        },
      ),
    );
  }

  Future<Assignment> setAssignmentAnswerShare(
    String assignmentId,
    bool shared,
  ) async {
    return Assignment.fromJson(
      await _call(
        '/me/assignments/$assignmentId/answer-share',
        method: 'PUT',
        body: {'shared': shared},
      ),
    );
  }

  Future<PracticeSetResult> assignmentAnswers(
    String assignmentId,
    String studentId,
  ) async {
    return PracticeSetResult.fromJson(
      await _call('/assignments/$assignmentId/students/$studentId/answers'),
    );
  }

  Future<JsonObject> reviewAssignmentAnswer({
    required String assignmentId,
    required String studentId,
    required String attemptId,
    required double scoreRatio,
    required String comment,
    required int expectedVersion,
  }) async {
    return _call(
      '/assignments/$assignmentId/students/$studentId/answers/$attemptId/review',
      method: 'POST',
      body: {
        'score_ratio': scoreRatio,
        'comment': comment,
        'expected_version': expectedVersion,
      },
    );
  }

  Future<List<JsonObject>> listReviewers() async {
    final json = await _call('/knowledge/content/reviewers');
    return jsonList(json, 'items').map(asJsonObject).toList(growable: false);
  }

  Future<JsonObject> grantReviewer({
    required String id,
    required String userId,
    String kind = '',
    int subjectId = 0,
    int trackId = 0,
    String stage = '',
    required String evidenceNote,
  }) async {
    return _call(
      '/knowledge/content/reviewers',
      method: 'POST',
      body: {
        'id': id,
        'user_id': userId,
        'kind': kind,
        'subject_id': subjectId,
        'track_id': trackId,
        'stage': stage,
        'evidence_note': evidenceNote,
      },
    );
  }

  Future<void> revokeReviewer(String id, String reason) async {
    await _call(
      '/knowledge/content/reviewers/$id/revoke',
      method: 'POST',
      body: {'reason': reason},
    );
  }
}
