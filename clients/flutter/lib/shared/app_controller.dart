import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:math_mistakes/core/sync/sync_scheduler.dart';
import 'package:math_mistakes/core/upload/upload_scheduler.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';
import 'package:math_mistakes/features/export/export_link_opener.dart';
import 'package:math_mistakes/features/export/pdf_preview_services.dart';
import 'package:math_mistakes/features/notebook/focus_session.dart';
import 'package:math_mistakes/data/auth/device_id_store.dart';

class AppController extends ChangeNotifier with WidgetsBindingObserver {
  AppController(
    this.repository, {
    SyncScheduler? syncScheduler,
    UploadScheduler? uploadScheduler,
  }) : _syncScheduler = syncScheduler,
       _uploadScheduler = uploadScheduler {
    WidgetsBinding.instance.addObserver(this);
    _sessionSubscription = repository.sessionChanges.listen((state) {
      if (state == AppSessionState.authenticated) {
        _syncScheduler?.startPeriodic();
        _uploadScheduler?.start();
        unawaited(restoreFocus());
      } else {
        _syncScheduler?.stopPeriodic();
        _uploadScheduler?.stop();
        focusSession?.invalidate();
        focusSession = null;
        focusError = null;
      }
      notifyListeners();
    });
    _dataSubscription = repository.dataChanges.listen((_) {
      _dataRevision += 1;
      notifyListeners();
    });
  }

  final AppRepository repository;
  final SyncScheduler? _syncScheduler;
  final UploadScheduler? _uploadScheduler;
  StreamSubscription<AppSessionState>? _sessionSubscription;
  StreamSubscription<void>? _dataSubscription;

  bool _bootstrapping = true;
  bool _syncing = false;
  Object? _bootstrapError;
  int _dataRevision = 0;
  FocusSession? focusSession;
  String? focusError;
  Timer? _focusTimer;
  bool _focusLoading = false, _disposed = false;
  bool _focusForeground = true;
  Future<void> restoreFocus() async {
    final scope = repository.notebookScope;
    if (scope == null || _focusLoading) return;
    if (focusSession != null && await focusSession!.validateScope()) return;
    _focusLoading = true;
    try {
      final device = await SecureDeviceIdStore().getOrCreate();
      if (_disposed || repository.notebookScope != scope) return;
      final session = FocusSession(
        (path, {method = 'GET', body}) => repository.notebookRequest(
          path,
          method: method,
          body: body,
          expectedScope: scope,
        ),
        () async => repository.notebookScope == scope,
        device,
      );
      focusSession = session;
      if (!_focusForeground) {
        unawaited(session.background());
      }
      _focusTimer ??= Timer.periodic(const Duration(seconds: 1), (_) async {
        final current = focusSession;
        if (current == null) return;
        try {
          await current.tick();
          if (current.active) focusError = null;
        } catch (e) {
          focusError = '$e；请刷新后手动继续';
        }
        if (!_disposed) notifyListeners();
      });
      await session.reload();
    } catch (e) {
      focusError = '$e';
    } finally {
      _focusLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> focusAction(Future<void> Function() action) async {
    try {
      focusError = null;
      await action();
    } catch (e) {
      focusError = '$e；未排队，请刷新后手动继续';
    }
    if (!_disposed) notifyListeners();
  }

  bool get isBootstrapping => _bootstrapping;
  bool get isSyncing => _syncing;
  Object? get bootstrapError => _bootstrapError;
  int get dataRevision => _dataRevision;

  Future<void> bootstrap() async {
    try {
      await repository.restoreSession();
      await restoreFocus();
    } catch (error) {
      _bootstrapError = error;
    } finally {
      _bootstrapping = false;
      notifyListeners();
    }
  }

  Future<void> syncNow() async {
    if (_syncing) {
      return;
    }
    _syncing = true;
    notifyListeners();
    try {
      await repository.syncNow();
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _focusForeground = state == AppLifecycleState.resumed;
    final focus = focusSession;
    if (focus != null) {
      if (state == AppLifecycleState.resumed) {
        unawaited(focusAction(focus.foregrounded));
      } else {
        unawaited(focus.background());
      }
    }
    if (state == AppLifecycleState.resumed && repository.isAuthenticated) {
      _syncScheduler?.onForeground();
      unawaited(_uploadScheduler?.onForeground() ?? Future<void>.value());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _focusTimer?.cancel();
    final focus = focusSession;
    if (focus != null) {
      unawaited(focus.background().whenComplete(focus.invalidate));
    }
    WidgetsBinding.instance.removeObserver(this);
    _sessionSubscription?.cancel();
    _dataSubscription?.cancel();
    _syncScheduler?.dispose();
    _uploadScheduler?.dispose();
    super.dispose();
  }
}

class AppScope extends InheritedNotifier<AppController> {
  const AppScope({
    super.key,
    required AppController controller,
    required this.repository,
    required this.imageCaptureService,
    required this.exportLinkOpener,
    this.pdfPreviewServices = const PlatformPdfPreviewServices(),
    required super.child,
  }) : super(notifier: controller);

  final AppRepository repository;
  final ImageCaptureService imageCaptureService;
  final ExportLinkOpener exportLinkOpener;
  final PdfPreviewServices pdfPreviewServices;

  static AppController controllerOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope is missing from the widget tree.');
    return scope!.notifier!;
  }

  static AppRepository repositoryOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope is missing from the widget tree.');
    return scope!.repository;
  }

  static ImageCaptureService imageCaptureServiceOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope is missing from the widget tree.');
    return scope!.imageCaptureService;
  }

  static PdfPreviewServices pdfPreviewServicesOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope is missing from the widget tree.');
    return scope!.pdfPreviewServices;
  }

  static ExportLinkOpener exportLinkOpenerOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope is missing from the widget tree.');
    return scope!.exportLinkOpener;
  }
}
