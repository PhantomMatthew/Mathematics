import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';
import 'package:math_mistakes/shared/error_message.dart';

enum ImageCaptureStage {
  selecting,
  capturing,
  preview,
  uploading,
  recognizing,
  confirming,
  completed,

  /// Saved to the offline upload queue; uploads when the network returns.
  queued,
}

class ImageCaptureController extends ChangeNotifier {
  ImageCaptureController({
    required AppRepository repository,
    required ImageCaptureService captureService,
  }) : _repository = repository,
       _captureService = captureService;

  final AppRepository _repository;
  final ImageCaptureService _captureService;

  ImageCaptureStage _stage = ImageCaptureStage.selecting;
  List<Subject> _subjects = const [];
  List<KnowledgePoint> _knowledgePoints = const [];
  CapturedImage? _image;
  Mistake? _uploadedMistake;
  Mistake? _recognizedMistake;
  Mistake? _queuedMistake;
  int? _subjectId;
  int _difficulty = 3;
  Set<int> _selectedKpIds = const {};
  String? _errorText;
  String? _noticeText;
  bool _loadingCatalog = false;
  bool _initializedSubject = false;
  bool _confirming = false;
  int _generation = 0;
  CancelToken? _cancelToken;
  bool _disposed = false;

  ImageCaptureStage get stage => _stage;
  List<Subject> get subjects => _subjects;
  List<KnowledgePoint> get knowledgePoints => _knowledgePoints;
  CapturedImage? get image => _image;
  Mistake? get uploadedMistake => _uploadedMistake;
  Mistake? get recognizedMistake => _recognizedMistake;
  Mistake? get queuedMistake => _queuedMistake;
  int? get subjectId => _subjectId;
  int get difficulty => _difficulty;
  Set<int> get selectedKpIds => Set.unmodifiable(_selectedKpIds);
  String? get errorText => _errorText;
  String? get noticeText => _noticeText;
  bool get loadingCatalog => _loadingCatalog;
  bool get isConfirming => _confirming;
  bool get isBusy =>
      _stage == ImageCaptureStage.capturing ||
      _stage == ImageCaptureStage.uploading ||
      _stage == ImageCaptureStage.recognizing ||
      _confirming;
  Set<ImageCaptureSource> get supportedSources =>
      _captureService.supportedSources;

  List<KnowledgePoint> get visibleKnowledgePoints {
    return _knowledgePoints
        .where((point) => point.subjectId == _subjectId)
        .toList(growable: false);
  }

  Future<void> loadCatalog() async {
    if (_loadingCatalog || _disposed) {
      return;
    }
    _loadingCatalog = true;
    _errorText = null;
    _notify();
    try {
      final catalog = await _repository.fetchCatalog();
      if (_disposed) {
        return;
      }
      final subjects = [...catalog.subjects]..sort(_compareSubjects);
      final points = [...catalog.selectableKnowledgePoints]
        ..sort((left, right) {
          final byOrder = (left.sortOrder ?? 0).compareTo(right.sortOrder ?? 0);
          return byOrder != 0 ? byOrder : left.name.compareTo(right.name);
        });
      _subjects = List.unmodifiable(subjects);
      _knowledgePoints = List.unmodifiable(points);
      if (_subjectId == null && !_initializedSubject) {
        _subjectId = _subjects.isEmpty ? null : _subjects.first.id;
        _initializedSubject = _subjectId != null;
      } else if (_subjects.every((subject) => subject.id != _subjectId)) {
        _subjectId = null;
        _errorText = '学科已不可用，请同步知识目录后重新选择学科';
      }
      _pruneKnowledgePoints();
    } catch (error) {
      if (!_disposed) {
        _errorText = _messageFor(error);
      }
    } finally {
      if (!_disposed) {
        _loadingCatalog = false;
        _notify();
      }
    }
  }

  Future<void> chooseImage(ImageCaptureSource source) async {
    final generation = _beginOperation();
    _clearRound();
    _stage = ImageCaptureStage.capturing;
    _notify();
    try {
      final captured = await _captureService.capture(source);
      if (!_isCurrent(generation)) {
        return;
      }
      if (captured == null) {
        _stage = ImageCaptureStage.selecting;
        _noticeText = '已取消选择图片';
        _notify();
        return;
      }
      _image = captured;
      _stage = ImageCaptureStage.preview;
      _notify();
    } catch (error) {
      if (!_isCurrent(generation)) {
        return;
      }
      _stage = ImageCaptureStage.selecting;
      _errorText = _messageFor(error);
      _notify();
    }
  }

  Future<void> uploadAndRecognize() async {
    if (_uploadedMistake != null) {
      await _recognizeUploadedMistake();
      return;
    }
    final image = _image;
    final subjectId = _subjectId;
    if (image == null) {
      _errorText = '请先选择图片';
      _notify();
      return;
    }
    if (subjectId == null ||
        !_subjects.any((subject) => subject.id == subjectId)) {
      _errorText = '请选择有效学科；暂无学科时请先同步知识目录';
      _notify();
      return;
    }
    final generation = _beginOperation();
    _stage = ImageCaptureStage.uploading;
    _notify();
    try {
      final uploaded = await _repository.createImageMistake(
        image,
        subjectId: subjectId,
        difficulty: _difficulty,
        cancelToken: _cancelToken,
      );
      if (!_isCurrent(generation)) {
        return;
      }
      _uploadedMistake = uploaded;
      _stage = ImageCaptureStage.recognizing;
      _notify();
      await _pollUploadedMistake(generation);
    } catch (error) {
      if (_isCurrent(generation) && _isOffline(error)) {
        await queueForLater(autoFallback: true);
        return;
      }
      _handleOperationError(generation, error);
    }
  }

  /// Saves the image to the durable upload queue instead of uploading now.
  Future<void> queueForLater({bool autoFallback = false}) async {
    final image = _image;
    final subjectId = _subjectId;
    if (image == null || _uploadedMistake != null) {
      return;
    }
    if (subjectId == null ||
        !_subjects.any((subject) => subject.id == subjectId)) {
      _errorText = '请选择有效学科；暂无学科时请先同步知识目录';
      _notify();
      return;
    }
    final generation = _beginOperation();
    try {
      final queued = await _repository.enqueueImageUpload(
        image,
        subjectId: subjectId,
        difficulty: _difficulty,
      );
      if (!_isCurrent(generation)) {
        return;
      }
      _queuedMistake = queued;
      _stage = ImageCaptureStage.queued;
      _noticeText = autoFallback ? '网络不可用，已保存到上传队列，联网后将自动上传' : null;
      _notify();
    } catch (error) {
      _handleOperationError(generation, error);
    }
  }

  Future<bool> confirmRecognition({
    required bool accepted,
    required String stemText,
    required String answer,
    required String analysis,
  }) async {
    final recognized = _recognizedMistake;
    if (recognized == null || _confirming) {
      return false;
    }
    final subjectId = _subjectId ?? (!accepted ? recognized.subjectId : null);
    if (subjectId == null) {
      _errorText = '请选择有效学科；暂无学科时请先同步知识目录';
      _notify();
      return false;
    }
    final generation = _beginOperation();
    _confirming = true;
    _notify();
    final content = recognized.content.copyWith(
      stemText: stemText.trim(),
      answer: answer.trim(),
      analysis: analysis.trim(),
    );
    try {
      final confirmed = await _repository.confirmImageMistake(
        recognized,
        content: content,
        subjectId: subjectId,
        difficulty: _difficulty,
        kpIds: _selectedKpIds.toList(growable: false),
        accepted: accepted,
        cancelToken: _cancelToken,
      );
      if (!_isCurrent(generation)) {
        return false;
      }
      _recognizedMistake = confirmed;
      _stage = ImageCaptureStage.completed;
      _confirming = false;
      _notify();
      return true;
    } catch (error) {
      if (!_isCurrent(generation)) {
        return false;
      }
      _confirming = false;
      _errorText = _messageFor(error);
      _notify();
      return false;
    }
  }

  void setSubject(int? value) {
    if (value != null && !_subjects.any((subject) => subject.id == value)) {
      value = null;
    }
    if (_subjectId == value) {
      return;
    }
    _subjectId = value;
    _initializedSubject = true;
    _pruneKnowledgePoints();
    _notify();
  }

  void setDifficulty(int value) {
    if (value < 1 || value > 5) {
      return;
    }
    _difficulty = value;
    _notify();
  }

  void setKnowledgePoint(int id, bool selected) {
    final available = visibleKnowledgePoints.any((point) => point.id == id);
    if (!available) {
      return;
    }
    final next = {..._selectedKpIds};
    selected ? next.add(id) : next.remove(id);
    _selectedKpIds = next;
    _notify();
  }

  void cancelActive() {
    if (!isBusy) {
      return;
    }
    _generation += 1;
    _cancelToken?.cancel('用户取消');
    _cancelToken = null;
    _confirming = false;
    _stage = _image == null
        ? ImageCaptureStage.selecting
        : ImageCaptureStage.preview;
    _errorText = null;
    _noticeText = '已取消当前操作';
    _notify();
  }

  void startOver() {
    _generation += 1;
    _cancelToken?.cancel('重新选择');
    _cancelToken = null;
    _confirming = false;
    _clearRound();
    _stage = ImageCaptureStage.selecting;
    _errorText = null;
    _noticeText = null;
    _notify();
  }

  Future<void> _recognizeUploadedMistake() async {
    final uploaded = _uploadedMistake;
    if (uploaded == null) {
      return;
    }

    final generation = _beginOperation();
    _stage = ImageCaptureStage.recognizing;
    _notify();
    try {
      await _pollUploadedMistake(generation);
    } catch (error) {
      _handleOperationError(generation, error);
    }
  }

  Future<void> resumeUploadedMistake(Mistake mistake) async {
    _uploadedMistake = mistake;
    await _recognizeUploadedMistake();
  }

  Future<void> _pollUploadedMistake(int generation) async {
    final uploaded = _uploadedMistake;
    if (uploaded == null) {
      return;
    }
    final recognized = await _repository.recognizeImageMistake(
      uploaded.id,
      cancelToken: _cancelToken,
    );
    if (!_isCurrent(generation)) {
      return;
    }
    _recognizedMistake = recognized;
    _uploadedMistake = recognized;
    if (_subjects.any((subject) => subject.id == recognized.subjectId)) {
      _subjectId = recognized.subjectId;
    } else {
      _subjectId = null;
      _errorText = '学科不可用，请同步知识目录后重新选择学科';
    }
    if (recognized.difficulty > 0) {
      _difficulty = recognized.difficulty;
    }
    _selectedKpIds = recognized.kpIds.toSet();
    _pruneKnowledgePoints();
    _stage = ImageCaptureStage.confirming;
    _notify();
  }

  int _beginOperation() {
    _cancelToken?.cancel('开始新操作');
    _cancelToken = CancelToken();
    _errorText = null;
    _noticeText = null;
    return ++_generation;
  }

  void _clearRound() {
    _image = null;
    _uploadedMistake = null;
    _recognizedMistake = null;
    _queuedMistake = null;
    _selectedKpIds = const {};
  }

  void _handleOperationError(int generation, Object error) {
    if (!_isCurrent(generation)) {
      return;
    }
    _stage = _image == null
        ? ImageCaptureStage.selecting
        : ImageCaptureStage.preview;
    _errorText = _messageFor(error);
    _notify();
  }

  void _pruneKnowledgePoints() {
    _selectedKpIds = _selectedKpIds.where((id) {
      return _knowledgePoints.any(
        (point) => point.id == id && point.subjectId == _subjectId,
      );
    }).toSet();
  }

  bool _isCurrent(int generation) {
    return !_disposed && generation == _generation;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  static int _compareSubjects(Subject left, Subject right) {
    final byOrder = (left.sortOrder ?? 0).compareTo(right.sortOrder ?? 0);
    return byOrder != 0 ? byOrder : left.name.compareTo(right.name);
  }

  static bool _isOffline(Object error) {
    return error is DioException &&
        error.type != DioExceptionType.badResponse &&
        error.type != DioExceptionType.cancel;
  }

  static String _messageFor(Object error) {
    if (error is ImageCaptureException) {
      return error.message;
    }
    if (error is ImageOcrException) {
      return error.message;
    }
    if (error is TimeoutException) {
      return '图片识别超时，请重试';
    }
    return friendlyErrorMessage(error);
  }

  @override
  void dispose() {
    _disposed = true;
    _generation += 1;
    _cancelToken?.cancel('页面已关闭');
    _cancelToken = null;
    super.dispose();
  }
}
