import 'dart:async';

import 'package:dio/dio.dart';
import 'package:math_mistakes/core/models/auth.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/review.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/core/review/review_engine.dart';
import 'package:math_mistakes/core/sync/sync_engine.dart';
import 'package:math_mistakes/core/sync/sync_api.dart';
import 'package:math_mistakes/core/upload/pending_upload.dart';
import 'package:math_mistakes/core/upload/pending_upload_file_store.dart';
import 'package:math_mistakes/core/upload/upload_queue.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/db/local_store.dart';
import 'package:math_mistakes/data/repository/export_repository.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';
import 'package:math_mistakes/data/repository/knowledge_repository.dart';
import 'package:math_mistakes/data/repository/org_repository.dart';
import 'package:math_mistakes/data/repository/practice_repository.dart';
import 'package:math_mistakes/data/repository/stats_repository.dart';
import 'package:uuid/uuid.dart';

abstract interface class AppApi
    implements SyncApi, PracticeApi, KnowledgeApi, StatsApi, ExportApi, OrgApi {
  Future<TokenPair?> currentTokens();

  Future<void> requestSmsCode(String phone);

  Future<TokenPair> login(
    String phone,
    String code, {
    bool confirmRestore = false,
  });

  Future<void> logout();

  Future<void> deleteAccount();

  Future<User> getProfile();

  Future<User> updateProfile({String? nickname, int? grade, String? avatarKey});

  Future<void> registerPushToken(String platform, String token);

  Future<void> clearLocalCredentials();

  Future<StsResponse> requestSts({
    required String purpose,
    required String fileExt,
    CancelToken? cancelToken,
  });

  Future<void> uploadToSts(
    String url,
    List<int> bytes,
    String contentType, {
    CancelToken? cancelToken,
    void Function(int sent, int total)? onSendProgress,
  });

  Future<Mistake> getMistake(String id, {CancelToken? cancelToken});

  Future<Mistake> confirmOcr(
    String id,
    MistakeContent content, {
    List<int> kpIds = const <int>[],
    bool accepted = true,
    CancelToken? cancelToken,
  });
}

const int avatarMaxBytes = 1024 * 1024;
const int avatarMaxDimension = 512;
const Set<String> avatarExtensions = {'jpg', 'png', 'webp'};

class AvatarException implements Exception {
  const AvatarException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ImageOcrException implements Exception {
  const ImageOcrException(this.message);

  final String message;

  @override
  String toString() => message;
}

enum AppSessionState { unknown, authenticated, unauthenticated }

class MistakeListItem {
  const MistakeListItem({
    required this.mistake,
    required this.syncStatus,
    this.pendingUpload,
  });

  final Mistake mistake;
  final String syncStatus;

  /// Set when the mistake is a local placeholder for a queued image upload.
  final PendingUpload? pendingUpload;
}

class MistakeFilter {
  const MistakeFilter({
    this.query = '',
    this.subjectId,
    this.knowledgePointId,
    this.tagId,
    this.mastery,
  });

  final String query;
  final int? subjectId;
  final int? knowledgePointId;
  final String? tagId;
  final String? mastery;

  bool get hasConditions {
    return query.trim().isNotEmpty ||
        subjectId != null ||
        knowledgePointId != null ||
        tagId != null ||
        mastery != null;
  }
}

class MistakeSearchResult {
  const MistakeSearchResult({required this.items, required this.filter});

  final List<MistakeListItem> items;
  final MistakeFilter filter;
}

class DueReviewItem {
  const DueReviewItem({required this.plan, required this.mistake});

  final ReviewPlan plan;
  final Mistake mistake;
}

class AppCatalog {
  const AppCatalog({
    required this.subjects,
    required this.knowledgePoints,
    required this.knowledgeEdges,
    this.curriculumSelections = const <int, int>{},
  });

  final List<Subject> subjects;
  final List<KnowledgePoint> knowledgePoints;
  final List<KnowledgeEdge> knowledgeEdges;

  /// subject id -> selected curriculum id; absent means no selection.
  final Map<int, int> curriculumSelections;

  /// Points offered by pickers: per subject, only the selected textbook's
  /// points, falling back to every point when nothing is selected or the
  /// selected textbook has no local points.
  List<KnowledgePoint> get selectableKnowledgePoints {
    return filterKnowledgePointsByCurriculum(
      knowledgePoints,
      curriculumSelections,
    );
  }

  /// Selectable points plus [alwaysInclude] ids, so existing associations to
  /// other textbooks stay visible and editable.
  List<KnowledgePoint> selectableKnowledgePointsWith(
    Iterable<int> alwaysInclude,
  ) {
    final extra = alwaysInclude.toSet();
    if (extra.isEmpty) {
      return selectableKnowledgePoints;
    }
    final visible = selectableKnowledgePoints;
    final visibleIds = {for (final point in visible) point.id};
    return [
      ...visible,
      for (final point in knowledgePoints)
        if (extra.contains(point.id) && !visibleIds.contains(point.id)) point,
    ];
  }
}

List<KnowledgePoint> filterKnowledgePointsByCurriculum(
  List<KnowledgePoint> points,
  Map<int, int> selections,
) {
  if (selections.isEmpty) {
    return points;
  }
  final available = <int, Set<int>>{};
  for (final point in points) {
    final subjectId = point.subjectId;
    final curriculumId = point.curriculumId;
    if (subjectId != null && curriculumId != null) {
      available.putIfAbsent(subjectId, () => <int>{}).add(curriculumId);
    }
  }
  return points
      .where((point) {
        final selected = selections[point.subjectId];
        if (selected == null ||
            !(available[point.subjectId]?.contains(selected) ?? false)) {
          return true;
        }
        return point.curriculumId == selected;
      })
      .toList(growable: false);
}

class AppRepository {
  AppRepository({
    required AppApi api,
    required LocalStore store,
    SyncEngine? syncEngine,
    SyncExecutor? syncExecutor,
    DateTime Function()? clock,
    String Function()? idGenerator,
    void Function()? onLocalChange,
    Future<void> Function(Duration delay)? sleeper,
    Future<void> Function()? onBeforeLogout,
    PendingUploadFileStore? uploadFileStore,
    UploadBackoff uploadBackoff = const UploadBackoff(),
  }) : _api = api,
       _store = store,
       _syncEngine =
           syncEngine ??
           SyncEngine(api: api, store: store, executor: syncExecutor),
       _syncExecutor = syncExecutor ?? directSyncExecutor,
       _clock = clock ?? DateTime.now,
       _idGenerator = idGenerator ?? const Uuid().v4,
       _onLocalChange = onLocalChange,
       _sleeper = sleeper ?? ((delay) => Future<void>.delayed(delay)),
       _onBeforeLogout = onBeforeLogout {
    _practiceRepository = PracticeRepository(
      api: api,
      store: store,
      syncEngine: _syncEngine,
      clock: _clock,
      sleeper: _sleeper,
      onLocalChange: _notifyLocalChange,
    );
    _knowledgeRepository = KnowledgeRepository(api: api, store: store);
    _statsRepository = StatsRepository(api);
    _exportRepository = ExportRepository(api);
    _orgRepository = OrgRepository(api);
    _uploadQueue = UploadQueue(
      store: store,
      files: uploadFileStore ?? MemoryPendingUploadFileStore(),
      requestSts: api.requestSts,
      uploadToSts: api.uploadToSts,
      mistakeExists: (id) async => await _mistakeEntity(id) != null,
      createMistake: _createUploadedMistake,
      idGenerator: _idGenerator,
      clock: _clock,
      backoff: uploadBackoff,
      onChanged: _emitDataChange,
    );
  }

  late final PracticeRepository _practiceRepository;
  late final KnowledgeRepository _knowledgeRepository;
  late final StatsRepository _statsRepository;
  late final ExportRepository _exportRepository;
  late final OrgRepository _orgRepository;
  late final UploadQueue _uploadQueue;
  final AppApi _api;
  final LocalStore _store;
  final SyncEngine _syncEngine;
  final SyncExecutor _syncExecutor;
  final DateTime Function() _clock;
  final String Function() _idGenerator;
  final void Function()? _onLocalChange;
  final Future<void> Function(Duration delay) _sleeper;
  final Future<void> Function()? _onBeforeLogout;
  final StreamController<AppSessionState> _sessionController =
      StreamController<AppSessionState>.broadcast();
  final StreamController<void> _dataController =
      StreamController<void>.broadcast();
  final StreamController<void> _uploadKickController =
      StreamController<void>.broadcast();

  AppSessionState _sessionState = AppSessionState.unknown;
  User? _currentUser;
  Object? _lastSyncError;

  Stream<AppSessionState> get sessionChanges => _sessionController.stream;
  Stream<void> get dataChanges => _dataController.stream;

  /// Fires when queued uploads should be attempted soon (enqueue, manual retry).
  Stream<void> get uploadKicks => _uploadKickController.stream;
  AppSessionState get sessionState => _sessionState;
  User? get currentUser => _currentUser;
  Object? get lastSyncError => _lastSyncError;
  bool get isAuthenticated => _sessionState == AppSessionState.authenticated;
  PracticeRepository get practice => _practiceRepository;
  KnowledgeRepository get knowledge => _knowledgeRepository;
  StatsRepository get stats => _statsRepository;
  OrgRepository get org => _orgRepository;
  ExportRepository get exports => _exportRepository;

  Future<void> requestSmsCode(String phone) => _api.requestSmsCode(phone);

  Future<void> registerPushToken(String platform, String token) =>
      _api.registerPushToken(platform, token);

  Future<bool> restoreSession() async {
    final tokens = await _api.currentTokens();
    if (tokens == null ||
        (tokens.accessToken.isEmpty && tokens.refreshToken.isEmpty)) {
      await _clearSession(notifyServer: false);
      return false;
    }
    await _activateSession(tokens);
    return true;
  }

  Future<void> login(
    String phone,
    String code, {
    bool confirmRestore = false,
  }) async {
    final tokens = await _api.login(
      phone,
      code,
      confirmRestore: confirmRestore,
    );
    await _activateSession(tokens);
  }

  Future<void> logout() => _clearSession(notifyServer: true);

  Future<User> loadProfile() async {
    final user = await _api.getProfile();
    _currentUser = user;
    return user;
  }

  Future<User> saveProfile({String? nickname, int? grade}) async {
    final user = await _api.updateProfile(nickname: nickname, grade: grade);
    _currentUser = user;
    return user;
  }

  /// Shrinks [image] to the avatar limits, uploads it via STS and binds it
  /// with `avatar_key`. Returns the refreshed user.
  Future<User> uploadAvatar(
    CapturedImage image, {
    void Function(double fraction)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final CapturedImage prepared;
    try {
      prepared = ImagePreprocessor(
        maxBytes: avatarMaxBytes,
        maxDimension: avatarMaxDimension,
      ).process(image.bytes, sourceName: image.fileName);
    } on ImageCaptureException catch (error) {
      throw AvatarException(error.message);
    }
    if (!avatarExtensions.contains(prepared.fileExtension)) {
      throw const AvatarException('头像仅支持 JPG、PNG、WebP 图片');
    }
    final sts = await _api.requestSts(
      purpose: 'avatar',
      fileExt: prepared.fileExtension,
      cancelToken: cancelToken,
    );
    if (sts.objectKey.isEmpty || sts.credential.url.isEmpty) {
      throw const AvatarException('上传凭证不完整，请稍后重试');
    }
    final limit = sts.maxBytes > 0 ? sts.maxBytes : avatarMaxBytes;
    if (prepared.bytes.length > limit) {
      throw const AvatarException('头像压缩后仍超过 1MB，请换一张图片');
    }
    await _api.uploadToSts(
      sts.credential.url,
      prepared.bytes,
      sts.contentType.isEmpty ? prepared.mimeType : sts.contentType,
      cancelToken: cancelToken,
      onSendProgress: onProgress == null
          ? null
          : (sent, total) => onProgress(total <= 0 ? 0 : sent / total),
    );
    final user = await _api.updateProfile(avatarKey: sts.objectKey);
    _currentUser = user;
    return user;
  }

  Future<User> clearAvatar() async {
    final user = await _api.updateProfile(avatarKey: '');
    _currentUser = user;
    return user;
  }

  Future<void> deleteAccount() async {
    await _api.deleteAccount();
    await _clearSession(notifyServer: false);
  }

  Future<void> handleSessionInvalidated() => _clearSession(notifyServer: false);

  Future<void> syncCatalog() => _syncEngine.syncScope(SyncScopes.catalog);

  Future<void> syncNow() async {
    if (!isAuthenticated) {
      return;
    }
    try {
      await _syncEngine.syncAll();
      _lastSyncError = null;
      _emitDataChange();
    } catch (error) {
      _lastSyncError = error;
      rethrow;
    }
  }

  Future<List<MistakeListItem>> fetchMistakes() async {
    final mistakes = await _store.fetchMistakes();
    final result = <MistakeListItem>[
      for (final upload in (await _uploadQueue.list()).reversed)
        MistakeListItem(
          mistake: _placeholderMistake(upload),
          syncStatus: LocalSyncStatus.pending,
          pendingUpload: upload,
        ),
    ];
    for (final mistake in mistakes) {
      final entity = await _mistakeEntity(mistake.id);
      result.add(
        MistakeListItem(
          mistake: mistake,
          syncStatus: entity?.syncStatus ?? LocalSyncStatus.synced,
        ),
      );
    }
    return List.unmodifiable(result);
  }

  Future<MistakeSearchResult> searchMistakes([
    MistakeFilter filter = const MistakeFilter(),
  ]) async {
    final catalog = await fetchCatalog();
    final tags = await _store.fetchTags();
    final subjectId =
        filter.subjectId != null &&
            catalog.subjects.any((subject) => subject.id == filter.subjectId)
        ? filter.subjectId
        : null;
    var knowledgePointId =
        filter.knowledgePointId != null &&
            catalog.knowledgePoints.any(
              (point) => point.id == filter.knowledgePointId,
            )
        ? filter.knowledgePointId
        : null;
    if (knowledgePointId != null && subjectId != null) {
      final point = catalog.knowledgePoints.firstWhere(
        (item) => item.id == knowledgePointId,
      );
      if (point.subjectId != subjectId) {
        knowledgePointId = null;
      }
    }
    final tagId =
        filter.tagId != null && tags.any((tag) => tag.id == filter.tagId)
        ? filter.tagId
        : null;
    const masteryValues = {'UNMASTERED', 'REVIEWING', 'MASTERED'};
    final mastery = masteryValues.contains(filter.mastery)
        ? filter.mastery
        : null;
    final effectiveFilter = MistakeFilter(
      query: filter.query,
      subjectId: subjectId,
      knowledgePointId: knowledgePointId,
      tagId: tagId,
      mastery: mastery,
    );
    final query = filter.query.trim().toLowerCase();
    final items = await fetchMistakes();
    final filtered = items
        .where((item) {
          final mistake = item.mistake;
          if (query.isNotEmpty &&
              !mistake.content.stemText.toLowerCase().contains(query) &&
              !mistake.content.analysis.toLowerCase().contains(query)) {
            return false;
          }
          if (subjectId != null && mistake.subjectId != subjectId) {
            return false;
          }
          if (knowledgePointId != null &&
              !mistake.kpIds.contains(knowledgePointId)) {
            return false;
          }
          if (tagId != null && !mistake.tagIds.contains(tagId)) {
            return false;
          }
          if (mastery != null && mistake.mastery != mastery) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
    return MistakeSearchResult(
      items: List.unmodifiable(filtered),
      filter: effectiveFilter,
    );
  }

  Future<Mistake> createMistake({
    required int subjectId,
    required String stemText,
    required String answer,
    String analysis = '',
    String stemLatex = '',
    String myAnswer = '',
    int difficulty = 3,
    List<String> tagIds = const <String>[],
    List<int> kpIds = const <int>[],
  }) async {
    _validateMistakeInput(
      subjectId: subjectId,
      stemText: stemText,
      answer: answer,
      difficulty: difficulty,
    );
    await _requireCatalogSubject(subjectId, kpIds);
    final now = _clock().toUtc();
    final mistake = Mistake(
      id: _idGenerator(),
      subjectId: subjectId,
      content: MistakeContent(
        stemText: stemText.trim(),
        stemLatex: stemLatex.trim(),
        answer: answer.trim(),
        myAnswer: myAnswer.trim(),
        analysis: analysis.trim(),
      ),
      source: 'MANUAL',
      difficulty: difficulty,
      tagIds: _deduplicate(tagIds),
      kpIds: _deduplicate(kpIds),
      createdAt: now,
      updatedAt: now,
    );
    await _writeMistake(mistake, op: SyncOps.create, baseSeq: 0);
    return mistake;
  }

  Future<Mistake> createImageMistake(
    CapturedImage image, {
    required int subjectId,
    int difficulty = 3,
    CancelToken? cancelToken,
  }) async {
    _validateImageMistakeInput(image, subjectId, difficulty);
    await _requireCatalogSubject(subjectId);
    _throwIfOcrCancelled(cancelToken);
    final sts = await _api.requestSts(
      purpose: 'mistake_image',
      fileExt: image.fileExtension,
      cancelToken: cancelToken,
    );
    _throwIfOcrCancelled(cancelToken);
    if (sts.objectKey.isEmpty || sts.credential.url.isEmpty) {
      throw const ImageOcrException('上传凭证不完整，请稍后重试');
    }
    await _api.uploadToSts(
      sts.credential.url,
      image.bytes,
      image.mimeType,
      cancelToken: cancelToken,
    );
    _throwIfOcrCancelled(cancelToken);
    await _requireCatalogSubject(subjectId);
    _throwIfOcrCancelled(cancelToken);
    final now = _clock().toUtc();
    final mistake = Mistake(
      id: _idGenerator(),
      subjectId: subjectId,
      content: MistakeContent(images: [sts.objectKey]),
      ocrStatus: 'RECOGNIZING',
      source: 'capture',
      difficulty: difficulty,
      createdAt: now,
      updatedAt: now,
    );
    await _writeMistake(mistake, op: SyncOps.create, baseSeq: 0);
    return mistake;
  }

  /// Saves the image locally and queues it for upload; works offline. The
  /// returned mistake is a placeholder whose id is the future mistake id.
  Future<Mistake> enqueueImageUpload(
    CapturedImage image, {
    required int subjectId,
    int difficulty = 3,
  }) async {
    _validateImageMistakeInput(image, subjectId, difficulty);
    await _requireCatalogSubject(subjectId);
    final upload = await _uploadQueue.enqueue(
      image,
      subjectId: subjectId,
      difficulty: difficulty,
    );
    _kickUploads();
    return _placeholderMistake(upload);
  }

  Future<List<PendingUpload>> fetchPendingUploads() => _uploadQueue.list();

  Future<void> cancelPendingUpload(String id) => _uploadQueue.cancel(id);

  Future<void> retryPendingUpload(String id) async {
    await _uploadQueue.retry(id);
    _kickUploads();
  }

  Future<void> retryAllPendingUploads() async {
    for (final item in await _uploadQueue.list()) {
      if (item.state == PendingUploadState.failed) {
        await _uploadQueue.retry(item.id);
      }
    }
    _kickUploads();
  }

  /// Runs due uploads. No-op while signed out.
  Future<void> processPendingUploads({bool ignoreBackoff = false}) async {
    if (!isAuthenticated) {
      return;
    }
    await _uploadQueue.processDue(ignoreBackoff: ignoreBackoff);
  }

  Future<DateTime?> nextUploadAttemptAt() => _uploadQueue.nextAttemptAt();

  Future<void> sweepOrphanUploads() => _uploadQueue.sweepOrphans();

  void _kickUploads() {
    if (!_uploadKickController.isClosed) {
      _uploadKickController.add(null);
    }
  }

  Mistake _placeholderMistake(PendingUpload upload) {
    return Mistake(
      id: upload.id,
      subjectId: upload.subjectId,
      content: MistakeContent(stemText: '图片错题（${upload.state.label}）'),
      ocrStatus: 'PENDING_UPLOAD',
      source: 'capture',
      difficulty: upload.difficulty,
      createdAt: upload.createdAt,
      updatedAt: upload.updatedAt,
    );
  }

  Future<void> _createUploadedMistake(PendingUpload upload) async {
    try {
      await _requireCatalogSubject(upload.subjectId);
    } on CatalogSelectionException catch (error) {
      throw UploadPermanentFailure(error.message);
    }
    final mistake = Mistake(
      id: upload.id,
      subjectId: upload.subjectId,
      content: MistakeContent(images: [upload.objectKey]),
      ocrStatus: 'RECOGNIZING',
      source: 'capture',
      difficulty: upload.difficulty,
      createdAt: upload.createdAt,
      updatedAt: _clock().toUtc(),
    );
    await _writeMistake(mistake, op: SyncOps.create, baseSeq: 0);
  }

  Future<Mistake> recognizeImageMistake(
    String mistakeId, {
    Duration timeout = const Duration(seconds: 60),
    Duration pollInterval = const Duration(seconds: 1),
    CancelToken? cancelToken,
  }) async {
    if (timeout < Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'Must not be negative.');
    }
    if (pollInterval <= Duration.zero) {
      throw ArgumentError.value(
        pollInterval,
        'pollInterval',
        'Must be greater than zero.',
      );
    }
    _throwIfOcrCancelled(cancelToken);
    await _syncEngine.syncScope(SyncScopes.userData);
    _throwIfOcrCancelled(cancelToken);
    final entity = await _mistakeEntity(mistakeId);
    if (entity?.syncStatus == LocalSyncStatus.failed) {
      throw const ImageOcrException('图片错题同步失败，请检查网络后重试');
    }

    final stopwatch = Stopwatch()..start();
    while (true) {
      _throwIfOcrCancelled(cancelToken);
      final Mistake current;
      try {
        current = await _api.getMistake(mistakeId, cancelToken: cancelToken);
      } on DioException catch (error) {
        if (error.type == DioExceptionType.cancel) {
          throw const ImageOcrException('图片识别已取消');
        }
        rethrow;
      }
      _throwIfOcrCancelled(cancelToken);
      if (current.ocrStatus == 'DONE') {
        await _storeRemoteMistake(current);
        _throwIfOcrCancelled(cancelToken);
        _emitDataChange();
        return current;
      }
      if (current.ocrStatus == 'FAILED') {
        await _storeRemoteMistake(current);
        _throwIfOcrCancelled(cancelToken);
        _emitDataChange();
        throw const ImageOcrException('图片识别失败，请重新选择图片或稍后重试');
      }
      final remaining = timeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('图片识别超时', timeout);
      }
      await _sleepForOcr(
        remaining < pollInterval ? remaining : pollInterval,
        cancelToken,
      );
    }
  }

  Future<Mistake?> confirmImageMistake(
    Mistake recognized, {
    required MistakeContent content,
    required int subjectId,
    required int difficulty,
    List<int> kpIds = const <int>[],
    bool accepted = true,
    CancelToken? cancelToken,
  }) async {
    _validateSubjectAndDifficulty(subjectId, difficulty);
    if (accepted) {
      await _requireCatalogSubject(subjectId, kpIds);
    }
    _throwIfOcrCancelled(cancelToken);
    final confirmedKpIds = List<int>.unmodifiable(kpIds.toSet());
    final response = await _api.confirmOcr(
      recognized.id,
      content,
      kpIds: confirmedKpIds,
      accepted: accepted,
      cancelToken: cancelToken,
    );
    _throwIfOcrCancelled(cancelToken);
    final entity = await _mistakeEntity(recognized.id);
    if (!accepted) {
      await _applyRemoteMistakeDelete(recognized.id, entity?.syncSeq ?? 0);
      _notifyLocalChange();
      return null;
    }

    final needsMetadataUpdate =
        response.subjectId != subjectId || response.difficulty != difficulty;
    final confirmed = response.copyWith(
      subjectId: subjectId,
      content: content,
      difficulty: difficulty,
      kpIds: confirmedKpIds,
      source: response.source.isEmpty ? recognized.source : response.source,
      createdAt: response.createdAt ?? recognized.createdAt,
      updatedAt: response.updatedAt ?? _clock().toUtc(),
    );
    if (needsMetadataUpdate) {
      await _writeMistake(
        confirmed,
        op: SyncOps.update,
        baseSeq: entity?.syncSeq ?? 0,
      );
    } else {
      await _storeRemoteMistake(confirmed, entity: entity);
      _notifyLocalChange();
    }
    return confirmed;
  }

  Future<Mistake> updateMistake(
    Mistake original, {
    int? subjectId,
    String? stemText,
    String? answer,
    String? analysis,
    String? stemLatex,
    String? myAnswer,
    int? difficulty,
    List<String>? tagIds,
    List<int>? kpIds,
  }) async {
    final nextSubjectId = subjectId ?? original.subjectId;
    final nextStem = stemText ?? original.content.stemText;
    final nextAnswer = answer ?? original.content.answer;
    final nextDifficulty = difficulty ?? original.difficulty;
    _validateMistakeInput(
      subjectId: nextSubjectId,
      stemText: nextStem,
      answer: nextAnswer,
      difficulty: nextDifficulty,
    );
    await _requireCatalogSubject(nextSubjectId, kpIds ?? original.kpIds);
    final entity = await _mistakeEntity(original.id);
    final mistake = original.copyWith(
      subjectId: nextSubjectId,
      content: original.content.copyWith(
        stemText: nextStem.trim(),
        stemLatex: (stemLatex ?? original.content.stemLatex).trim(),
        answer: nextAnswer.trim(),
        myAnswer: (myAnswer ?? original.content.myAnswer).trim(),
        analysis: (analysis ?? original.content.analysis).trim(),
      ),
      source: original.source.isEmpty ? 'MANUAL' : original.source,
      difficulty: nextDifficulty,
      tagIds: _deduplicate(tagIds ?? original.tagIds),
      kpIds: _deduplicate(kpIds ?? original.kpIds),
      createdAt: original.createdAt ?? _clock().toUtc(),
      updatedAt: _clock().toUtc(),
    );
    await _writeMistake(
      mistake,
      op: SyncOps.update,
      baseSeq: entity?.syncSeq ?? 0,
    );
    return mistake;
  }

  Future<void> _requireCatalogSubject(
    int subjectId, [
    List<int> kpIds = const [],
  ]) async {
    final catalog = await fetchCatalog();
    if (!catalog.subjects.any((subject) => subject.id == subjectId)) {
      throw CatalogSelectionException('学科不可用，请同步知识目录后重新选择学科');
    }
    final available = catalog.knowledgePoints
        .where((point) => point.subjectId == subjectId)
        .map((point) => point.id)
        .toSet();
    if (kpIds.any((id) => !available.contains(id))) {
      throw CatalogSelectionException('知识点不可用或不属于当前学科，请重新选择');
    }
  }

  Future<void> deleteMistake(String mistakeId) async {
    if (await _uploadQueue.get(mistakeId) != null) {
      await _uploadQueue.cancel(mistakeId);
      return;
    }
    final entity = await _mistakeEntity(mistakeId);
    await _store.applyLocalMutation(
      SyncScopes.userData,
      Mutation(
        mutationId: _idGenerator(),
        entityType: 'mistake',
        entityId: mistakeId,
        op: SyncOps.delete,
        baseSeq: entity?.syncSeq ?? 0,
        clientUpdatedAt: _clock(),
      ),
    );
    _notifyLocalChange();
  }

  Future<List<Tag>> fetchTags() async {
    return List.unmodifiable(await _store.fetchTags());
  }

  Future<Tag> createTag(String name, {int? sortOrder}) async {
    final normalizedName = _validateTagName(name);
    final tags = await _store.fetchTags();
    final nextSortOrder =
        sortOrder ??
        (tags.isEmpty
            ? 0
            : tags
                      .map((tag) => tag.sortOrder)
                      .reduce((left, right) => left > right ? left : right) +
                  1);
    _validateTagSortOrder(nextSortOrder);
    final now = _clock().toUtc();
    final tag = Tag(
      id: _idGenerator(),
      userId: '',
      name: normalizedName,
      type: 'CUSTOM',
      sortOrder: nextSortOrder,
      createdAt: now,
      updatedAt: now,
    );
    await _writeTag(tag, op: SyncOps.create, baseSeq: 0);
    return tag;
  }

  Future<Tag> updateTag(Tag original, {String? name, int? sortOrder}) async {
    _ensureCustomTag(original);
    final nextSortOrder = sortOrder ?? original.sortOrder;
    _validateTagSortOrder(nextSortOrder);
    final tag = original.copyWith(
      name: _validateTagName(name ?? original.name),
      sortOrder: nextSortOrder,
      updatedAt: _clock().toUtc(),
    );
    final entity = await _tagEntity(original.id);
    await _writeTag(tag, op: SyncOps.update, baseSeq: entity?.syncSeq ?? 0);
    return tag;
  }

  Future<void> deleteTag(Tag original) async {
    _ensureCustomTag(original);
    final entity = await _tagEntity(original.id);
    await _store.applyLocalMutation(
      SyncScopes.userData,
      Mutation(
        mutationId: _idGenerator(),
        entityType: 'tag',
        entityId: original.id,
        op: SyncOps.delete,
        baseSeq: entity?.syncSeq ?? 0,
        clientUpdatedAt: _clock(),
      ),
    );
    _notifyLocalChange();
  }

  Future<List<DueReviewItem>> fetchDueReviewQueue({
    DateTime? now,
    int limit = 50,
  }) async {
    final plans = await _store.fetchDueReviewPlans(now: now, limit: limit);
    final mistakes = await _store.mistakesByIds(
      plans.map((plan) => plan.mistakeId),
    );
    final byId = <String, Mistake>{
      for (final mistake in mistakes) mistake.id: mistake,
    };
    return List.unmodifiable(
      plans.map((plan) {
        final mistake = byId[plan.mistakeId];
        return mistake == null
            ? null
            : DueReviewItem(plan: plan, mistake: mistake);
      }).whereType<DueReviewItem>(),
    );
  }

  Future<ReviewLog> submitReview(
    ReviewPlan plan,
    String grade, {
    int durationMs = 0,
    DateTime? reviewedAt,
  }) async {
    if (!Grade.values.contains(grade)) {
      throw ArgumentError.value(grade, 'grade', 'Unsupported review grade.');
    }
    if (durationMs < 0) {
      throw ArgumentError.value(
        durationMs,
        'durationMs',
        'Must not be negative.',
      );
    }
    final now = (reviewedAt ?? _clock()).toUtc();
    final currentState = ReviewState(
      intervalDays: plan.intervalDays,
      easeFactor: plan.easeFactor,
      reviewCount: plan.reviewCount,
      lapseCount: plan.lapseCount,
      consecutiveRemembered: plan.consecutiveRemembered,
      mastery: plan.mastery.isEmpty ? Mastery.unmastered : plan.mastery,
    );
    final nextState = ReviewEngine.schedule(currentState, grade);
    final updatedPlan = plan.copyWith(
      nextReviewAt: ReviewEngine.nextReviewAt(nextState, now),
      intervalDays: nextState.intervalDays,
      easeFactor: nextState.easeFactor,
      reviewCount: nextState.reviewCount,
      lapseCount: nextState.lapseCount,
      consecutiveRemembered: nextState.consecutiveRemembered,
      mastery: nextState.mastery,
    );
    final entity = await _reviewPlanEntity(plan.id);
    final cursor = await _store.cursor(SyncScopes.reviewData);
    await _store.applyChanges(SyncScopes.reviewData, [
      PullChange(
        syncSeq: entity?.syncSeq ?? 0,
        entityType: 'review_plan',
        entityId: plan.id,
        op: SyncOps.upsert,
        updatedAt: now,
        payload: updatedPlan.toJson(),
      ),
    ], cursor);

    final log = ReviewLog(
      id: _idGenerator(),
      planId: plan.id,
      mistakeId: plan.mistakeId,
      grade: grade,
      durationMs: durationMs,
      reviewedAt: now,
    );
    await _store.applyLocalMutation(
      SyncScopes.reviewData,
      Mutation(
        mutationId: _idGenerator(),
        entityType: 'review_log',
        entityId: log.id,
        op: SyncOps.create,
        clientUpdatedAt: now,
        payload: log.toJson(),
      ),
    );
    _notifyLocalChange();
    return log;
  }

  Future<AppCatalog> fetchCatalog() async {
    final subjects = await _store.fetchSubjects();
    final knowledgePoints = await _store.fetchKnowledgePoints();
    final knowledgeEdges = await _store.fetchKnowledgeEdges();
    final selections = await _knowledgeRepository.ensureSelections();
    return AppCatalog(
      subjects: List.unmodifiable(subjects),
      knowledgePoints: List.unmodifiable(knowledgePoints),
      knowledgeEdges: List.unmodifiable(knowledgeEdges),
      curriculumSelections: selections,
    );
  }

  Future<List<LocalSnapshot>> fetchMistakeSnapshots(String mistakeId) {
    return _store.fetchConflictSnapshots(
      SyncScopes.userData,
      'mistake',
      mistakeId,
    );
  }

  Future<List<DeadMutation>> fetchDeadMutations() async {
    final dead = await _store.fetchDeadMutations();
    return List.unmodifiable(
      dead.where(
        (item) =>
            item.scope == SyncScopes.userData ||
            item.scope == SyncScopes.reviewData,
      ),
    );
  }

  Future<int> deadMutationCount() async {
    return (await fetchDeadMutations()).length;
  }

  Future<void> retryDeadMutation(String scope, String mutationId) async {
    await _store.retryFailedMutation(scope, mutationId);
    _notifyLocalChange();
  }

  Future<void> discardDeadMutation(String scope, String mutationId) async {
    await _store.discardFailedMutation(scope, mutationId);
    _notifyLocalChange();
  }

  Future<void> dispose() async {
    _syncEngine.cancel();
    await _syncEngine.whenIdle();
    await _sessionController.close();
    await _dataController.close();
    await _uploadKickController.close();
  }

  Future<void> _activateSession(TokenPair tokens) async {
    await _syncExecutor(() async {
      _syncEngine.resume();
      _currentUser = tokens.user;
      _lastSyncError = null;
      _setSessionState(AppSessionState.authenticated);
    });
    try {
      await syncCatalog();
      _lastSyncError = null;
    } catch (error) {
      _lastSyncError = error;
    }
    _emitDataChange();
  }

  Future<void> _clearSession({required bool notifyServer}) async {
    _syncEngine.cancel();
    if (notifyServer) {
      try {
        await _onBeforeLogout?.call();
      } catch (_) {}
    }
    await _syncEngine.whenIdle();
    final remoteLogout = notifyServer
        ? _logoutIgnoringNetworkErrors()
        : Future<void>.value();
    _currentUser = null;
    _lastSyncError = null;
    _knowledgeRepository.resetSelections();
    _setSessionState(AppSessionState.unauthenticated);
    try {
      await _uploadQueue.wipe();
    } catch (_) {}
    await _syncExecutor(() async {
      try {
        await _api.clearLocalCredentials();
      } finally {
        try {
          await _store.resetAll();
        } finally {
          await _store.clearAllSnapshots();
        }
      }
    });
    _emitDataChange();
    await remoteLogout;
  }

  Future<void> _logoutIgnoringNetworkErrors() async {
    try {
      await _api.logout();
    } catch (_) {}
  }

  Future<void> _writeMistake(
    Mistake mistake, {
    required String op,
    required int baseSeq,
  }) async {
    await _store.applyLocalMutation(
      SyncScopes.userData,
      Mutation(
        mutationId: _idGenerator(),
        entityType: 'mistake',
        entityId: mistake.id,
        op: op,
        baseSeq: baseSeq,
        clientUpdatedAt: _clock(),
        payload: mistake.toJson(),
      ),
    );
    _notifyLocalChange();
  }

  Future<void> _writeTag(
    Tag tag, {
    required String op,
    required int baseSeq,
  }) async {
    await _store.applyLocalMutation(
      SyncScopes.userData,
      Mutation(
        mutationId: _idGenerator(),
        entityType: 'tag',
        entityId: tag.id,
        op: op,
        baseSeq: baseSeq,
        clientUpdatedAt: _clock(),
        payload: tag.toJson(),
      ),
    );
    _notifyLocalChange();
  }

  Future<void> _storeRemoteMistake(
    Mistake mistake, {
    LocalEntity? entity,
  }) async {
    final existing = entity ?? await _mistakeEntity(mistake.id);
    final cursor = await _store.cursor(SyncScopes.userData);
    await _store.applyChanges(SyncScopes.userData, [
      PullChange(
        syncSeq: existing?.syncSeq ?? 0,
        entityType: existing?.entityType ?? 'mistake',
        entityId: mistake.id,
        op: SyncOps.upsert,
        updatedAt: mistake.updatedAt,
        payload: mistake.toJson(),
      ),
    ], cursor);
  }

  Future<void> _applyRemoteMistakeDelete(String id, int syncSeq) async {
    final cursor = await _store.cursor(SyncScopes.userData);
    await _store.applyChanges(SyncScopes.userData, [
      PullChange(
        syncSeq: syncSeq,
        entityType: 'mistake',
        entityId: id,
        op: SyncOps.delete,
        updatedAt: _clock(),
      ),
    ], cursor);
  }

  Future<void> _sleepForOcr(Duration delay, CancelToken? cancelToken) async {
    if (cancelToken == null) {
      await _sleeper(delay);
      return;
    }
    await Future.any<void>([
      _sleeper(delay),
      cancelToken.whenCancel.then<void>((_) {}),
    ]);
    _throwIfOcrCancelled(cancelToken);
  }

  static void _throwIfOcrCancelled(CancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      throw const ImageOcrException('图片识别已取消');
    }
  }

  static void _validateImageMistakeInput(
    CapturedImage image,
    int subjectId,
    int difficulty,
  ) {
    _validateSubjectAndDifficulty(subjectId, difficulty);
    if (image.bytes.isEmpty) {
      throw ArgumentError.value(image.bytes, 'image', 'Must not be empty.');
    }
    const mimeTypes = <String, String>{
      'jpg': 'image/jpeg',
      'png': 'image/png',
      'webp': 'image/webp',
    };
    if (mimeTypes[image.fileExtension] != image.mimeType) {
      throw ArgumentError.value(
        image.fileExtension,
        'image',
        'Unsupported image format or MIME type.',
      );
    }
  }

  static void _validateSubjectAndDifficulty(int subjectId, int difficulty) {
    if (subjectId <= 0) {
      throw ArgumentError.value(
        subjectId,
        'subjectId',
        'Must select a subject.',
      );
    }
    if (difficulty < 1 || difficulty > 5) {
      throw ArgumentError.value(
        difficulty,
        'difficulty',
        'Must be from 1 to 5.',
      );
    }
  }

  Future<LocalEntity?> _mistakeEntity(String id) async {
    return await _store.getEntity(SyncScopes.userData, 'mistake', id) ??
        await _store.getEntity(SyncScopes.userData, 'mistakes', id);
  }

  Future<LocalEntity?> _tagEntity(String id) async {
    return await _store.getEntity(SyncScopes.userData, 'tag', id) ??
        await _store.getEntity(SyncScopes.userData, 'tags', id);
  }

  Future<LocalEntity?> _reviewPlanEntity(String id) async {
    return await _store.getEntity(SyncScopes.reviewData, 'review_plan', id) ??
        await _store.getEntity(SyncScopes.reviewData, 'review_plans', id);
  }

  void _setSessionState(AppSessionState value) {
    if (_sessionState == value) {
      return;
    }
    _sessionState = value;
    if (!_sessionController.isClosed) {
      _sessionController.add(value);
    }
  }

  void _notifyLocalChange() {
    _onLocalChange?.call();
    _emitDataChange();
  }

  void _emitDataChange() {
    if (!_dataController.isClosed) {
      _dataController.add(null);
    }
  }

  static List<T> _deduplicate<T>(Iterable<T> values) {
    return List<T>.unmodifiable(values.toSet());
  }

  static String _validateTagName(String name) {
    final normalized = name.trim();
    final length = normalized.runes.length;
    if (length < 1 || length > 30) {
      throw ArgumentError.value(name, 'name', '标签名称需为 1–30 字');
    }
    return normalized;
  }

  static void _validateTagSortOrder(int sortOrder) {
    if (sortOrder < 0) {
      throw ArgumentError.value(
        sortOrder,
        'sortOrder',
        'Must not be negative.',
      );
    }
  }

  static void _ensureCustomTag(Tag tag) {
    if (tag.isSystem) {
      throw StateError('系统预置标签为只读');
    }
  }

  static void _validateMistakeInput({
    required int subjectId,
    required String stemText,
    required String answer,
    required int difficulty,
  }) {
    if (subjectId <= 0) {
      throw ArgumentError.value(
        subjectId,
        'subjectId',
        'Must select a subject.',
      );
    }
    if (stemText.trim().isEmpty) {
      throw ArgumentError.value(stemText, 'stemText', 'Must not be empty.');
    }
    if (answer.trim().isEmpty) {
      throw ArgumentError.value(answer, 'answer', 'Must not be empty.');
    }
    if (difficulty < 1 || difficulty > 5) {
      throw ArgumentError.value(
        difficulty,
        'difficulty',
        'Must be from 1 to 5.',
      );
    }
  }
}
