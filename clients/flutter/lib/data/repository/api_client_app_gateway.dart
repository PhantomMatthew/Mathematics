import 'dart:typed_data';
import '../api/learner_auth_api.dart';
import '../api/notebook_image_api.dart';

import 'package:dio/dio.dart';
import 'package:exercitare/data/api/notebook_api.dart';
import 'package:exercitare/core/models/auth.dart';
import 'package:exercitare/core/models/curriculum.dart';
import 'package:exercitare/core/models/export.dart';
import 'package:exercitare/core/models/knowledge.dart';
import 'package:exercitare/core/models/mistake.dart';
import 'package:exercitare/core/models/notification_preferences.dart';
import 'package:exercitare/core/models/org.dart';
import 'package:exercitare/core/models/practice.dart';
import 'package:exercitare/core/models/stats.dart';
import 'package:exercitare/core/models/sync.dart';
import 'package:exercitare/data/api/api_client.dart';
import 'package:exercitare/data/api/api_models.dart';
import 'package:exercitare/data/repository/app_repository.dart';

class ApiClientAppGateway
    implements AppApi, NotebookApi, LearnerAuthApi, NotebookImageApi {
  @override
  Future<Uint8List> notebookImage(String reference, String scope) =>
      _client.notebookImage(reference, scope);
  const ApiClientAppGateway(this._client);

  final ApiClient _client;
  @override
  Future<Map<String, dynamic>> previewLearnerHandoff(String code) =>
      _client.previewLearnerHandoff(code);
  @override
  Future<TokenPair> learnerLogin(Map<String, dynamic> credentials) =>
      _client.learnerLogin(credentials);
  @override
  String get notebookEnvironment => _client.notebookEnvironment;
  @override
  String get deviceId => _client.deviceId;

  @override
  Future<Map<String, dynamic>> notebookRequest(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    String? expectedScope,
  }) => _client.notebookRequest(
    path,
    method: method,
    body: body,
    expectedScope: expectedScope,
  );

  @override
  Future<TokenPair?> currentTokens() => _client.reloadTokens();

  Future<bool> prepareSyncSession() async {
    final tokens = await _client.reloadTokens();
    return tokens != null &&
        (tokens.accessToken.isNotEmpty || tokens.refreshToken.isNotEmpty);
  }

  @override
  Future<void> requestSmsCode(String phone) => _client.requestSmsCode(phone);

  @override
  Future<TokenPair> login(
    String phone,
    String code, {
    bool confirmRestore = false,
  }) {
    return _client.login(phone, code, confirmRestore: confirmRestore);
  }

  @override
  Future<void> logout() => _client.logout();

  @override
  Future<User> getProfile() => _client.getProfile();

  @override
  Future<User> updateProfile({
    String? nickname,
    int? grade,
    String? avatarKey,
  }) => _client.updateProfile(
    nickname: nickname,
    grade: grade,
    avatarKey: avatarKey,
  );

  @override
  Future<void> deleteAccount() => _client.deleteAccount();

  @override
  Future<void> clearLocalCredentials() => _client.clearLocalCredentials();

  @override
  Future<StsResponse> requestSts({
    required String purpose,
    required String fileExt,
    CancelToken? cancelToken,
  }) {
    return _client.requestSts(
      purpose: purpose,
      fileExt: fileExt,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<void> uploadToSts(
    String url,
    List<int> bytes,
    String contentType, {
    CancelToken? cancelToken,
    void Function(int sent, int total)? onSendProgress,
  }) {
    return _client.uploadToSts(
      url,
      bytes,
      contentType,
      cancelToken: cancelToken,
      onSendProgress: onSendProgress,
    );
  }

  @override
  Future<Mistake> getMistake(String id, {CancelToken? cancelToken}) {
    return _client.getMistake(id, cancelToken: cancelToken);
  }

  @override
  Future<Mistake> confirmOcr(
    String id,
    MistakeContent content, {
    List<int> kpIds = const <int>[],
    bool accepted = true,
    CancelToken? cancelToken,
  }) {
    return _client.confirmOcr(
      id,
      content,
      kpIds: kpIds,
      accepted: accepted,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<StatsOverview> getStatsOverview({CancelToken? cancelToken}) {
    return _client.getStatsOverview(cancelToken: cancelToken);
  }

  @override
  Future<List<WeaknessItem>> getStatsWeakness({
    required int subjectId,
    int top = 8,
    CancelToken? cancelToken,
  }) {
    return _client.getStatsWeakness(
      subjectId: subjectId,
      top: top,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<List<TrendPoint>> getStatsTrend({
    required String range,
    required int subjectId,
    CancelToken? cancelToken,
  }) {
    return _client.getStatsTrend(
      range: range,
      subjectId: subjectId,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<KnowledgeTree> getKnowledgeTree(
    int subjectId, {
    int? curriculumId,
    CancelToken? cancelToken,
  }) {
    return _client.getKnowledgeTree(
      subjectId,
      curriculumId: curriculumId,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<CurriculumOverview> getCurricula({CancelToken? cancelToken}) {
    return _client.getCurricula(cancelToken: cancelToken);
  }

  @override
  Future<List<CurriculumSelection>> setCurriculumSelection({
    required int subjectId,
    required int curriculumId,
    CancelToken? cancelToken,
  }) {
    return _client.setCurriculumSelection(
      subjectId: subjectId,
      curriculumId: curriculumId,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<List<KpMapping>> getKnowledgeMappings(
    int id, {
    CancelToken? cancelToken,
  }) {
    return _client.getKnowledgeMappings(id, cancelToken: cancelToken);
  }

  @override
  Future<KnowledgePointDetail> getKnowledgePoint(
    int id, {
    CancelToken? cancelToken,
  }) {
    return _client.getKnowledgePoint(id, cancelToken: cancelToken);
  }

  @override
  Future<KnowledgeLineage> getKnowledgeLineage(
    int id, {
    String direction = 'both',
    int maxDepth = 6,
    CancelToken? cancelToken,
  }) {
    return _client.getKnowledgeLineage(
      id,
      direction: direction,
      maxDepth: maxDepth,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<KnowledgeDiagnosis> getKnowledgeDiagnosis(
    int id, {
    CancelToken? cancelToken,
  }) {
    return _client.getKnowledgeDiagnosis(id, cancelToken: cancelToken);
  }

  @override
  Future<CreatePracticeSetResponse> createPracticeSet(
    CreatePracticeSetRequest request, {
    CancelToken? cancelToken,
  }) {
    return _client.createPracticeSet(request, cancelToken: cancelToken);
  }

  @override
  Future<PracticeSetPage> listPracticeSets({
    String status = '',
    String cursor = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) {
    return _client.listPracticeSets(
      status: status,
      cursor: cursor,
      limit: limit,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<PracticeSetDetail> getPracticeSet(
    String id, {
    CancelToken? cancelToken,
  }) {
    return _client.getPracticeSet(id, cancelToken: cancelToken);
  }

  @override
  Future<SubmitAnswersResponse> submitPracticeAnswers(
    String setId,
    List<PracticeAnswer> answers, {
    CancelToken? cancelToken,
  }) {
    return _client.submitPracticeAnswers(
      setId,
      answers,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<PracticeSetResult> getPracticeResult(
    String setId, {
    CancelToken? cancelToken,
  }) {
    return _client.getPracticeResult(setId, cancelToken: cancelToken);
  }

  @override
  Future<Mistake> convertPracticeItemToMistake(
    String itemId, {
    CancelToken? cancelToken,
  }) {
    return _client.convertPracticeItemToMistake(
      itemId,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<void> reportPracticeProblem(
    String problemId, {
    String reason = '',
    List<String> categories = const <String>['OTHER'],
    CancelToken? cancelToken,
  }) {
    return _client.reportPracticeProblem(
      problemId,
      reason: reason,
      categories: categories,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<void> registerPushToken(String platform, String token) {
    return _client.registerPushToken(platform, token);
  }

  @override
  Future<CreateExportResponse> createExport(
    CreateExportRequest request, {
    CancelToken? cancelToken,
  }) {
    return _client.createExport(request, cancelToken: cancelToken);
  }

  @override
  Future<ExportJobPage> listExports({
    String cursor = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) {
    return _client.listExports(
      cursor: cursor,
      limit: limit,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<ExportJob> getExport(String id, {CancelToken? cancelToken}) {
    return _client.getExport(id, cancelToken: cancelToken);
  }

  @override
  Future<Uint8List> downloadExportFile(Uri uri, {CancelToken? cancelToken}) {
    return _client.downloadExportFile(uri, cancelToken: cancelToken);
  }

  @override
  Future<PushResponse> push(String scope, List<Mutation> mutations) {
    return _client.push(scope, mutations);
  }

  @override
  Future<PullResponse> pull(String scope, int cursor, int limit) {
    return _client.pull(scope, cursor, limit);
  }

  @override
  void cancelSync() => _client.cancelSync();

  @override
  Future<void> clearCatalogEtag() => _client.clearCatalogEtag();

  @override
  Future<Org> createOrg(
    String name, {
    String orgType = 'SCHOOL',
    CancelToken? cancelToken,
  }) => _client.createOrg(name, orgType: orgType, cancelToken: cancelToken);

  @override
  Future<List<Org>> listOrgs({CancelToken? cancelToken}) =>
      _client.listOrgs(cancelToken: cancelToken);

  @override
  Future<List<ClassMember>> listOrgMembers(
    String orgId, {
    CancelToken? cancelToken,
  }) => _client.listOrgMembers(orgId, cancelToken: cancelToken);

  @override
  Future<Invite> createOrgInvite(
    String orgId, {
    int? maxUses,
    int? expiresInHours,
    CancelToken? cancelToken,
  }) => _client.createOrgInvite(
    orgId,
    maxUses: maxUses,
    expiresInHours: expiresInHours,
    cancelToken: cancelToken,
  );

  @override
  Future<List<Invite>> listOrgInvites(
    String orgId, {
    CancelToken? cancelToken,
  }) => _client.listOrgInvites(orgId, cancelToken: cancelToken);

  @override
  Future<SchoolClass> createClass(
    String orgId, {
    required String name,
    int? grade,
    int? subjectId,
    CancelToken? cancelToken,
  }) => _client.createClass(
    orgId,
    name: name,
    grade: grade,
    subjectId: subjectId,
    cancelToken: cancelToken,
  );

  @override
  Future<List<SchoolClass>> listMyClasses({CancelToken? cancelToken}) =>
      _client.listMyClasses(cancelToken: cancelToken);

  @override
  Future<SchoolClass> updateClass(
    String classId, {
    String? name,
    int? grade,
    bool? allowMistakeDetail,
    CancelToken? cancelToken,
  }) => _client.updateClass(
    classId,
    name: name,
    grade: grade,
    allowMistakeDetail: allowMistakeDetail,
    cancelToken: cancelToken,
  );

  @override
  Future<SchoolClass> archiveClass(
    String classId, {
    CancelToken? cancelToken,
  }) => _client.archiveClass(classId, cancelToken: cancelToken);

  @override
  Future<List<ClassMember>> listClassMembers(
    String classId, {
    String? role,
    CancelToken? cancelToken,
  }) => _client.listClassMembers(classId, role: role, cancelToken: cancelToken);

  @override
  Future<void> removeClassMember(
    String classId,
    String userId, {
    CancelToken? cancelToken,
  }) => _client.removeClassMember(classId, userId, cancelToken: cancelToken);

  @override
  Future<void> leaveClass(String classId, {CancelToken? cancelToken}) =>
      _client.leaveClass(classId, cancelToken: cancelToken);

  @override
  Future<ClassMember> setClassConsent(
    String classId, {
    required bool shareMistakeDetail,
    CancelToken? cancelToken,
  }) => _client.setClassConsent(
    classId,
    shareMistakeDetail: shareMistakeDetail,
    cancelToken: cancelToken,
  );

  @override
  Future<Invite> createClassInvite(
    String classId, {
    String role = OrgRole.student,
    int? maxUses,
    int? expiresInHours,
    CancelToken? cancelToken,
  }) => _client.createClassInvite(
    classId,
    role: role,
    maxUses: maxUses,
    expiresInHours: expiresInHours,
    cancelToken: cancelToken,
  );

  @override
  Future<List<Invite>> listClassInvites(
    String classId, {
    CancelToken? cancelToken,
  }) => _client.listClassInvites(classId, cancelToken: cancelToken);

  @override
  Future<Invite> revokeInvite(String inviteId, {CancelToken? cancelToken}) =>
      _client.revokeInvite(inviteId, cancelToken: cancelToken);

  @override
  Future<InvitePreview> previewInvite(
    String code, {
    CancelToken? cancelToken,
  }) => _client.previewInvite(code, cancelToken: cancelToken);

  @override
  Future<JoinResult> joinByInvite(
    String code, {
    required bool consent,
    CancelToken? cancelToken,
  }) => _client.joinByInvite(code, consent: consent, cancelToken: cancelToken);

  @override
  Future<ClassStats> getClassStats(
    String classId, {
    int? days,
    int? subjectId,
    int? top,
    CancelToken? cancelToken,
  }) => _client.getClassStats(
    classId,
    days: days,
    subjectId: subjectId,
    top: top,
    cancelToken: cancelToken,
  );

  @override
  Future<Assignment> createAssignment(
    String classId, {
    required String title,
    required int kpId,
    int? perMistake,
    int? timeLimitS,
    DateTime? dueAt,
    List<String>? studentIds,
    List<int>? reminderOffsetsHours,
    CancelToken? cancelToken,
  }) => _client.createAssignment(
    classId,
    title: title,
    kpId: kpId,
    perMistake: perMistake,
    timeLimitS: timeLimitS,
    dueAt: dueAt,
    studentIds: studentIds,
    reminderOffsetsHours: reminderOffsetsHours,
    cancelToken: cancelToken,
  );

  @override
  Future<Assignment> updateAssignment(
    String assignmentId, {
    bool setDueAt = false,
    DateTime? dueAt,
    List<int>? reminderOffsetsHours,
    CancelToken? cancelToken,
  }) => _client.updateAssignment(
    assignmentId,
    setDueAt: setDueAt,
    dueAt: dueAt,
    reminderOffsetsHours: reminderOffsetsHours,
    cancelToken: cancelToken,
  );

  @override
  Future<int> nudgeAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) => _client.nudgeAssignment(assignmentId, cancelToken: cancelToken);

  @override
  Future<NotificationPreferences> getNotificationPreferences({
    CancelToken? cancelToken,
  }) => _client.getNotificationPreferences(cancelToken: cancelToken);

  @override
  Future<NotificationPreferences> putNotificationPreferences(
    NotificationPreferences preferences, {
    CancelToken? cancelToken,
  }) =>
      _client.putNotificationPreferences(preferences, cancelToken: cancelToken);

  @override
  Future<List<Assignment>> listClassAssignments(
    String classId, {
    CancelToken? cancelToken,
  }) => _client.listClassAssignments(classId, cancelToken: cancelToken);

  @override
  Future<Assignment> getAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) => _client.getAssignment(assignmentId, cancelToken: cancelToken);

  @override
  Future<Assignment> redispatchAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) => _client.redispatchAssignment(assignmentId, cancelToken: cancelToken);

  @override
  Future<Assignment> withdrawAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) => _client.withdrawAssignment(assignmentId, cancelToken: cancelToken);

  @override
  Future<List<Assignment>> listMyAssignments({CancelToken? cancelToken}) =>
      _client.listMyAssignments(cancelToken: cancelToken);
}
