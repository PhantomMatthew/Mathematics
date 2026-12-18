import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/zhiyue/zhiyue_shell_widgets.dart';
import 'package:math_mistakes/core/upload/pending_upload_file_store.dart';
import 'package:math_mistakes/core/upload/upload_queue.dart';
import 'package:dio/dio.dart';
import 'package:image/image.dart' as img;
import 'package:math_mistakes/core/models/auth.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/curriculum.dart';
import 'package:math_mistakes/core/models/export.dart';
import 'package:math_mistakes/core/models/knowledge.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/notification_preferences.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/core/models/stats.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/db/memory_local_store.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';

final DateTime testNow = DateTime.utc(2026, 10, 16, 12);

TokenPair testTokens({String phone = '13800138000'}) {
  return TokenPair(
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
    user: User(id: 'user-1', phone: phone),
  );
}

CapturedImage testCapturedImage({String name = 'question.jpg'}) {
  final bytes = img.encodeJpg(img.Image(width: 2, height: 1));
  return CapturedImage(
    bytes: bytes,
    fileName: name,
    fileExtension: 'jpg',
    mimeType: 'image/jpeg',
    width: 2,
    height: 1,
    originalByteLength: bytes.length,
  );
}

class FakeImageCaptureService implements ImageCaptureService {
  FakeImageCaptureService({Set<ImageCaptureSource>? supportedSources})
    : supportedSources = supportedSources ?? ImageCaptureSource.values.toSet();

  @override
  final Set<ImageCaptureSource> supportedSources;
  final List<ImageCaptureSource> calls = [];
  final List<CapturedImage?> results = [];
  Future<CapturedImage?> Function(ImageCaptureSource source)? captureHandler;
  Object? error;

  @override
  Future<CapturedImage?> capture(ImageCaptureSource source) async {
    calls.add(source);
    final handler = captureHandler;
    if (handler != null) {
      return handler(source);
    }
    final currentError = error;
    if (currentError != null) {
      throw currentError;
    }
    if (results.isEmpty) {
      return null;
    }
    return results.removeAt(0);
  }
}

class FakeAppApi implements AppApi {
  FakeAppApi({this.tokens});

  TokenPair? tokens;
  bool accountCooling = false;
  int smsCodeCalls = 0;
  int loginCalls = 0;
  int logoutCalls = 0;
  int deleteAccountCalls = 0;
  Object? deleteAccountError;

  @override
  Future<void> deleteAccount() async {
    deleteAccountCalls++;
    if (deleteAccountError != null) throw deleteAccountError!;
  }

  User profile = User(id: 'user-1', nickname: '小明', grade: 7);
  Object? profileError;
  Map<String, Object?>? lastProfileUpdate;

  @override
  Future<User> getProfile() async {
    if (profileError != null) throw profileError!;
    return profile;
  }

  @override
  Future<User> updateProfile({
    String? nickname,
    int? grade,
    String? avatarKey,
  }) async {
    if (profileError != null) throw profileError!;
    lastProfileUpdate = {
      'nickname': nickname,
      'grade': grade,
      'avatar_key': ?avatarKey,
    };
    return profile = profile.copyWith(
      nickname: nickname,
      grade: grade,
      avatarKey: avatarKey,
      avatarUrl: avatarKey == null
          ? null
          : avatarKey.isEmpty
          ? ''
          : 'https://cdn.test/$avatarKey',
    );
  }

  int clearCredentialsCalls = 0;
  int clearCatalogEtagCalls = 0;
  bool? lastConfirmRestore;
  String? lastPhone;
  final List<String> pullScopes = [];
  final List<Mutation> pushedMutations = [];
  final List<Mistake> ocrResponses = [];
  int requestStsCalls = 0;
  int uploadCalls = 0;
  int getMistakeCalls = 0;
  int confirmOcrCalls = 0;
  String? lastStsPurpose;
  String? lastStsFileExt;
  String? lastUploadUrl;
  String? lastUploadContentType;
  List<int>? lastUploadBytes;
  final List<({List<int> bytes, String contentType})> uploadedImages = [];
  MistakeContent? lastConfirmContent;
  List<int>? lastConfirmKpIds;
  bool? lastConfirmAccepted;
  StsResponse stsResponse = const StsResponse(
    objectKey: 'user-1/2026-10/image.jpg',
    credential: StsCredential(url: 'https://upload.test/image.jpg'),
  );
  final List<StsResponse> stsResponses = [];
  Mistake? confirmResponse;
  Object? requestStsError;
  Object? uploadError;
  Object? getMistakeError;
  Object? confirmError;
  Future<Mistake> Function(String id)? getMistakeHandler;
  CreatePracticeSetRequest? lastCreatePracticeRequest;
  List<PracticeAnswer> lastPracticeAnswers = const [];
  String? lastPracticeListStatus;
  String? lastPracticeListCursor;
  int? lastPracticeListLimit;
  String? lastReportedProblemId;
  String? lastReportReason;
  List<String>? lastReportCategories;
  int createPracticeCalls = 0;
  int getPracticeSetCalls = 0;
  int submitPracticeCalls = 0;
  int getPracticeResultCalls = 0;
  int convertPracticeCalls = 0;
  int reportPracticeCalls = 0;
  SubmitAnswersResponse submitPracticeResponse = const SubmitAnswersResponse(
    gradedAuto: 1,
    preliminaryScore: 100,
  );
  Object? createPracticeError;
  Object? getPracticeSetError;
  Object? submitPracticeError;
  Object? getPracticeResultError;
  Future<PracticeSetPage> Function(String status, String cursor, int limit)?
  listPracticeSetsHandler;
  Future<PracticeSetDetail> Function(String id)? getPracticeSetHandler;
  Future<PracticeSetResult> Function(String id)? getPracticeResultHandler;
  Future<KnowledgeTree> Function(int subjectId)? knowledgeTreeHandler;
  Future<KnowledgePointDetail> Function(int id)? knowledgePointHandler;
  Future<KnowledgeLineage> Function(int id)? knowledgeLineageHandler;
  Future<KnowledgeDiagnosis> Function(int id)? knowledgeDiagnosisHandler;
  Object? knowledgeTreeError;
  Object? knowledgePointError;
  Object? knowledgeLineageError;
  Object? knowledgeDiagnosisError;
  StatsOverview statsOverview = const StatsOverview();
  List<WeaknessItem> statsWeaknessItems = const [];
  List<TrendPoint> statsTrendPoints = const [];
  Object? statsOverviewError;
  Object? statsWeaknessError;
  Object? statsTrendError;
  int? lastStatsSubjectId;
  int? lastStatsTop;
  String? lastStatsRange;
  Future<StatsOverview> Function()? statsOverviewHandler;
  Future<List<WeaknessItem>> Function(int subjectId, int top)?
  statsWeaknessHandler;
  Future<List<TrendPoint>> Function(String range, int subjectId)?
  statsTrendHandler;
  CreateExportRequest? lastCreateExportRequest;
  String? lastExportListCursor;
  int? lastExportListLimit;
  String? lastExportId;
  int createExportCalls = 0;
  int listExportCalls = 0;
  int getExportCalls = 0;
  CreateExportResponse createExportResponse = const CreateExportResponse(
    exportId: 'export-1',
    status: ExportStatus.pending,
  );
  ExportJobPage exportJobPage = const ExportJobPage();
  ExportJob? exportJob;
  Object? createExportError;
  Object? listExportError;
  Object? getExportError;
  Future<CreateExportResponse> Function(CreateExportRequest request)?
  createExportHandler;
  Future<ExportJobPage> Function(String cursor, int limit)? listExportsHandler;
  Future<ExportJob> Function(String id)? getExportHandler;

  @override
  Future<TokenPair?> currentTokens() async => tokens;

  @override
  Future<void> requestSmsCode(String phone) async {
    smsCodeCalls += 1;
    lastPhone = phone;
  }

  @override
  Future<TokenPair> login(
    String phone,
    String code, {
    bool confirmRestore = false,
  }) async {
    loginCalls += 1;
    lastPhone = phone;
    lastConfirmRestore = confirmRestore;
    if (accountCooling && !confirmRestore) {
      throw const ApiHttpException(409, 'ACCOUNT_COOLING', '账号处于冷却期');
    }
    return tokens = testTokens(phone: phone);
  }

  @override
  Future<void> logout() async {
    logoutCalls += 1;
    tokens = null;
  }

  @override
  Future<void> registerPushToken(String platform, String token) async {}

  @override
  Future<void> clearLocalCredentials() async {
    clearCredentialsCalls += 1;
    tokens = null;
  }

  @override
  Future<StsResponse> requestSts({
    required String purpose,
    required String fileExt,
    CancelToken? cancelToken,
  }) async {
    requestStsCalls += 1;
    lastStsPurpose = purpose;
    lastStsFileExt = fileExt;
    final error = requestStsError;
    if (error != null) {
      throw error;
    }
    return stsResponses.isEmpty ? stsResponse : stsResponses.removeAt(0);
  }

  @override
  Future<void> uploadToSts(
    String url,
    List<int> bytes,
    String contentType, {
    CancelToken? cancelToken,
    void Function(int sent, int total)? onSendProgress,
  }) async {
    uploadCalls += 1;
    onSendProgress?.call(bytes.length, bytes.length);
    lastUploadUrl = url;
    lastUploadBytes = List<int>.unmodifiable(bytes);
    lastUploadContentType = contentType;
    uploadedImages.add((bytes: List<int>.of(bytes), contentType: contentType));
    final error = uploadError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<Mistake> getMistake(String id, {CancelToken? cancelToken}) async {
    getMistakeCalls += 1;
    final error = getMistakeError;
    if (error != null) {
      throw error;
    }
    final handler = getMistakeHandler;
    if (handler != null) {
      return handler(id);
    }
    if (ocrResponses.isNotEmpty) {
      return ocrResponses.removeAt(0);
    }
    return Mistake(id: id, ocrStatus: 'RECOGNIZING');
  }

  @override
  Future<Mistake> confirmOcr(
    String id,
    MistakeContent content, {
    List<int> kpIds = const <int>[],
    bool accepted = true,
    CancelToken? cancelToken,
  }) async {
    confirmOcrCalls += 1;
    lastConfirmContent = content;
    lastConfirmKpIds = List<int>.unmodifiable(kpIds);
    lastConfirmAccepted = accepted;
    final error = confirmError;
    if (error != null) {
      throw error;
    }
    final configured = confirmResponse;
    if (configured != null) {
      return configured;
    }
    if (!accepted) {
      return Mistake(id: id);
    }
    return Mistake(
      id: id,
      subjectId: 1,
      content: content,
      ocrStatus: 'DONE',
      source: 'capture',
      difficulty: 3,
      kpIds: kpIds,
    );
  }

  @override
  Future<StatsOverview> getStatsOverview({CancelToken? cancelToken}) async {
    final error = statsOverviewError;
    if (error != null) {
      throw error;
    }
    final handler = statsOverviewHandler;
    return handler == null ? statsOverview : handler();
  }

  @override
  Future<List<WeaknessItem>> getStatsWeakness({
    required int subjectId,
    int top = 8,
    CancelToken? cancelToken,
  }) async {
    lastStatsSubjectId = subjectId;
    lastStatsTop = top;
    final error = statsWeaknessError;
    if (error != null) {
      throw error;
    }
    final handler = statsWeaknessHandler;
    return handler == null ? statsWeaknessItems : handler(subjectId, top);
  }

  @override
  Future<List<TrendPoint>> getStatsTrend({
    required String range,
    required int subjectId,
    CancelToken? cancelToken,
  }) async {
    lastStatsRange = range;
    lastStatsSubjectId = subjectId;
    final error = statsTrendError;
    if (error != null) {
      throw error;
    }
    final handler = statsTrendHandler;
    return handler == null ? statsTrendPoints : handler(range, subjectId);
  }

  @override
  Future<KnowledgeTree> getKnowledgeTree(
    int subjectId, {
    int? curriculumId,
    CancelToken? cancelToken,
  }) async {
    final error = knowledgeTreeError;
    if (error != null) {
      throw error;
    }
    final handler = knowledgeTreeHandler;
    return handler == null
        ? _defaultKnowledgeTree(subjectId)
        : handler(subjectId);
  }

  @override
  Future<KnowledgePointDetail> getKnowledgePoint(
    int id, {
    CancelToken? cancelToken,
  }) async {
    final error = knowledgePointError;
    if (error != null) {
      throw error;
    }
    final handler = knowledgePointHandler;
    return handler == null ? _defaultKnowledgePoint(id) : handler(id);
  }

  @override
  Future<KnowledgeLineage> getKnowledgeLineage(
    int id, {
    String direction = 'both',
    int maxDepth = 6,
    CancelToken? cancelToken,
  }) async {
    final error = knowledgeLineageError;
    if (error != null) {
      throw error;
    }
    final handler = knowledgeLineageHandler;
    return handler == null
        ? KnowledgeLineage(
            rootId: id,
            prereqChain: const [],
            successors: const [],
          )
        : handler(id);
  }

  @override
  Future<KnowledgeDiagnosis> getKnowledgeDiagnosis(
    int id, {
    CancelToken? cancelToken,
  }) async {
    final error = knowledgeDiagnosisError;
    if (error != null) {
      throw error;
    }
    final handler = knowledgeDiagnosisHandler;
    return handler == null
        ? KnowledgeDiagnosis(kpId: id, advice: '默认建议')
        : handler(id);
  }

  @override
  Future<CreatePracticeSetResponse> createPracticeSet(
    CreatePracticeSetRequest request, {
    CancelToken? cancelToken,
  }) async {
    createPracticeCalls += 1;
    lastCreatePracticeRequest = request;
    final error = createPracticeError;
    if (error != null) {
      throw error;
    }
    return const CreatePracticeSetResponse(setId: 'practice-set-1');
  }

  @override
  Future<PracticeSetPage> listPracticeSets({
    String status = '',
    String cursor = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    lastPracticeListStatus = status;
    lastPracticeListCursor = cursor;
    lastPracticeListLimit = limit;
    final handler = listPracticeSetsHandler;
    if (handler != null) {
      return handler(status, cursor, limit);
    }
    return const PracticeSetPage();
  }

  @override
  Future<PracticeSetDetail> getPracticeSet(
    String id, {
    CancelToken? cancelToken,
  }) async {
    getPracticeSetCalls += 1;
    final error = getPracticeSetError;
    if (error != null) {
      throw error;
    }
    final handler = getPracticeSetHandler;
    if (handler != null) {
      return handler(id);
    }
    return _defaultPracticeDetail(id);
  }

  @override
  Future<SubmitAnswersResponse> submitPracticeAnswers(
    String setId,
    List<PracticeAnswer> answers, {
    CancelToken? cancelToken,
  }) async {
    submitPracticeCalls += 1;
    lastPracticeAnswers = List.unmodifiable(answers);
    final error = submitPracticeError;
    if (error != null) {
      throw error;
    }
    return submitPracticeResponse;
  }

  @override
  Future<PracticeSetResult> getPracticeResult(
    String setId, {
    CancelToken? cancelToken,
  }) async {
    getPracticeResultCalls += 1;
    final error = getPracticeResultError;
    if (error != null) {
      throw error;
    }
    final handler = getPracticeResultHandler;
    if (handler != null) {
      return handler(setId);
    }
    return _defaultPracticeResult(setId);
  }

  @override
  Future<Mistake> convertPracticeItemToMistake(
    String itemId, {
    CancelToken? cancelToken,
  }) async {
    convertPracticeCalls += 1;
    return Mistake(
      id: 'converted-$itemId',
      subjectId: 1,
      content: const MistakeContent(stemText: '转错题', answer: '答案'),
    );
  }

  @override
  Future<void> reportPracticeProblem(
    String problemId, {
    String reason = '',
    List<String> categories = const <String>['OTHER'],
    CancelToken? cancelToken,
  }) async {
    reportPracticeCalls += 1;
    lastReportedProblemId = problemId;
    lastReportReason = reason;
    lastReportCategories = List.unmodifiable(categories);
  }

  @override
  Future<CreateExportResponse> createExport(
    CreateExportRequest request, {
    CancelToken? cancelToken,
  }) async {
    createExportCalls += 1;
    lastCreateExportRequest = request;
    final error = createExportError;
    if (error != null) {
      throw error;
    }
    final handler = createExportHandler;
    return handler == null ? createExportResponse : handler(request);
  }

  @override
  Future<ExportJobPage> listExports({
    String cursor = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    listExportCalls += 1;
    lastExportListCursor = cursor;
    lastExportListLimit = limit;
    final error = listExportError;
    if (error != null) {
      throw error;
    }
    final handler = listExportsHandler;
    return handler == null ? exportJobPage : handler(cursor, limit);
  }

  @override
  Future<ExportJob> getExport(String id, {CancelToken? cancelToken}) async {
    getExportCalls += 1;
    lastExportId = id;
    final error = getExportError;
    if (error != null) {
      throw error;
    }
    final handler = getExportHandler;
    if (handler != null) {
      return handler(id);
    }
    return exportJob ?? ExportJob(id: id, status: ExportStatus.done);
  }

  Future<Uint8List> Function(Uri uri)? downloadExportHandler;
  final List<Uri> downloadedExportUris = [];

  @override
  Future<Uint8List> downloadExportFile(
    Uri uri, {
    CancelToken? cancelToken,
  }) async {
    downloadedExportUris.add(uri);
    final handler = downloadExportHandler;
    if (handler == null) {
      throw StateError('downloadExportHandler is not configured');
    }
    return handler(uri);
  }

  Future<PullResponse> Function(String scope, int cursor, int limit)?
  pullHandler;
  int cancelSyncCalls = 0;

  @override
  Future<PushResponse> push(String scope, List<Mutation> mutations) async {
    pushedMutations.addAll(mutations);
    return PushResponse(
      scope: scope,
      results: [
        for (final mutation in mutations)
          MutationResult(
            mutationId: mutation.mutationId,
            status: MutationStatus.applied,
            entityType: mutation.entityType,
            entityId: mutation.entityId,
            syncSeq: mutation.baseSeq + 1,
          ),
      ],
    );
  }

  CurriculumOverview curriculumOverview = const CurriculumOverview();
  Object? curriculaError;
  final List<(int, int)> curriculumSelectionCalls = [];
  List<KpMapping> kpMappings = const [];
  Object? kpMappingsError;

  @override
  Future<CurriculumOverview> getCurricula({CancelToken? cancelToken}) async {
    if (curriculaError != null) throw curriculaError!;
    return curriculumOverview;
  }

  @override
  Future<List<CurriculumSelection>> setCurriculumSelection({
    required int subjectId,
    required int curriculumId,
    CancelToken? cancelToken,
  }) async {
    if (curriculaError != null) throw curriculaError!;
    curriculumSelectionCalls.add((subjectId, curriculumId));
    final selections = [
      for (final s in curriculumOverview.selections)
        if (s.subjectId != subjectId) s,
      CurriculumSelection(subjectId: subjectId, curriculumId: curriculumId),
    ];
    curriculumOverview = CurriculumOverview(
      curricula: curriculumOverview.curricula,
      selections: selections,
    );
    return selections;
  }

  @override
  Future<List<KpMapping>> getKnowledgeMappings(
    int id, {
    CancelToken? cancelToken,
  }) async {
    if (kpMappingsError != null) throw kpMappingsError!;
    return kpMappings;
  }

  List<SchoolClass> myClasses = const [];
  List<Org> orgs = const [];
  InvitePreview invitePreview = const InvitePreview();
  Object? previewError;
  Object? joinError;
  Object? classesError;
  final List<(String, bool)> joinCalls = [];
  List<Assignment> myAssignments = const [];
  Object? myAssignmentsError;
  ClassStats classStats = const ClassStats();
  List<ClassMember> classMembers = const [];
  List<Invite> classInvites = const [];
  List<Assignment> classAssignments = const [];
  final List<String> leftClasses = [];
  int classMembersCalls = 0;
  Object? classMembersError;

  @override
  Future<List<SchoolClass>> listMyClasses({CancelToken? cancelToken}) async {
    if (classesError != null) throw classesError!;
    return myClasses;
  }

  @override
  Future<List<Org>> listOrgs({CancelToken? cancelToken}) async => orgs;

  @override
  Future<InvitePreview> previewInvite(
    String code, {
    CancelToken? cancelToken,
  }) async {
    if (previewError != null) throw previewError!;
    return invitePreview;
  }

  @override
  Future<JoinResult> joinByInvite(
    String code, {
    required bool consent,
    CancelToken? cancelToken,
  }) async {
    joinCalls.add((code, consent));
    if (joinError != null) throw joinError!;
    return const JoinResult(classId: 'class-1', role: OrgRole.student);
  }

  @override
  Future<List<Assignment>> listMyAssignments({CancelToken? cancelToken}) async {
    if (myAssignmentsError != null) throw myAssignmentsError!;
    return myAssignments;
  }

  Assignment? assignmentDetail;
  final List<String> withdrawnIds = [];

  @override
  Future<Assignment> getAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) async {
    final detail = assignmentDetail;
    if (detail == null || detail.id != assignmentId) {
      throw const ApiHttpException(404, 'NOT_FOUND', '');
    }
    return detail;
  }

  @override
  Future<Assignment> withdrawAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) async {
    withdrawnIds.add(assignmentId);
    final detail = assignmentDetail!;
    return assignmentDetail = Assignment(
      id: detail.id,
      title: detail.title,
      withdrawn: true,
      progress: detail.progress,
    );
  }

  @override
  Future<Assignment> updateAssignment(
    String assignmentId, {
    bool setDueAt = false,
    DateTime? dueAt,
    List<int>? reminderOffsetsHours,
    CancelToken? cancelToken,
  }) async {
    updateCalls.add((
      setDueAt: setDueAt,
      dueAt: dueAt,
      offsets: reminderOffsetsHours,
    ));
    if (updateError != null) throw updateError!;
    final detail = assignmentDetail!;
    return assignmentDetail = Assignment(
      id: detail.id,
      title: detail.title,
      dueAt: setDueAt ? dueAt : detail.dueAt,
      reminderOffsetsHours: reminderOffsetsHours ?? detail.reminderOffsetsHours,
      progress: detail.progress,
    );
  }

  final List<({bool setDueAt, DateTime? dueAt, List<int>? offsets})>
  updateCalls = [];
  Object? updateError;
  int nudgeResult = 3;
  Object? nudgeError;
  int nudgeCalls = 0;
  Map<String, dynamic>? createdAssignment;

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
  }) async {
    createdAssignment = {
      'title': title,
      'kpId': kpId,
      'dueAt': dueAt,
      'offsets': reminderOffsetsHours,
    };
    return Assignment(id: 'created', title: title);
  }

  @override
  Future<int> nudgeAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) async {
    nudgeCalls++;
    if (nudgeError != null) throw nudgeError!;
    return nudgeResult;
  }

  NotificationPreferences preferences = const NotificationPreferences();
  Object? preferencesError;
  Object? putPreferencesError;
  final List<NotificationPreferences> putPreferences = [];

  @override
  Future<NotificationPreferences> getNotificationPreferences({
    CancelToken? cancelToken,
  }) async {
    if (preferencesError != null) throw preferencesError!;
    return preferences;
  }

  @override
  Future<NotificationPreferences> putNotificationPreferences(
    NotificationPreferences value, {
    CancelToken? cancelToken,
  }) async {
    if (putPreferencesError != null) throw putPreferencesError!;
    putPreferences.add(value);
    return preferences = value;
  }

  @override
  Future<ClassStats> getClassStats(
    String classId, {
    int? days,
    int? subjectId,
    int? top,
    CancelToken? cancelToken,
  }) async => classStats;

  @override
  Future<List<ClassMember>> listClassMembers(
    String classId, {
    String? role,
    CancelToken? cancelToken,
  }) async {
    classMembersCalls++;
    if (classMembersError != null) throw classMembersError!;
    return classMembers;
  }

  @override
  Future<List<Invite>> listClassInvites(
    String classId, {
    CancelToken? cancelToken,
  }) async => classInvites;

  @override
  Future<List<Assignment>> listClassAssignments(
    String classId, {
    CancelToken? cancelToken,
  }) async => classAssignments;

  @override
  Future<void> leaveClass(String classId, {CancelToken? cancelToken}) async {
    leftClasses.add(classId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('FakeAppApi.${invocation.memberName}');

  @override
  Future<PullResponse> pull(String scope, int cursor, int limit) async {
    pullScopes.add(scope);
    final handler = pullHandler;
    if (handler != null) {
      return handler(scope, cursor, limit);
    }
    return PullResponse(scope: scope, nextCursor: cursor);
  }

  @override
  void cancelSync() {
    cancelSyncCalls += 1;
  }

  @override
  Future<void> clearCatalogEtag() async {
    clearCatalogEtagCalls += 1;
  }
}

KnowledgeTree _defaultKnowledgeTree(int subjectId) {
  return KnowledgeTree(
    subjectId: subjectId,
    version: 1,
    nodes: [
      KnowledgeNode(
        kp: KnowledgePoint(id: 11, subjectId: subjectId, name: '默认知识点'),
        overlay: const KnowledgeStats(
          mistakeCount: 2,
          unmasteredCount: 1,
          status: KnowledgeOverlayStatus.hasMistakes,
        ),
      ),
    ],
  );
}

KnowledgePointDetail _defaultKnowledgePoint(int id) {
  return KnowledgePointDetail(
    kp: KnowledgePoint(id: id, subjectId: 1, name: '默认知识点'),
    summary: '默认知识点说明',
    formulas: const ['x+1=2'],
    examples: const ['x=1'],
    myStats: const KnowledgeStats(
      mistakeCount: 2,
      unmasteredCount: 1,
      status: KnowledgeOverlayStatus.hasMistakes,
    ),
  );
}

PracticeSetDetail _defaultPracticeDetail(String id) {
  return PracticeSetDetail(
    set: PracticeSet(
      id: id,
      title: '测试练习',
      source: PracticeSource.manual,
      subjectId: 1,
      status: PracticeSetStatus.ready,
      totalCount: 1,
    ),
    items: const [
      PracticeItemView(
        itemId: 'item-1',
        seq: 1,
        problem: PracticeProblemView(
          id: 'problem-1',
          stemText: '练习题目',
          options: [ChoiceOption(key: 'A', text: '选项 A')],
        ),
      ),
    ],
  );
}

PracticeSetResult _defaultPracticeResult(String id) {
  return PracticeSetResult(
    set: PracticeSet(
      id: id,
      title: '测试练习',
      source: PracticeSource.manual,
      subjectId: 1,
      status: PracticeSetStatus.finished,
      totalCount: 1,
      score: 100,
    ),
    items: [
      PracticeResultItem(
        itemId: 'item-1',
        seq: 1,
        problem: GeneratedProblem(
          id: 'problem-1',
          content: const MistakeContent(
            stemText: '练习题目',
            answer: 'A',
            analysis: '练习解析',
          ),
        ),
        userAnswer: 'A',
        isCorrect: true,
        gradedBy: GradedBy.auto,
      ),
    ],
  );
}

class AppWidgetHarness {
  AppWidgetHarness({
    bool authenticated = true,
    Future<void> Function(Duration delay)? sleeper,
    Future<void> Function()? onBeforeLogout,
    DateTime Function()? clock,
    UploadBackoff uploadBackoff = const UploadBackoff(),
  }) {
    final now = clock ?? () => testNow;
    store = InMemoryLocalStore(clock: now);
    api = FakeAppApi(tokens: authenticated ? testTokens() : null);
    var nextId = 0;
    repository = AppRepository(
      api: api,
      store: store,
      clock: now,
      idGenerator: () => 'local-id-${nextId++}',
      uploadFileStore: uploadFiles,
      uploadBackoff: uploadBackoff,
      sleeper: sleeper,
      onLocalChange: () => localChangeCalls += 1,
      onBeforeLogout: onBeforeLogout,
    );
  }

  final MemoryPendingUploadFileStore uploadFiles =
      MemoryPendingUploadFileStore();
  late final InMemoryLocalStore store;
  late final FakeAppApi api;
  late final AppRepository repository;
  int localChangeCalls = 0;
}

Future<void> openZhiyueSection(WidgetTester tester, String section) async {
  const primaryLabels = {
    'home': '首页',
    'review': '复习',
    'mistakes': '错题',
    'capture': '录入',
    'tutor': 'AI 导师',
  };
  final compact = find.byType(NavigationBar).evaluate().isNotEmpty;
  if (compact && primaryLabels.containsKey(section)) {
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text(primaryLabels[section]!),
      ),
    );
    await tester.pumpAndSettle();
    return;
  }
  if (compact) {
    await tester.tap(find.byTooltip('更多页面'));
    await tester.pumpAndSettle();
    final destination = find.byKey(ValueKey('more_$section'));
    await tester.scrollUntilVisible(
      destination,
      300,
      scrollable: find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.ensureVisible(destination);
    await tester.pump();
    await tester.tap(destination);
    await tester.pumpAndSettle();
    return;
  }
  final destination = find.byKey(ValueKey('sidebar_$section'));
  await tester.scrollUntilVisible(
    destination,
    200,
    scrollable: find
        .descendant(
          of: find.byType(ZhiyueSidebar),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.tap(destination);
  await tester.pumpAndSettle();
}
