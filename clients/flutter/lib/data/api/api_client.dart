import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:math_mistakes/data/api/notebook_api.dart';
import 'notebook_image_api.dart';
import 'package:math_mistakes/config/environment.dart';
import 'package:math_mistakes/core/models/auth.dart';
import 'package:math_mistakes/core/models/curriculum.dart';
import 'package:math_mistakes/core/models/export.dart';
import 'package:math_mistakes/core/models/json_utils.dart';
import 'package:math_mistakes/core/models/knowledge.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/notification_preferences.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/core/models/stats.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/core/sync/sync_api.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/api/catalog_etag_store_base.dart';
import 'package:math_mistakes/data/repository/tag_rules.dart';
import 'package:math_mistakes/data/auth/token_store_base.dart';

typedef ApiSleeper = Future<void> Function(Duration delay);
typedef SessionInvalidatedCallback = FutureOr<void> Function();

final math.Random _random = math.Random();

Future<void> _defaultSleeper(Duration delay) => Future<void>.delayed(delay);

class ApiClient implements SyncApi, NotebookApi, NotebookImageApi {
  @override
  Future<Uint8List> notebookImage(String reference, String scope) async {
    final key = reference.startsWith('/uploads/dev/')
        ? reference.substring('/uploads/dev/'.length)
        : reference;
    if (!RegExp(r'^[A-Za-z0-9_-]+/[A-Za-z0-9_./-]+$').hasMatch(key) ||
        key.contains('..')) {
      throw const FormatException('仅支持当前账号受保护的图片引用');
    }
    final contentImage = key.startsWith('content/');
    final response = await _performRequest(
      method: 'GET',
      path: contentImage ? '/knowledge/content/images' : '/uploads/dev/$key',
      queryParameters: contentImage ? {'key': key} : null,
      responseType: ResponseType.bytes,
      retryBudget: 0,
      expectedNotebookScope: scope,
    );
    _ensureSuccess(response);
    final data = response.data;
    if (data is! List<int> || data.length > 8 * 1024 * 1024) {
      throw const FormatException('图片不可用或过大');
    }
    return Uint8List.fromList(data);
  }

  @override
  String get notebookEnvironment => _baseUrl;
  @override
  Future<Map<String, dynamic>> notebookRequest(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    String? expectedScope,
  }) async {
    final uri = Uri.parse(path);
    final response = await _performRequest(
      method: method,
      path: uri.path,
      queryParameters: uri.queryParameters,
      data: body,
      retryBudget: 0,
      expectedNotebookScope: expectedScope,
    );
    _ensureSuccess(response);
    return response.data is Map
        ? Map<String, dynamic>.from(response.data as Map)
        : <String, dynamic>{};
  }

  ApiClient({
    String? baseUrl,
    required this.deviceId,
    TokenStore? tokenStore,
    CatalogEtagStore? catalogEtagStore,
    Dio? dio,
    Duration connectTimeout = const Duration(seconds: 10),
    Duration requestTimeout = const Duration(seconds: 30),
    Duration uploadTimeout = const Duration(seconds: 120),
    this.maxRetries = 5,
    ApiSleeper? sleeper,
    double Function()? randomDouble,
    DateTime Function()? now,
    Set<String> allowedUploadHosts = const <String>{},
    SessionInvalidatedCallback? onSessionInvalidated,
  }) : assert(maxRetries >= 0),
       _baseUrl = baseUrl ?? Environment.mistakeBaseUrl,
       _tokenStore = tokenStore ?? MemoryTokenStore(),
       _catalogEtagStore = catalogEtagStore ?? MemoryCatalogEtagStore(),
       _dio = dio ?? Dio(),
       _requestTimeout = requestTimeout,
       _uploadTimeout = uploadTimeout,
       _sleeper = sleeper ?? _defaultSleeper,
       _randomDouble = randomDouble ?? _random.nextDouble,
       _now = now ?? DateTime.now,
       _allowedUploadHosts = allowedUploadHosts
           .map((host) => host.toLowerCase())
           .toSet(),
       _onSessionInvalidated = onSessionInvalidated {
    _dio.options
      ..baseUrl = _baseUrl
      ..connectTimeout = connectTimeout
      ..sendTimeout = requestTimeout
      ..receiveTimeout = requestTimeout
      ..validateStatus = (_) => true;
    _dio.options.headers.removeWhere(
      (key, _) => key.toLowerCase() == 'authorization',
    );
  }

  static const Duration _baseBackoff = Duration(seconds: 1);
  static const Duration _maxBackoff = Duration(minutes: 5);

  final String deviceId;
  final int maxRetries;
  final String _baseUrl;
  final TokenStore _tokenStore;
  final CatalogEtagStore _catalogEtagStore;
  final Dio _dio;
  final Duration _requestTimeout;
  final Duration _uploadTimeout;
  final ApiSleeper _sleeper;
  final double Function() _randomDouble;
  final DateTime Function() _now;
  final Set<String> _allowedUploadHosts;
  final SessionInvalidatedCallback? _onSessionInvalidated;

  TokenPair? _cachedTokens;
  bool _tokensLoaded = false;
  Future<TokenPair?>? _tokenLoadFuture;
  Future<TokenPair?>? _refreshFuture;
  CancelToken _syncCancelToken = CancelToken();

  String? _catalogEtag;
  bool _etagLoaded = false;
  Future<String?>? _etagLoadFuture;

  Future<TokenPair?> currentTokens() {
    if (_tokensLoaded) {
      return Future<TokenPair?>.value(_cachedTokens);
    }
    return _tokenLoadFuture ??= _loadTokens();
  }

  Future<TokenPair?> reloadTokens() async {
    final tokens = await _tokenStore.load();
    _cachedTokens = tokens;
    _tokensLoaded = true;
    return tokens;
  }

  Future<void> clearLocalCredentials() async {
    await Future.wait(<Future<void>>[_clearTokens(), clearCatalogEtag()]);
  }

  Future<TokenPair?> _loadTokens() async {
    try {
      final stored = await _tokenStore.load();
      if (!_tokensLoaded) {
        _cachedTokens = stored;
        _tokensLoaded = true;
      }
      return _cachedTokens;
    } finally {
      _tokenLoadFuture = null;
    }
  }

  Future<TokenPair> _saveTokens(TokenPair tokens) async {
    final stamped = tokens.copyWith(
      savedAtEpochSec: _now().toUtc().millisecondsSinceEpoch ~/ 1000,
    );
    _cachedTokens = stamped;
    _tokensLoaded = true;
    await _tokenStore.save(stamped);
    return stamped;
  }

  Future<void> _clearTokens() async {
    _cachedTokens = null;
    _tokensLoaded = true;
    await _tokenStore.clear();
  }

  Future<void> requestSmsCode(String phone, {CancelToken? cancelToken}) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/auth/sms-code',
      authenticated: false,
      data: <String, dynamic>{'phone': phone},
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
  }

  Future<TokenPair> login(
    String phone,
    String code, {
    bool confirmRestore = false,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/auth/login',
      authenticated: false,
      data: <String, dynamic>{
        'phone': phone,
        'code': code,
        'device_id': deviceId,
        'confirm_restore': confirmRestore,
      },
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return _saveTokens(TokenPair.fromJson(_jsonObject(response)));
  }

  Future<Map<String, dynamic>> previewLearnerHandoff(String code) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/auth/learner/handoff/preview',
      authenticated: false,
      data: {'code': code.trim()},
    );
    _ensureSuccess(response);
    return _jsonObject(response);
  }

  Future<TokenPair> learnerLogin(Map<String, dynamic> credentials) async {
    final accepting = credentials.containsKey('code');
    final recovering = credentials.containsKey('new_password');
    final response = await _performRequest(
      method: 'POST',
      path: recovering
          ? '/auth/learner/recovery'
          : accepting
          ? '/auth/learner/handoff/accept'
          : '/auth/learner/login',
      authenticated: false,
      data: {...credentials, 'device_id': deviceId},
      retryBudget: 0,
    );
    _ensureSuccess(response);
    return _saveTokens(TokenPair.fromJson(_jsonObject(response)));
  }

  Future<TokenPair> refresh(
    String refreshToken, {
    CancelToken? cancelToken,
  }) async {
    final tokens = await _refreshSingleFlight(
      refreshToken,
      cancelToken: cancelToken,
    );
    if (tokens == null) {
      throw StateError('No session is available to refresh.');
    }
    return tokens;
  }

  Future<User> getProfile({CancelToken? cancelToken}) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/users/me',
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return User.fromJson(_jsonObject(response));
  }

  Future<User> updateProfile({
    String? nickname,
    int? grade,
    String? avatarKey,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'PATCH',
      path: '/users/me',
      data: <String, dynamic>{
        'nickname': ?nickname,
        'grade': ?grade,
        'avatar_key': ?avatarKey,
      },
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return User.fromJson(_jsonObject(response));
  }

  Future<void> deleteAccount({CancelToken? cancelToken}) async {
    final response = await _performRequest(
      method: 'DELETE',
      path: '/users/me',
      retryBudget: 0,
      refreshOnUnauthorized: false,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
  }

  Future<void> logout({CancelToken? cancelToken}) async {
    try {
      final response = await _performRequest(
        method: 'POST',
        path: '/auth/logout',
        cancelToken: cancelToken,
      );
      _ensureSuccess(response);
    } finally {
      await Future.wait(<Future<void>>[_clearTokens(), clearCatalogEtag()]);
    }
  }

  Future<Mistake> getMistake(String id, {CancelToken? cancelToken}) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/mistakes/${Uri.encodeComponent(id)}',
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return Mistake.fromJson(_jsonObject(response));
  }

  Future<Mistake> confirmOcr(
    String id,
    MistakeContent content, {
    List<int> kpIds = const <int>[],
    bool accepted = true,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/mistakes/${Uri.encodeComponent(id)}/confirm-ocr',
      data: <String, dynamic>{
        'content': content.toJson(),
        'kp_ids': kpIds,
        'accepted': accepted,
      },
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return Mistake.fromJson(_jsonObject(response));
  }

  Future<StsResponse> requestSts({
    required String purpose,
    required String fileExt,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/uploads/sts',
      data: <String, dynamic>{'purpose': purpose, 'file_ext': fileExt},
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return StsResponse.fromJson(_jsonObject(response));
  }

  Future<void> uploadToSts(
    String url,
    List<int> bytes,
    String contentType, {
    CancelToken? cancelToken,
    void Function(int sent, int total)? onSendProgress,
  }) async {
    final uri = Uri.parse(url);
    if (!uri.isAbsolute || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw ArgumentError.value(url, 'url', 'Expected an absolute HTTP(S) URL');
    }
    final presigned = uri.queryParameters.keys.any(
      (key) => key.toLowerCase() == 'x-amz-signature',
    );
    if (!presigned) {
      final host = uri.host.toLowerCase();
      final gatewayHost = Uri.parse(_baseUrl).host.toLowerCase();
      if (host.isEmpty ||
          (host != gatewayHost && !_allowedUploadHosts.contains(host))) {
        throw StsUploadHostNotAllowedException(host);
      }
    }
    final response = await _performRequest(
      method: 'PUT',
      path: url,
      data: Uint8List.fromList(bytes),
      contentType: contentType,
      sendBearer: !presigned,
      timeout: _uploadTimeout,
      onSendProgress: onSendProgress,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
  }

  Future<StatsOverview> getStatsOverview({CancelToken? cancelToken}) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/stats/overview',
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return StatsOverview.fromJson(_jsonObject(response));
  }

  Future<List<WeaknessItem>> getStatsWeakness({
    required int subjectId,
    int top = 8,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/stats/weakness',
      queryParameters: <String, dynamic>{'subject_id': subjectId, 'top': top},
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return jsonList(_jsonObject(response), 'items')
        .map((value) => WeaknessItem.fromJson(asJsonObject(value)))
        .toList(growable: false);
  }

  Future<List<TrendPoint>> getStatsTrend({
    required String range,
    required int subjectId,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/stats/trend',
      queryParameters: <String, dynamic>{
        'range': range,
        'subject_id': subjectId,
      },
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return jsonList(_jsonObject(response), 'points')
        .map((value) => TrendPoint.fromJson(asJsonObject(value)))
        .toList(growable: false);
  }

  Future<KnowledgeTree> getKnowledgeTree(
    int subjectId, {
    int? curriculumId,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/knowledge/tree',
      queryParameters: <String, dynamic>{
        'subject_id': subjectId,
        'curriculum_id': ?curriculumId,
      },
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return KnowledgeTree.fromJson(_jsonObject(response));
  }

  Future<KnowledgePointDetail> getKnowledgePoint(
    int id, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/knowledge/points/$id',
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return KnowledgePointDetail.fromJson(_jsonObject(response));
  }

  Future<KnowledgeLineage> getKnowledgeLineage(
    int id, {
    String direction = 'both',
    int maxDepth = 6,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/knowledge/points/$id/lineage',
      queryParameters: <String, dynamic>{
        'direction': direction,
        'max_depth': maxDepth,
      },
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return KnowledgeLineage.fromJson(_jsonObject(response));
  }

  Future<KnowledgeDiagnosis> getKnowledgeDiagnosis(
    int id, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/knowledge/points/$id/diagnosis',
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return KnowledgeDiagnosis.fromJson(_jsonObject(response));
  }

  Future<CurriculumOverview> getCurricula({CancelToken? cancelToken}) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/knowledge/curricula',
      retryBudget: 1,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return CurriculumOverview.fromJson(_jsonObject(response));
  }

  Future<List<CurriculumSelection>> setCurriculumSelection({
    required int subjectId,
    required int curriculumId,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'PUT',
      path: '/knowledge/curricula/selection',
      data: <String, dynamic>{
        'subject_id': subjectId,
        'curriculum_id': curriculumId,
      },
      retryBudget: 0,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return CurriculumOverview.selectionsFromJson(_jsonObject(response));
  }

  Future<List<KpMapping>> getKnowledgeMappings(
    int id, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/knowledge/points/$id/mappings',
      retryBudget: 1,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return jsonList(_jsonObject(response), 'mappings')
        .map((value) => KpMapping.fromJson(asJsonObject(value)))
        .toList(growable: false);
  }

  Future<JsonObject> _orgRequest(
    String method,
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: method,
      path: path,
      data: data,
      queryParameters: queryParameters,
      retryBudget: method == 'GET' ? 1 : 0,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    if (response.statusCode == 204 || response.data == null) {
      return <String, dynamic>{};
    }
    return _jsonObject(response);
  }

  List<T> _items<T>(JsonObject json, T Function(JsonObject) parse) {
    return jsonList(
      json,
      'items',
    ).map((value) => parse(asJsonObject(value))).toList(growable: false);
  }

  Future<Org> createOrg(
    String name, {
    String orgType = 'SCHOOL',
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'POST',
      '/orgs',
      data: <String, dynamic>{'name': name, 'org_type': orgType},
      cancelToken: cancelToken,
    );
    return Org.fromJson(json);
  }

  Future<List<Org>> listOrgs({CancelToken? cancelToken}) async {
    final json = await _orgRequest('GET', '/orgs', cancelToken: cancelToken);
    return _items(json, Org.fromJson);
  }

  Future<List<ClassMember>> listOrgMembers(
    String orgId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'GET',
      '/orgs/$orgId/members',
      cancelToken: cancelToken,
    );
    return _items(json, ClassMember.fromJson);
  }

  Future<Invite> createOrgInvite(
    String orgId, {
    int? maxUses,
    int? expiresInHours,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'POST',
      '/orgs/$orgId/invites',
      data: <String, dynamic>{
        'role': OrgRole.teacher,
        'max_uses': ?maxUses,
        'expires_in_hours': ?expiresInHours,
      },
      cancelToken: cancelToken,
    );
    return Invite.fromJson(json);
  }

  Future<List<Invite>> listOrgInvites(
    String orgId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'GET',
      '/orgs/$orgId/invites',
      cancelToken: cancelToken,
    );
    return _items(json, Invite.fromJson);
  }

  Future<SchoolClass> createClass(
    String orgId, {
    required String name,
    int? grade,
    int? subjectId,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'POST',
      '/orgs/$orgId/classes',
      data: <String, dynamic>{
        'name': name,
        'grade': ?grade,
        'subject_id': ?subjectId,
      },
      cancelToken: cancelToken,
    );
    return SchoolClass.fromJson(json);
  }

  Future<List<SchoolClass>> listMyClasses({CancelToken? cancelToken}) async {
    final json = await _orgRequest('GET', '/classes', cancelToken: cancelToken);
    return _items(json, SchoolClass.fromJson);
  }

  Future<SchoolClass> updateClass(
    String classId, {
    String? name,
    int? grade,
    bool? allowMistakeDetail,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'PATCH',
      '/classes/$classId',
      data: <String, dynamic>{
        'name': ?name,
        'grade': ?grade,
        'allow_mistake_detail': ?allowMistakeDetail,
      },
      cancelToken: cancelToken,
    );
    return SchoolClass.fromJson(json);
  }

  Future<SchoolClass> archiveClass(
    String classId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'DELETE',
      '/classes/$classId',
      cancelToken: cancelToken,
    );
    return SchoolClass.fromJson(json);
  }

  Future<List<ClassMember>> listClassMembers(
    String classId, {
    String? role,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'GET',
      '/classes/$classId/members',
      queryParameters: <String, dynamic>{'role': ?role},
      cancelToken: cancelToken,
    );
    return _items(json, ClassMember.fromJson);
  }

  Future<void> removeClassMember(
    String classId,
    String userId, {
    CancelToken? cancelToken,
  }) async {
    await _orgRequest(
      'DELETE',
      '/classes/$classId/members/$userId',
      cancelToken: cancelToken,
    );
  }

  Future<void> leaveClass(String classId, {CancelToken? cancelToken}) async {
    await _orgRequest(
      'POST',
      '/classes/$classId/leave',
      cancelToken: cancelToken,
    );
  }

  Future<ClassMember> setClassConsent(
    String classId, {
    required bool shareMistakeDetail,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'PUT',
      '/classes/$classId/me/consent',
      data: <String, dynamic>{'share_mistake_detail': shareMistakeDetail},
      cancelToken: cancelToken,
    );
    return ClassMember.fromJson(json);
  }

  Future<Invite> createClassInvite(
    String classId, {
    String role = OrgRole.student,
    int? maxUses,
    int? expiresInHours,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'POST',
      '/classes/$classId/invites',
      data: <String, dynamic>{
        'role': role,
        'max_uses': ?maxUses,
        'expires_in_hours': ?expiresInHours,
      },
      cancelToken: cancelToken,
    );
    return Invite.fromJson(json);
  }

  Future<List<Invite>> listClassInvites(
    String classId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'GET',
      '/classes/$classId/invites',
      cancelToken: cancelToken,
    );
    return _items(json, Invite.fromJson);
  }

  Future<Invite> revokeInvite(
    String inviteId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'DELETE',
      '/invites/$inviteId',
      cancelToken: cancelToken,
    );
    return Invite.fromJson(json);
  }

  Future<InvitePreview> previewInvite(
    String code, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'GET',
      '/invites/${Uri.encodeComponent(code)}',
      cancelToken: cancelToken,
    );
    return InvitePreview.fromJson(json);
  }

  Future<JoinResult> joinByInvite(
    String code, {
    required bool consent,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'POST',
      '/invites/join',
      data: <String, dynamic>{'code': code, 'consent': consent},
      cancelToken: cancelToken,
    );
    return JoinResult.fromJson(json);
  }

  Future<ClassStats> getClassStats(
    String classId, {
    int? days,
    int? subjectId,
    int? top,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'GET',
      '/classes/$classId/stats',
      queryParameters: <String, dynamic>{
        'days': ?days,
        'subject_id': ?subjectId,
        'top': ?top,
      },
      cancelToken: cancelToken,
    );
    return ClassStats.fromJson(json);
  }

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
    final json = await _orgRequest(
      'POST',
      '/classes/$classId/assignments',
      data: <String, dynamic>{
        'title': title,
        'kp_id': kpId,
        'per_mistake': ?perMistake,
        'time_limit_s': ?timeLimitS,
        'due_at': ?formatRfc3339(dueAt),
        'student_ids': ?studentIds,
        'reminder_offsets_hours': ?reminderOffsetsHours,
      },
      cancelToken: cancelToken,
    );
    return Assignment.fromJson(json);
  }

  /// PATCH /assignments/{id}. [setDueAt] distinguishes "clear due_at" (true
  /// with a null [dueAt]) from "leave unchanged" (false).
  Future<Assignment> updateAssignment(
    String assignmentId, {
    bool setDueAt = false,
    DateTime? dueAt,
    List<int>? reminderOffsetsHours,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'PATCH',
      '/assignments/$assignmentId',
      data: <String, dynamic>{
        if (setDueAt) 'due_at': formatRfc3339(dueAt),
        'reminder_offsets_hours': ?reminderOffsetsHours,
      },
      cancelToken: cancelToken,
    );
    return Assignment.fromJson(json);
  }

  /// POST /assignments/{id}/nudge; returns the number of students notified.
  Future<int> nudgeAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'POST',
      '/assignments/$assignmentId/nudge',
      cancelToken: cancelToken,
    );
    return jsonInt(json, 'notified');
  }

  /// GET /mistakes with server-side search/filter. [archived] is one of
  /// exclude|only|include; list-valued and date filters follow the contract.
  Future<MistakePage> listMistakes({
    int? subjectId,
    int? kpId,
    List<String> tagIds = const <String>[],
    String? mastery,
    String? query,
    DateTime? createdFrom,
    DateTime? createdTo,
    String archived = 'exclude',
    String? cursor,
    int? limit,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'GET',
      '/mistakes',
      queryParameters: <String, dynamic>{
        'subject_id': ?subjectId,
        'kp_id': ?kpId,
        if (tagIds.isNotEmpty) 'tag_ids': tagIds.join(','),
        'mastery': ?mastery,
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        if (createdFrom != null) 'created_from': formatRfc3339(createdFrom),
        if (createdTo != null) 'created_to': formatRfc3339(createdTo),
        if (archived != 'exclude') 'archived': archived,
        'cursor': ?cursor,
        'limit': ?limit,
      },
      cancelToken: cancelToken,
    );
    return MistakePage(
      items: _items(json, Mistake.fromJson),
      nextCursor: jsonString(json, 'next_cursor'),
    );
  }

  Future<List<Tag>> listTags({CancelToken? cancelToken}) async {
    final json = await _orgRequest('GET', '/tags', cancelToken: cancelToken);
    return _items(json, Tag.fromJson);
  }

  Future<Tag> createTagRemote(
    String name, {
    int? sortOrder,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'POST',
      '/tags',
      data: <String, dynamic>{'name': name, 'sort_order': ?sortOrder},
      cancelToken: cancelToken,
    );
    return Tag.fromJson(json);
  }

  Future<Tag> updateTagRemote(
    String tagId, {
    String? name,
    int? sortOrder,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'PATCH',
      '/tags/${Uri.encodeComponent(tagId)}',
      data: <String, dynamic>{'name': ?name, 'sort_order': ?sortOrder},
      cancelToken: cancelToken,
    );
    return Tag.fromJson(json);
  }

  /// DELETE /tags/{id}; returns `detached_mistakes`.
  Future<int> deleteTagRemote(String tagId, {CancelToken? cancelToken}) async {
    final json = await _orgRequest(
      'DELETE',
      '/tags/${Uri.encodeComponent(tagId)}',
      cancelToken: cancelToken,
    );
    return jsonInt(json, 'detached_mistakes');
  }

  Future<Mistake> attachTag(
    String mistakeId,
    String tagId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'PUT',
      '/mistakes/${Uri.encodeComponent(mistakeId)}/tags/'
          '${Uri.encodeComponent(tagId)}',
      cancelToken: cancelToken,
    );
    return Mistake.fromJson(json);
  }

  Future<Mistake> detachTag(
    String mistakeId,
    String tagId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'DELETE',
      '/mistakes/${Uri.encodeComponent(mistakeId)}/tags/'
          '${Uri.encodeComponent(tagId)}',
      cancelToken: cancelToken,
    );
    return Mistake.fromJson(json);
  }

  /// POST /mistakes/batch. Partial success is a 200 with per-item results;
  /// request-level failures (400/404/413) throw [ApiHttpException].
  Future<BatchOutcome> batchMistakesRemote(
    List<String> ids,
    BatchAction action, {
    String? tagId,
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'POST',
      '/mistakes/batch',
      data: <String, dynamic>{
        'ids': ids,
        'action': action.wire,
        'tag_id': ?tagId,
      },
      cancelToken: cancelToken,
    );
    return BatchOutcome.fromJson(json);
  }

  /// GET /notifications/preferences
  Future<NotificationPreferences> getNotificationPreferences({
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'GET',
      '/notifications/preferences',
      cancelToken: cancelToken,
    );
    return NotificationPreferences.fromJson(json);
  }

  Future<NotificationPreferences> putNotificationPreferences(
    NotificationPreferences preferences, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'PUT',
      '/notifications/preferences',
      data: preferences.toRequestJson(),
      cancelToken: cancelToken,
    );
    return NotificationPreferences.fromJson(json);
  }

  Future<List<Assignment>> listClassAssignments(
    String classId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'GET',
      '/classes/$classId/assignments',
      cancelToken: cancelToken,
    );
    return _items(json, Assignment.fromJson);
  }

  Future<Assignment> getAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'GET',
      '/assignments/$assignmentId',
      cancelToken: cancelToken,
    );
    return Assignment.fromJson(json);
  }

  Future<Assignment> redispatchAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'POST',
      '/assignments/$assignmentId/redispatch',
      cancelToken: cancelToken,
    );
    return Assignment.fromJson(json);
  }

  Future<Assignment> withdrawAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  }) async {
    final json = await _orgRequest(
      'POST',
      '/assignments/$assignmentId/withdraw',
      cancelToken: cancelToken,
    );
    return Assignment.fromJson(json);
  }

  Future<List<Assignment>> listMyAssignments({CancelToken? cancelToken}) async {
    final json = await _orgRequest(
      'GET',
      '/me/assignments',
      cancelToken: cancelToken,
    );
    return _items(json, Assignment.fromJson);
  }

  Future<CreatePracticeSetResponse> createPracticeSet(
    CreatePracticeSetRequest request, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/practice/sets',
      data: request.toJson(),
      retryBudget: 0,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return CreatePracticeSetResponse.fromJson(_jsonObject(response));
  }

  Future<PracticeSetPage> listPracticeSets({
    String status = '',
    String cursor = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/practice/sets',
      queryParameters: <String, dynamic>{
        if (status.isNotEmpty) 'status': status,
        if (cursor.isNotEmpty) 'cursor': cursor,
        'limit': limit,
        'include_bank': true,
      },
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return PracticeSetPage.fromJson(_jsonObject(response));
  }

  Future<PracticeSetDetail> getPracticeSet(
    String id, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/practice/sets/${Uri.encodeComponent(id)}',
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return PracticeSetDetail.fromJson(_jsonObject(response));
  }

  Future<SubmitAnswersResponse> submitPracticeAnswers(
    String setId,
    List<PracticeAnswer> answers, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/practice/sets/${Uri.encodeComponent(setId)}/answers',
      data: <String, dynamic>{
        'answers': answers.map((answer) => answer.toJson()).toList(),
      },
      retryBudget: 1,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return SubmitAnswersResponse.fromJson(_jsonObject(response));
  }

  Future<PracticeSetResult> getPracticeResult(
    String setId, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/practice/sets/${Uri.encodeComponent(setId)}/result',
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return PracticeSetResult.fromJson(_jsonObject(response));
  }

  Future<Mistake> convertPracticeItemToMistake(
    String itemId, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/practice/items/${Uri.encodeComponent(itemId)}/to-mistake',
      retryBudget: 0,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return Mistake.fromJson(_jsonObject(response));
  }

  Future<void> reportPracticeProblem(
    String problemId, {
    String reason = '',
    List<String> categories = const <String>['OTHER'],
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/practice/problems/${Uri.encodeComponent(problemId)}/report',
      data: <String, dynamic>{'reason': reason, 'categories': categories},
      retryBudget: 0,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
  }

  Future<void> registerPushToken(
    String platform,
    String token, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'PUT',
      path: '/notifications/push-token',
      data: <String, dynamic>{
        'device_id': deviceId,
        'platform': platform,
        'token': token,
      },
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
  }

  Future<void> unregisterPushToken(
    String platform, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'DELETE',
      path: '/notifications/push-token',
      queryParameters: <String, dynamic>{
        'device_id': deviceId,
        'platform': platform,
      },
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
  }

  Future<CreateExportResponse> createExport(
    CreateExportRequest request, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/exports',
      data: request.toJson(),
      retryBudget: 0,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return CreateExportResponse.fromJson(_jsonObject(response));
  }

  Future<ExportJobPage> listExports({
    String cursor = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/exports',
      queryParameters: <String, dynamic>{
        if (cursor.isNotEmpty) 'cursor': cursor,
        'limit': limit,
      },
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return ExportJobPage.fromJson(_jsonObject(response));
  }

  Future<ExportJob> getExport(String id, {CancelToken? cancelToken}) async {
    final response = await _performRequest(
      method: 'GET',
      path: '/exports/${Uri.encodeComponent(id)}',
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    return ExportJob.fromJson(_jsonObject(response));
  }

  /// Downloads an export PDF. The bearer token is only sent to the gateway
  /// host; pre-signed object-storage links must not receive it.
  Future<Uint8List> downloadExportFile(
    Uri uri, {
    CancelToken? cancelToken,
  }) async {
    final presigned = uri.queryParameters.keys.any(
      (key) => key.toLowerCase() == 'x-amz-signature',
    );
    final gatewayHost = Uri.parse(_baseUrl).host.toLowerCase();
    final sendBearer = !presigned && uri.host.toLowerCase() == gatewayHost;
    final response = await _performRequest(
      method: 'GET',
      path: uri.toString(),
      authenticated: sendBearer,
      sendBearer: sendBearer,
      responseType: ResponseType.bytes,
      timeout: _uploadTimeout,
      cancelToken: cancelToken,
    );
    _ensureSuccess(response);
    final data = response.data;
    if (data is Uint8List) {
      return data;
    }
    if (data is List<int>) {
      return Uint8List.fromList(data);
    }
    throw const FormatException('Export download returned no binary body.');
  }

  @override
  Future<PushResponse> push(
    String scope,
    List<Mutation> mutations, {
    CancelToken? cancelToken,
  }) async {
    final response = await _performRequest(
      method: 'POST',
      path: '/sync/push',
      data: PushRequest(scope: scope, mutations: mutations).toJson(),
      cancelToken: cancelToken,
    );
    _ensureSuccess(response, scope: scope);
    return PushResponse.fromJson(_jsonObject(response));
  }

  @override
  Future<PullResponse> pull(
    String scope,
    int cursor,
    int limit, {
    CancelToken? cancelToken,
  }) async {
    final isCatalog = scope == SyncScopes.catalog;
    final etag = isCatalog ? await _readCatalogEtag() : null;
    final response = await _performRequest(
      method: 'GET',
      path: '/sync/pull',
      queryParameters: <String, dynamic>{
        'scope': scope,
        if (isCatalog) 'version': cursor else 'cursor': cursor,
        'limit': limit,
      },
      headers: <String, dynamic>{
        if (etag != null && etag.isNotEmpty) 'If-None-Match': etag,
      },
      cancelToken: cancelToken,
    );
    if (isCatalog && response.statusCode == 304) {
      return PullResponse(scope: scope, nextCursor: cursor);
    }
    if (isCatalog &&
        response.statusCode != null &&
        response.statusCode! >= 200 &&
        response.statusCode! < 300) {
      final responseEtag = response.headers.value('etag');
      if (responseEtag != null && responseEtag.isNotEmpty) {
        _catalogEtag = responseEtag;
        _etagLoaded = true;
        await _catalogEtagStore.save(responseEtag);
      }
    }
    _ensureSuccess(response, scope: scope);
    return PullResponse.fromJson(_jsonObject(response));
  }

  @override
  Future<void> clearCatalogEtag() async {
    _catalogEtag = null;
    _etagLoaded = true;
    await _catalogEtagStore.clear();
  }

  Future<String?> _readCatalogEtag() {
    if (_etagLoaded) {
      return Future<String?>.value(_catalogEtag);
    }
    return _etagLoadFuture ??= _loadCatalogEtag();
  }

  Future<String?> _loadCatalogEtag() async {
    try {
      final stored = await _catalogEtagStore.load();
      if (!_etagLoaded) {
        _catalogEtag = stored;
        _etagLoaded = true;
      }
      return _catalogEtag;
    } finally {
      _etagLoadFuture = null;
    }
  }

  @override
  void cancelSync() {
    _syncCancelToken.cancel('Session changed.');
    _syncCancelToken = CancelToken();
  }

  Future<Response<dynamic>> _performRequest({
    required String method,
    required String path,
    bool authenticated = true,
    bool sendBearer = true,
    bool refreshOnUnauthorized = true,
    Object? data,
    String? contentType,
    Map<String, dynamic>? queryParameters,
    Map<String, dynamic>? headers,
    Duration? timeout,
    int? retryBudget,
    ResponseType? responseType,
    void Function(int sent, int total)? onSendProgress,
    CancelToken? cancelToken,
    String? expectedNotebookScope,
  }) async {
    final effectiveCancelToken =
        cancelToken ?? (path.startsWith('/sync/') ? _syncCancelToken : null);
    TokenPair? attemptedTokens;
    Future<Response<dynamic>> sendAttempt() {
      return _executeWithBackoff(
        authenticated: authenticated,
        retryBudget: retryBudget,
        path: path,
        cancelToken: effectiveCancelToken,
        onAttempt: (tokens) => attemptedTokens = tokens,
        send: (tokens) {
          if (expectedNotebookScope != null &&
              (tokens == null ||
                  '$_baseUrl|${notebookAccountFromToken(tokens.accessToken) ?? tokens.user?.id}' !=
                      expectedNotebookScope)) {
            throw StateError('账号已改变；旧草稿不会发送');
          }
          return _send(
            method: method,
            path: path,
            accessToken: sendBearer ? tokens?.accessToken : null,
            data: data,
            contentType: contentType,
            queryParameters: queryParameters,
            headers: headers,
            timeout: timeout,
            responseType: responseType,
            onSendProgress: onSendProgress,
            cancelToken: effectiveCancelToken,
          );
        },
      );
    }

    var response = await sendAttempt();
    if (authenticated && refreshOnUnauthorized && response.statusCode == 401) {
      final refreshed = await _refreshAfterUnauthorized(
        attemptedTokens,
        cancelToken: effectiveCancelToken,
      );
      if (refreshed != null) {
        response = await sendAttempt();
      }
    }
    return response;
  }

  Future<Response<dynamic>> _executeWithBackoff({
    required bool authenticated,
    required Future<Response<dynamic>> Function(TokenPair? tokens) send,
    int? retryBudget,
    String path = '',
    CancelToken? cancelToken,
    void Function(TokenPair? tokens)? onAttempt,
  }) async {
    final retryLimit = retryBudget ?? maxRetries;
    var retryCount = 0;
    var backoff = _baseBackoff;
    while (true) {
      _throwIfRequestCancelled(path, cancelToken);
      final tokens = authenticated ? await currentTokens() : null;
      onAttempt?.call(tokens);
      final response = await send(tokens);
      final status = response.statusCode ?? 0;
      final retryable = status == 429 || (status >= 500 && status <= 599);
      if (!retryable || retryCount >= retryLimit) {
        return response;
      }

      final retryAfter = status == 429 ? _retryAfter(response) : null;
      await _sleepForRetry(
        retryAfter ?? _withJitter(backoff),
        path,
        cancelToken,
      );
      retryCount += 1;
      final nextMilliseconds = math.min(
        backoff.inMilliseconds * 2,
        _maxBackoff.inMilliseconds,
      );
      backoff = Duration(milliseconds: nextMilliseconds);
    }
  }

  Future<void> _sleepForRetry(
    Duration delay,
    String path,
    CancelToken? cancelToken,
  ) async {
    if (cancelToken == null) {
      await _sleeper(delay);
    } else {
      await Future.any<void>([
        _sleeper(delay),
        cancelToken.whenCancel.then<void>((_) {}),
      ]);
    }
    _throwIfRequestCancelled(path, cancelToken);
  }

  void _throwIfRequestCancelled(String path, CancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      throw DioException(
        requestOptions: RequestOptions(path: path),
        type: DioExceptionType.cancel,
        error: 'Request cancelled.',
      );
    }
  }

  Future<Response<dynamic>> _send({
    required String method,
    required String path,
    required String? accessToken,
    Object? data,
    String? contentType,
    Map<String, dynamic>? queryParameters,
    Map<String, dynamic>? headers,
    Duration? timeout,
    ResponseType? responseType,
    void Function(int sent, int total)? onSendProgress,
    CancelToken? cancelToken,
  }) {
    final requestHeaders = <String, dynamic>{
      'X-Protocol-Version': '1',
      'X-Device-Id': deviceId,
      if (accessToken != null && accessToken.isNotEmpty)
        'Authorization': 'Bearer $accessToken',
      ...?headers,
    };
    return _dio.request<dynamic>(
      path,
      data: data,
      queryParameters: queryParameters,
      cancelToken: cancelToken,
      onSendProgress: onSendProgress,
      options: Options(
        method: method,
        headers: requestHeaders,
        responseType: responseType,
        contentType:
            contentType ?? (data == null ? null : Headers.jsonContentType),
        sendTimeout: timeout ?? _requestTimeout,
        receiveTimeout: timeout ?? _requestTimeout,
        validateStatus: (_) => true,
      ),
    );
  }

  Duration? _retryAfter(Response<dynamic> response) {
    final value = response.headers.value('retry-after');
    final seconds = value == null ? null : int.tryParse(value.trim());
    if (seconds == null || seconds < 0) {
      return null;
    }
    return Duration(seconds: seconds);
  }

  Duration _withJitter(Duration base) {
    final factor = 0.8 + _randomDouble() * 0.4;
    return Duration(
      milliseconds: math.max(1, (base.inMilliseconds * factor).round()),
    );
  }

  Future<TokenPair?> _refreshAfterUnauthorized(
    TokenPair? attempted, {
    CancelToken? cancelToken,
  }) async {
    final current = await currentTokens();
    if (current == null || current.refreshToken.isEmpty) {
      return null;
    }
    if (attempted != null && current.refreshToken != attempted.refreshToken) {
      return current;
    }
    return _refreshSingleFlight(
      current.refreshToken,
      onlyIfCurrent: true,
      cancelToken: cancelToken,
    );
  }

  Future<TokenPair?> _refreshSingleFlight(
    String refreshToken, {
    bool onlyIfCurrent = false,
    CancelToken? cancelToken,
  }) {
    final existing = _refreshFuture;
    if (existing != null) {
      return existing;
    }
    final future = _performRefresh(
      refreshToken,
      onlyIfCurrent: onlyIfCurrent,
      cancelToken: cancelToken,
    );
    _refreshFuture = future;
    future.then<void>(
      (_) => _clearRefreshFuture(future),
      onError: (Object _, StackTrace __) => _clearRefreshFuture(future),
    );
    return future;
  }

  void _clearRefreshFuture(Future<TokenPair?> future) {
    if (identical(_refreshFuture, future)) {
      _refreshFuture = null;
    }
  }

  Future<TokenPair?> _performRefresh(
    String refreshToken, {
    required bool onlyIfCurrent,
    CancelToken? cancelToken,
  }) async {
    if (onlyIfCurrent) {
      final current = await currentTokens();
      if (current == null) {
        return null;
      }
      if (current.refreshToken != refreshToken) {
        return current;
      }
    }
    final response = await _executeWithBackoff(
      authenticated: false,
      path: '/auth/refresh',
      cancelToken: cancelToken,
      send: (_) => _send(
        method: 'POST',
        path: '/auth/refresh',
        accessToken: null,
        data: <String, dynamic>{'refresh_token': refreshToken},
        cancelToken: cancelToken,
      ),
    );
    if (response.statusCode == 401 || response.statusCode == 403) {
      await _invalidateSession();
    }
    _ensureSuccess(response);
    return _saveTokens(TokenPair.fromJson(_jsonObject(response)));
  }

  Future<void> _invalidateSession() async {
    await _clearTokens();
    await _onSessionInvalidated?.call();
  }

  JsonObject _jsonObject(Response<dynamic> response) {
    final data = response.data;
    if (data is String) {
      return asJsonObject(jsonDecode(data));
    }
    return asJsonObject(data);
  }

  JsonObject _tryJsonObject(Response<dynamic> response) {
    try {
      return _jsonObject(response);
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  void _ensureSuccess(Response<dynamic> response, {String? scope}) {
    final status = response.statusCode ?? 0;
    if (status >= 200 && status < 300) {
      return;
    }
    final error = _tryJsonObject(response);
    if (status == 410 && scope != null) {
      throw CursorExpiredException(scope, jsonInt(error, 'min_available_seq'));
    }
    throw ApiHttpException(
      status,
      jsonString(error, 'code'),
      jsonString(error, 'message', 'Request failed'),
      requestId: jsonString(error, 'request_id'),
      retryAfterS: _retryAfterSeconds(response, error),
    );
  }

  int? _retryAfterSeconds(Response<dynamic> response, JsonObject error) {
    final body = tryJsonInt(error['retry_after_s']);
    if (body != null && body >= 0) {
      return body;
    }
    return _retryAfter(response)?.inSeconds;
  }
}
