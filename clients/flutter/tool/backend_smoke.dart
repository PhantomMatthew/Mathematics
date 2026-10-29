import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/core/models/review.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/core/review/review_engine.dart';
import 'package:math_mistakes/core/sync/sync_engine.dart';
import 'package:math_mistakes/data/api/api_client.dart';
import 'package:math_mistakes/data/api/catalog_etag_store_base.dart';
import 'package:math_mistakes/data/auth/token_store_base.dart';
import 'package:math_mistakes/data/db/app_database.dart';
import 'package:math_mistakes/data/db/drift_local_store.dart';
import 'package:math_mistakes/data/db/local_store.dart';
import 'package:uuid/uuid.dart';

const _baseUrl = 'http://localhost:9080';
const _confirmedStem = 'Flutter 冒烟确认：3y-1=8，求 y';
final _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGIG'
  'AQAABQABDQotKAAAAABJRU5ErkJggg==',
);

Future<void> main() async {
  final dio = Dio();
  Directory? temporaryDirectory;
  DriftLocalStore? store;
  try {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'flutter-backend-smoke-',
    );
    final database = AppDatabase(
      NativeDatabase.createInBackground(
        File('${temporaryDirectory.path}/backend_smoke.db'),
      ),
    );
    store = DriftLocalStore(database);
    final tokenStore = MemoryTokenStore();
    final catalogEtagStore = MemoryCatalogEtagStore();
    final api = ApiClient(
      baseUrl: _baseUrl,
      deviceId: const Uuid().v4(),
      tokenStore: tokenStore,
      catalogEtagStore: catalogEtagStore,
      dio: dio,
      maxRetries: 2,
      allowedUploadHosts: const {'localhost', '127.0.0.1'},
    );
    final smoke = _BackendSmoke(
      api: api,
      store: store,
      database: database,
      tokenStore: tokenStore,
      catalogEtagStore: catalogEtagStore,
    );
    await smoke.run();
  } catch (error, stackTrace) {
    stderr.writeln('BACKEND_SMOKE_FAILED: $error');
    stderr.writeln(stackTrace);
    exitCode = 1;
  } finally {
    dio.close(force: true);
    await store?.close();
    if (temporaryDirectory != null) {
      await temporaryDirectory.delete(recursive: true);
    }
  }
}

class _BackendSmoke {
  _BackendSmoke({
    required this.api,
    required this.store,
    required this.database,
    required this.tokenStore,
    required this.catalogEtagStore,
  }) : sync = SyncEngine(api: api, store: store);

  final ApiClient api;
  final DriftLocalStore store;
  final AppDatabase database;
  final MemoryTokenStore tokenStore;
  final MemoryCatalogEtagStore catalogEtagStore;
  final SyncEngine sync;
  final Uuid _uuid = const Uuid();
  final String _phone = _newPhone();

  late int _subjectId;
  late int _knowledgePointId;
  late String _textMistakeId;
  late String _imageMistakeId;
  late ReviewPlan _plan;

  Future<void> run() async {
    stdout.writeln('Backend: $_baseUrl');
    stdout.writeln('Storage: temporary SQLite; tokens/ETag/device ID: memory');
    await _step(1, 'SMS code from dev Postgres and login', _login);
    await _step(2, 'Catalog pull into Drift', _pullCatalog);
    await _step(
      3,
      'Local mistake create, push, pull, server read',
      _textMistake,
    );
    await _step(4, 'STS upload, image mistake, OCR, plan pull', _imageMistake);
    await _step(5, 'Local review log, push, local plan progression', _review);
    await _step(
      6,
      'Practice generate, answer, result and sync pull',
      _practice,
    );
    await _step(7, 'Knowledge tree, detail, lineage and diagnosis', _knowledge);
    await _step(8, 'Logout and local cleanup', _logout);
    stdout.writeln('BACKEND_SMOKE_ALL_GREEN');
  }

  Future<void> _step(
    int number,
    String description,
    Future<void> Function() action,
  ) async {
    stdout.writeln('\n[$number/8] $description');
    await action();
    stdout.writeln('[$number/8] OK');
  }

  Future<void> _login() async {
    await api.requestSmsCode(_phone);
    final code = await _poll<String>(
      'latest unconsumed SMS code',
      _readLatestSmsCode,
      timeout: const Duration(seconds: 20),
      interval: const Duration(milliseconds: 500),
    );
    final tokens = await api.login(_phone, code);
    _check(
      tokens.accessToken.isNotEmpty,
      'Login returned an empty access token.',
    );
    _check(
      tokens.refreshToken.isNotEmpty,
      'Login returned an empty refresh token.',
    );
    final persisted = await tokenStore.load();
    _check(persisted != null, 'MemoryTokenStore did not persist login tokens.');
    _check(
      persisted!.accessToken == tokens.accessToken,
      'Persisted access token differs from login token.',
    );
    stdout.writeln(
      'Logged in as ${tokens.user?.id ?? 'unknown user'} ($_phone).',
    );
  }

  Future<String?> _readLatestSmsCode() async {
    final result = await Process.run('docker', [
      'exec',
      'mistake-pg',
      'psql',
      '-U',
      'postgres',
      '-d',
      'mistakes_dev',
      '-tAc',
      "SELECT code FROM sms_codes WHERE phone='$_phone' "
          'AND consumed_at IS NULL AND expires_at > now() '
          'ORDER BY id DESC LIMIT 1',
    ]);
    if (result.exitCode != 0) {
      throw StateError('docker exec psql failed: ${result.stderr}');
    }
    final code = result.stdout.toString().trim();
    return code.isEmpty ? null : code;
  }

  Future<void> _pullCatalog() async {
    await sync.syncScope(SyncScopes.catalog);
    final subjects = await store.fetchSubjects();
    final knowledgePoints = await store.fetchKnowledgePoints();
    final knowledgeEdges = await store.fetchKnowledgeEdges();
    _check(subjects.isNotEmpty, 'No subjects were stored locally.');
    _check(
      knowledgePoints.isNotEmpty,
      'No knowledge points were stored locally.',
    );
    final subject = subjects.first;
    final subjectPoints = knowledgePoints
        .where((point) => point.subjectId == subject.id)
        .toList(growable: false);
    _check(
      subjectPoints.isNotEmpty,
      'Subject ${subject.id} has no local knowledge points.',
    );
    _subjectId = subject.id;
    _knowledgePointId = subjectPoints.first.id;
    _check(
      await store.cursor(SyncScopes.catalog) > 0,
      'Catalog cursor is zero.',
    );
    final etag = await catalogEtagStore.load();
    _check(etag != null && etag.isNotEmpty, 'Catalog ETag was not persisted.');

    await sync.pullLoop(SyncScopes.catalog);
    _check(
      (await store.fetchSubjects()).length == subjects.length,
      'Catalog ETag re-pull changed the subject count unexpectedly.',
    );
    stdout.writeln(
      'Stored ${subjects.length} subjects, ${knowledgePoints.length} knowledge '
      'points, ${knowledgeEdges.length} edges; ETag re-pull succeeded.',
    );
  }

  Future<void> _textMistake() async {
    final mistakeId = _uuid.v4();
    _textMistakeId = mistakeId;
    final mistake = Mistake(
      id: mistakeId,
      subjectId: _subjectId,
      content: const MistakeContent(stemText: 'Flutter 冒烟：2x+3=7，求 x'),
      source: 'flutter-backend-smoke',
      difficulty: 2,
      kpIds: [_knowledgePointId],
    );
    await store.applyLocalMutation(
      SyncScopes.userData,
      _mutationFor(mistake.id, 'mistake', mistake.toJson()),
    );
    _check(
      (await store.pendingMutations(SyncScopes.userData)).length == 1,
      'Text mistake was not queued locally.',
    );

    await sync.syncScope(SyncScopes.userData);
    await _assertMutationQueueHealthy(SyncScopes.userData);
    final local = await store.getEntity(
      SyncScopes.userData,
      'mistake',
      mistakeId,
    );
    _check(local != null, 'Text mistake is missing from Drift after sync.');
    _check(
      local!.syncStatus == LocalSyncStatus.synced,
      'Text mistake is not SYNCED: ${local.syncStatus}.',
    );
    final server = await api.getMistake(mistakeId);
    _check(server.id == mistakeId, 'Server returned the wrong text mistake.');
    _check(
      server.content.stemText == mistake.content.stemText,
      'Server text mistake content differs from local content.',
    );
    stdout.writeln('Text mistake $mistakeId is SYNCED and visible via REST.');
  }

  Future<void> _imageMistake() async {
    final sts = await api.requestSts(purpose: 'mistake_image', fileExt: 'png');
    _check(sts.objectKey.isNotEmpty, 'STS response has no object key.');
    _check(sts.credential.url.isNotEmpty, 'STS response has no upload URL.');
    await api.uploadToSts(sts.credential.url, _onePixelPng, 'image/png');
    stdout.writeln('Uploaded 1x1 PNG as ${sts.objectKey}.');

    _imageMistakeId = _uuid.v4();
    final imageMistake = Mistake(
      id: _imageMistakeId,
      subjectId: _subjectId,
      content: MistakeContent(images: [sts.objectKey]),
      source: 'capture',
      difficulty: 3,
    );
    await store.applyLocalMutation(
      SyncScopes.userData,
      _mutationFor(imageMistake.id, 'mistake', imageMistake.toJson()),
    );
    await sync.syncScope(SyncScopes.userData);
    await _assertMutationQueueHealthy(SyncScopes.userData);
    final pushed = await api.getMistake(_imageMistakeId);
    _check(
      pushed.content.images.contains(sts.objectKey),
      'Server image mistake does not reference the uploaded object.',
    );

    final recognized = await _poll<Mistake>(
      'OCR DONE for $_imageMistakeId',
      () async {
        final current = await api.getMistake(_imageMistakeId);
        if (current.ocrStatus == 'FAILED') {
          throw StateError('OCR failed for $_imageMistakeId.');
        }
        return current.ocrStatus == 'DONE' ? current : null;
      },
      timeout: const Duration(seconds: 60),
    );
    stdout.writeln('OCR reached DONE.');

    final confirmed = await api.confirmOcr(
      _imageMistakeId,
      recognized.content.copyWith(stemText: _confirmedStem),
      kpIds: [_knowledgePointId],
    );
    _check(
      confirmed.content.stemText == _confirmedStem,
      'confirm-ocr did not persist confirmed content.',
    );
    await sync.pullLoop(SyncScopes.userData);

    _plan = await _poll<ReviewPlan>(
      'review plan for $_imageMistakeId',
      () async {
        await sync.syncScope(SyncScopes.reviewData);
        return _findPlan(_imageMistakeId);
      },
      timeout: const Duration(seconds: 60),
    );
    _check(
      _plan.mistakeId == _imageMistakeId,
      'Downloaded plan references the wrong mistake.',
    );
    _check(_plan.reviewCount == 0, 'New review plan is already reviewed.');
    stdout.writeln('confirm-ocr succeeded; downloaded plan ${_plan.id}.');
  }

  Future<void> _review() async {
    final before = _plan;
    final reviewedAt = DateTime.now().toUtc();
    final beforeState = ReviewState.fromJson(before.toJson());
    final expected = ReviewEngine.schedule(beforeState, Grade.remembered);
    final expectedNextReviewAt = ReviewEngine.nextReviewAt(
      expected,
      reviewedAt,
    );
    final reviewLog = ReviewLog(
      id: _uuid.v4(),
      planId: before.id,
      mistakeId: _imageMistakeId,
      grade: Grade.remembered,
      durationMs: 1500,
      reviewedAt: reviewedAt,
    );
    await store.applyLocalMutation(
      SyncScopes.reviewData,
      _mutationFor(
        reviewLog.id,
        'review_log',
        reviewLog.toJson(),
        clientUpdatedAt: reviewedAt,
      ),
    );
    _check(
      (await store.pendingMutations(SyncScopes.reviewData)).length == 1,
      'Review log was not queued locally.',
    );

    await sync.syncScope(SyncScopes.reviewData);
    await _assertMutationQueueHealthy(SyncScopes.reviewData);
    _check(
      (await database.select(database.mutations).get()).isEmpty,
      'Mutation table is not empty after review log push.',
    );
    final localLog = await store.getEntity(
      SyncScopes.reviewData,
      'review_log',
      reviewLog.id,
    );
    _check(localLog != null, 'Review log is missing after review_data pull.');
    _check(
      localLog!.syncStatus == LocalSyncStatus.synced,
      'Review log is not SYNCED.',
    );

    final after = await _findPlan(_imageMistakeId);
    _check(after != null, 'Review plan disappeared after review push.');
    _check(
      after!.reviewCount == expected.reviewCount,
      'Local plan review_count=${after.reviewCount}, '
      'expected ${expected.reviewCount}.',
    );
    _check(
      after.intervalDays == expected.intervalDays,
      'Local plan interval=${after.intervalDays}, '
      'expected ${expected.intervalDays}.',
    );
    _check(
      after.consecutiveRemembered == expected.consecutiveRemembered,
      'Local plan consecutive_remembered did not advance.',
    );
    _check(
      after.mastery == expected.mastery,
      'Local plan mastery did not advance.',
    );
    final nextReviewAt = after.nextReviewAt;
    _check(nextReviewAt != null, 'Advanced plan has no next_review_at.');
    final scheduleDeltaMicros = nextReviewAt!
        .difference(expectedNextReviewAt)
        .inMicroseconds
        .abs();
    _check(
      scheduleDeltaMicros <= 1000000,
      'Local plan next_review_at differs from ReviewEngine by more than 1s.',
    );
    _plan = after;
    stdout.writeln(
      'Review log ${reviewLog.id} pushed; plan ${after.id} advanced to '
      'review_count=${after.reviewCount}, interval=${after.intervalDays}d.',
    );
  }

  Future<void> _practice() async {
    final created = await api.createPracticeSet(
      CreatePracticeSetRequest(
        source: PracticeSource.manual,
        mistakeIds: [_textMistakeId],
        perMistake: 1,
      ),
    );
    _check(created.setId.isNotEmpty, 'Practice create returned no set id.');
    final detail = await _poll<PracticeSetDetail>(
      'practice READY for ${created.setId}',
      () async {
        final current = await api.getPracticeSet(created.setId);
        if (current.set.status == PracticeSetStatus.failed) {
          throw StateError('Practice generation failed.');
        }
        return current.set.status == PracticeSetStatus.ready ||
                current.set.status == PracticeSetStatus.inProgress
            ? current
            : null;
      },
      timeout: const Duration(seconds: 90),
      interval: const Duration(milliseconds: 2500),
    );
    _check(detail.items.isNotEmpty, 'Practice set has no items.');
    final answers = <PracticeAnswer>[
      for (final item in detail.items)
        PracticeAnswer(
          itemId: item.itemId,
          userAnswer: item.problem.options.isEmpty
              ? 'Flutter 冒烟主观作答'
              : item.problem.options.first.key,
          durationMs: 100,
          attemptId: _uuid.v4(),
        ),
    ];
    final submission = await api.submitPracticeAnswers(created.setId, answers);
    stdout.writeln(
      'Practice submitted: graded_auto=${submission.gradedAuto}, '
      'pending_llm=${submission.pendingLlm}.',
    );

    final result = await _poll<PracticeSetResult>(
      'practice FINISHED for ${created.setId}',
      () async {
        final current = await api.getPracticeResult(created.setId);
        final allGraded = current.items.every((item) => item.isCorrect != null);
        return current.set.status == PracticeSetStatus.finished && allGraded
            ? current
            : null;
      },
      timeout: const Duration(seconds: 90),
    );
    _check(result.items.isNotEmpty, 'Practice result has no items.');
    await sync.syncScope(SyncScopes.practiceData);
    await _assertMutationQueueHealthy(SyncScopes.practiceData);

    final cachedSets = await store.fetchPracticeSets();
    _check(
      cachedSets.any((set) => set.id == created.setId),
      'practice_set was not pulled into Drift.',
    );
    final cachedItems = await store.fetchPracticeItems(created.setId);
    _check(cachedItems.isNotEmpty, 'practice_item was not pulled into Drift.');
    final cachedProblems = await store.generatedProblemsByIds(
      cachedItems.map((item) => item.problemId),
    );
    _check(
      cachedProblems.isNotEmpty &&
          cachedProblems.every((problem) => problem.id.isNotEmpty),
      'generated_problem was not pulled with decoded content.',
    );
    final cachedAttempts = await store.fetchPracticeAttempts();
    _check(
      cachedAttempts.isNotEmpty,
      'practice_attempt was not pulled into Drift.',
    );
    stdout.writeln(
      'Practice result ${result.set.score}; pulled set/items/problems/attempts '
      'into Drift (${cachedAttempts.length} attempts).',
    );
  }

  Future<void> _knowledge() async {
    final tree = await api.getKnowledgeTree(_subjectId);
    _check(tree.subjectId == _subjectId, 'Knowledge tree subject mismatch.');
    _check(tree.nodes.isNotEmpty, 'Knowledge tree returned no nodes.');
    final detail = await api.getKnowledgePoint(_knowledgePointId);
    _check(detail.kp.id == _knowledgePointId, 'Knowledge detail id mismatch.');
    _check(
      detail.myStats.mistakeCount >= 0 && detail.myStats.unmasteredCount >= 0,
      'Knowledge my_stats is not the expected overlay shape.',
    );
    final lineage = await api.getKnowledgeLineage(_knowledgePointId);
    _check(
      lineage.rootId == _knowledgePointId,
      'Knowledge lineage root mismatch.',
    );
    final diagnosis = await api.getKnowledgeDiagnosis(_knowledgePointId);
    _check(
      diagnosis.kpId == _knowledgePointId,
      'Knowledge diagnosis id mismatch.',
    );
    stdout.writeln(
      'Knowledge tree ${tree.nodes.length} roots; detail stats '
      '${detail.myStats.mistakeCount}/${detail.myStats.unmasteredCount}; '
      'lineage ${lineage.prereqChain.length}/${lineage.successors.length}; '
      'weak prereqs ${diagnosis.weakPrereqs.length}.',
    );
  }

  Future<void> _logout() async {
    final deviceIdBefore = api.deviceId;
    _check(await tokenStore.load() != null, 'No token exists before logout.');
    _check(
      await catalogEtagStore.load() != null,
      'No catalog ETag exists before logout.',
    );

    await api.logout();
    await store.resetAll();

    _check(await tokenStore.load() == null, 'TokenStore was not cleared.');
    _check(
      await api.currentTokens() == null,
      'ApiClient retained cached tokens.',
    );
    _check(
      await catalogEtagStore.load() == null,
      'Catalog ETag was not cleared.',
    );
    _check(
      (await database.select(database.localEntities).get()).isEmpty,
      'Local entities remain after logout.',
    );
    _check(
      (await database.select(database.mutations).get()).isEmpty,
      'Mutations remain after logout.',
    );
    _check(
      (await database.select(database.localSnapshots).get()).isEmpty,
      'Local snapshots remain after logout.',
    );
    _check(
      (await database.select(database.syncStates).get()).isEmpty,
      'Sync cursors remain after logout.',
    );
    for (final scope in SyncScopes.all) {
      _check(
        await store.cursor(scope) == 0,
        '$scope cursor did not reset to zero.',
      );
    }
    _check(api.deviceId == deviceIdBefore, 'ApiClient device ID changed.');
    stdout.writeln(
      'Tokens, all scopes, snapshots, cursors and ETag cleared; device ID kept.',
    );
  }

  Mutation _mutationFor(
    String entityId,
    String entityType,
    Map<String, dynamic> payload, {
    DateTime? clientUpdatedAt,
  }) {
    return Mutation(
      mutationId: _uuid.v4(),
      entityType: entityType,
      entityId: entityId,
      op: SyncOps.create,
      clientUpdatedAt: clientUpdatedAt ?? DateTime.now(),
      payload: payload,
    );
  }

  Future<ReviewPlan?> _findPlan(String mistakeId) async {
    final plans = await store.fetchDueReviewPlans(
      now: DateTime.now().add(const Duration(days: 365)),
      limit: 500,
    );
    for (final plan in plans) {
      if (plan.mistakeId == mistakeId) {
        return plan;
      }
    }
    return null;
  }

  Future<void> _assertMutationQueueHealthy(String scope) async {
    _check(
      (await store.pendingMutations(scope)).isEmpty,
      '$scope still has pending mutations.',
    );
    final dead = await store.deadMutationCounts();
    _check(
      !dead.containsKey(scope),
      '$scope has ${dead[scope]} failed mutations.',
    );
  }
}

Future<T> _poll<T>(
  String description,
  Future<T?> Function() action, {
  required Duration timeout,
  Duration interval = const Duration(seconds: 1),
}) async {
  final stopwatch = Stopwatch()..start();
  while (true) {
    final value = await action();
    if (value != null) {
      return value;
    }
    if (stopwatch.elapsed >= timeout) {
      throw TimeoutException('Timed out waiting for $description.', timeout);
    }
    await Future<void>.delayed(interval);
  }
}

String _newPhone() {
  final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
  return '138${timestamp.substring(timestamp.length - 8)}';
}

void _check(bool condition, String message) {
  if (!condition) {
    throw StateError(message);
  }
}
