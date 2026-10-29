import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:math_mistakes/core/models/captured_image.dart';
import 'package:math_mistakes/core/upload/pending_upload.dart';
import 'package:math_mistakes/core/upload/pending_upload_file_store.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/db/local_store.dart';
import 'package:math_mistakes/shared/error_message.dart';

/// Not worth retrying automatically; the item moves to the failed state.
class UploadPermanentFailure implements Exception {
  const UploadPermanentFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

class UploadBackoff {
  const UploadBackoff({
    this.base = const Duration(seconds: 5),
    this.max = const Duration(minutes: 5),
    this.maxAttempts = 6,
  });

  final Duration base;
  final Duration max;

  /// After this many consecutive transient failures the item is marked failed
  /// and waits for a manual retry.
  final int maxAttempts;

  /// Delay before the attempt following the [attempts]-th failure (1-based).
  Duration delayFor(int attempts) {
    final factor = math.pow(2, math.max(0, attempts - 1)).toInt();
    final micros = base.inMicroseconds * factor;
    return micros >= max.inMicroseconds ? max : Duration(microseconds: micros);
  }
}

typedef StsRequester =
    Future<StsResponse> Function({
      required String purpose,
      required String fileExt,
      CancelToken? cancelToken,
    });

typedef StsUploader =
    Future<void> Function(
      String url,
      List<int> bytes,
      String contentType, {
      CancelToken? cancelToken,
    });

/// Durable image upload queue.
///
/// Steps per item are idempotent and persisted: (1) obtain STS credential,
/// (2) PUT the object, (3) create the mistake with the item id. A crash or
/// network failure resumes from the last persisted step, and step 3 is skipped
/// when the mistake already exists, so no duplicates are produced.
class UploadQueue {
  UploadQueue({
    required LocalStore store,
    required PendingUploadFileStore files,
    required StsRequester requestSts,
    required StsUploader uploadToSts,
    required Future<bool> Function(String id) mistakeExists,
    required Future<void> Function(PendingUpload upload) createMistake,
    required String Function() idGenerator,
    DateTime Function()? clock,
    UploadBackoff backoff = const UploadBackoff(),
    void Function()? onChanged,
    this.credentialSkew = const Duration(seconds: 30),
  }) : _store = store,
       _files = files,
       _requestSts = requestSts,
       _uploadToSts = uploadToSts,
       _mistakeExists = mistakeExists,
       _createMistake = createMistake,
       _idGenerator = idGenerator,
       _clock = clock ?? DateTime.now,
       _backoff = backoff,
       _onChanged = onChanged;

  final LocalStore _store;
  final PendingUploadFileStore _files;
  final StsRequester _requestSts;
  final StsUploader _uploadToSts;
  final Future<bool> Function(String id) _mistakeExists;
  final Future<void> Function(PendingUpload upload) _createMistake;
  final String Function() _idGenerator;
  final DateTime Function() _clock;
  final UploadBackoff _backoff;
  final void Function()? _onChanged;
  final Duration credentialSkew;

  final Map<String, CancelToken> _tokens = {};
  final Set<String> _cancelled = {};
  Future<void>? _running;
  bool _rerunRequested = false;
  bool _rerunForce = false;
  bool _wiping = false;

  /// Copies [image] into durable storage and queues it. Returns the new item;
  /// its id is the id of the mistake that will be created.
  Future<PendingUpload> enqueue(
    CapturedImage image, {
    required int subjectId,
    required int difficulty,
  }) async {
    final id = _idGenerator();
    final path = await _files.save(id, image.fileExtension, image.bytes);
    final now = _clock().toUtc();
    final upload = PendingUpload(
      id: id,
      subjectId: subjectId,
      difficulty: difficulty,
      filePath: path,
      fileName: image.fileName,
      fileExtension: image.fileExtension,
      mimeType: image.mimeType,
      width: image.width,
      height: image.height,
      byteLength: image.bytes.length,
      createdAt: now,
      updatedAt: now,
    );
    try {
      await _store.savePendingUpload(upload);
    } catch (_) {
      await _files.delete(path);
      rethrow;
    }
    _onChanged?.call();
    return upload;
  }

  Future<List<PendingUpload>> list() => _store.fetchPendingUploads();

  Future<PendingUpload?> get(String id) => _store.getPendingUpload(id);

  /// Removes the item and its local file. An in-flight attempt is aborted.
  Future<void> cancel(String id) async {
    final item = await _store.getPendingUpload(id);
    if (_tokens.containsKey(id)) {
      _cancelled.add(id);
      _tokens[id]?.cancel('用户取消上传');
    }
    await _store.deletePendingUpload(id);
    if (item != null) {
      await _files.delete(item.filePath);
    }
    _onChanged?.call();
  }

  /// Resets a failed (or backing-off) item so the next run attempts it now.
  Future<void> retry(String id) async {
    final item = await _store.getPendingUpload(id);
    if (item == null || item.state == PendingUploadState.uploading) {
      return;
    }
    await _store.savePendingUpload(
      item.copyWith(
        state: PendingUploadState.queued,
        attempts: 0,
        clearNextAttemptAt: true,
        updatedAt: _clock().toUtc(),
      ),
    );
    _onChanged?.call();
  }

  /// When the next automatic attempt is due; null if nothing is waiting.
  Future<DateTime?> nextAttemptAt() async {
    DateTime? next;
    for (final item in await _store.fetchPendingUploads()) {
      if (item.state == PendingUploadState.failed) {
        continue;
      }
      final due = item.nextAttemptAt ?? _clock().toUtc();
      if (next == null || due.isBefore(next)) {
        next = due;
      }
    }
    return next;
  }

  /// Attempts all due items; concurrent calls coalesce into one extra pass.
  /// [ignoreBackoff] also retries items still waiting out their backoff (used
  /// when connectivity returns or the app returns to the foreground).
  Future<void> processDue({bool ignoreBackoff = false}) {
    final running = _running;
    if (running != null) {
      _rerunRequested = true;
      _rerunForce = _rerunForce || ignoreBackoff;
      return running;
    }
    final run = _runLoop(ignoreBackoff).whenComplete(() => _running = null);
    _running = run;
    return run;
  }

  Future<void> _runLoop(bool ignoreBackoff) async {
    var force = ignoreBackoff;
    while (true) {
      _rerunRequested = false;
      _rerunForce = false;
      await _runOnce(force);
      if (!_rerunRequested) {
        return;
      }
      force = _rerunForce;
    }
  }

  Future<void> _runOnce(bool ignoreBackoff) async {
    final now = _clock().toUtc();
    for (final item in await _store.fetchPendingUploads()) {
      if (_wiping || _cancelled.contains(item.id)) {
        continue;
      }
      if (item.state == PendingUploadState.failed) {
        continue;
      }
      final due = item.nextAttemptAt;
      if (!ignoreBackoff && due != null && due.isAfter(now)) {
        continue;
      }
      final outcome = await _process(item);
      if (outcome == _Outcome.offline) {
        break;
      }
    }
  }

  Future<_Outcome> _process(PendingUpload initial) async {
    final token = CancelToken();
    _tokens[initial.id] = token;
    var item = initial;
    try {
      if (await _store.getPendingUpload(item.id) == null) {
        return _Outcome.cancelled;
      }
      item = await _persist(
        item.copyWith(
          state: PendingUploadState.uploading,
          clearNextAttemptAt: true,
          updatedAt: _clock().toUtc(),
        ),
      );
      if (await _mistakeExists(item.id)) {
        await _complete(item);
        return _Outcome.done;
      }
      final bytes = await _files.read(item.filePath);
      if (bytes == null) {
        throw const UploadPermanentFailure('本地图片文件已丢失，请删除后重新录入');
      }
      var credentialRefreshed = false;
      while (!item.objectUploaded) {
        if (!item.hasCredential ||
            item.credentialExpired(_clock().toUtc(), skew: credentialSkew)) {
          item = await _persist(await _refreshCredential(item, token));
          credentialRefreshed = true;
        }
        try {
          await _uploadToSts(
            item.uploadUrl,
            bytes,
            item.mimeType,
            cancelToken: token,
          );
          item = await _persist(item.copyWith(objectUploaded: true));
        } catch (error) {
          if (!_credentialRejected(error) || credentialRefreshed) {
            rethrow;
          }
          // Expired or revoked credential: drop it and fetch a fresh one.
          item = await _persist(
            item.copyWith(
              objectKey: '',
              uploadUrl: '',
              clearUploadExpiresAt: true,
            ),
          );
        }
      }
      _throwIfCancelled(item.id);
      await _createMistake(item);
      await _complete(item);
      return _Outcome.done;
    } catch (error) {
      if (_cancelled.contains(item.id)) {
        return _Outcome.cancelled;
      }
      return _recordFailure(item, error);
    } finally {
      _tokens.remove(initial.id);
      _cancelled.remove(initial.id);
    }
  }

  Future<PendingUpload> _refreshCredential(
    PendingUpload item,
    CancelToken token,
  ) async {
    final sts = await _requestSts(
      purpose: 'mistake_image',
      fileExt: item.fileExtension,
      cancelToken: token,
    );
    if (sts.objectKey.isEmpty || sts.credential.url.isEmpty) {
      throw StateError('上传凭证不完整');
    }
    return item.copyWith(
      objectKey: sts.objectKey,
      uploadUrl: sts.credential.url,
      uploadExpiresAt: sts.expiresAt,
      clearUploadExpiresAt: sts.expiresAt == null,
      objectUploaded: false,
    );
  }

  Future<_Outcome> _recordFailure(PendingUpload item, Object error) async {
    final permanent = _isPermanent(error);
    final attempts = item.attempts + 1;
    final exhausted = attempts >= _backoff.maxAttempts;
    final failed = permanent || exhausted;
    final now = _clock().toUtc();
    final current = await _store.getPendingUpload(item.id);
    if (current != null) {
      await _store.savePendingUpload(
        item.copyWith(
          state: failed ? PendingUploadState.failed : PendingUploadState.queued,
          attempts: attempts,
          nextAttemptAt: failed ? null : now.add(_backoff.delayFor(attempts)),
          clearNextAttemptAt: failed,
          lastError: error is UploadPermanentFailure
              ? error.message
              : friendlyErrorMessage(error),
          updatedAt: now,
        ),
      );
      _onChanged?.call();
    }
    if (!permanent && _isConnectivityError(error)) {
      return _Outcome.offline;
    }
    return _Outcome.failed;
  }

  Future<void> _complete(PendingUpload item) async {
    await _store.deletePendingUpload(item.id);
    await _files.delete(item.filePath);
    _onChanged?.call();
  }

  Future<PendingUpload> _persist(PendingUpload item) async {
    _throwIfCancelled(item.id);
    await _store.savePendingUpload(item);
    _onChanged?.call();
    return item;
  }

  void _throwIfCancelled(String id) {
    if (_cancelled.contains(id)) {
      throw const UploadPermanentFailure('上传已取消');
    }
  }

  /// Removes every queued item and file (logout) and aborts running work.
  Future<void> wipe() async {
    _wiping = true;
    try {
      await _wipe();
    } finally {
      _wiping = false;
    }
  }

  Future<void> _wipe() async {
    for (final id in _tokens.keys.toList()) {
      _cancelled.add(id);
      _tokens[id]?.cancel('已退出登录');
    }
    final running = _running;
    if (running != null) {
      try {
        await running;
      } catch (_) {}
    }
    for (final item in await _store.fetchPendingUploads()) {
      await _store.deletePendingUpload(item.id);
    }
    await _files.deleteAll();
  }

  /// Drops files no queue row references (e.g. after a database reset).
  Future<void> sweepOrphans() async {
    final rows = await _store.fetchPendingUploads();
    await _files.retainOnly({for (final row in rows) row.filePath});
  }

  static bool _credentialRejected(Object error) {
    final status = _statusOf(error);
    return status == 401 || status == 403;
  }

  static int? _statusOf(Object error) {
    if (error is ApiHttpException) {
      return error.statusCode;
    }
    if (error is DioException) {
      return error.response?.statusCode;
    }
    return null;
  }

  static bool _isConnectivityError(Object error) {
    if (error is DioException) {
      return error.type != DioExceptionType.badResponse &&
          error.type != DioExceptionType.cancel;
    }
    return error is TimeoutException;
  }

  static bool _isPermanent(Object error) {
    if (error is UploadPermanentFailure ||
        error is ArgumentError ||
        error is StsUploadHostNotAllowedException) {
      return true;
    }
    final status = _statusOf(error);
    if (status == null) {
      return false;
    }
    const transient = {401, 408, 425, 429};
    return status >= 400 && status < 500 && !transient.contains(status);
  }
}

enum _Outcome { done, failed, offline, cancelled }
