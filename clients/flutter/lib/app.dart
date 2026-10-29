import 'dart:async';

import 'package:flutter/material.dart';
import 'package:math_mistakes/core/sync/sync_scheduler.dart';
import 'package:math_mistakes/core/upload/upload_scheduler.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/auth/login_page.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';
import 'package:math_mistakes/features/export/export_link_opener.dart';
import 'package:math_mistakes/features/export/pdf_preview_services.dart';
import 'package:math_mistakes/features/shell/app_shell.dart';
import 'package:math_mistakes/shared/app_controller.dart';

class MathApp extends StatefulWidget {
  const MathApp({
    super.key,
    required this.repository,
    this.syncScheduler,
    this.uploadScheduler,
    this.imageCaptureService,
    this.exportLinkOpener,
    this.pdfPreviewServices,
    this.navigatorKey,
  });

  final GlobalKey<NavigatorState>? navigatorKey;
  final AppRepository repository;
  final SyncScheduler? syncScheduler;
  final UploadScheduler? uploadScheduler;
  final ImageCaptureService? imageCaptureService;
  final ExportLinkOpener? exportLinkOpener;
  final PdfPreviewServices? pdfPreviewServices;

  @override
  State<MathApp> createState() => _MathAppState();
}

class _MathAppState extends State<MathApp> {
  late final AppController _controller;
  late final ImageCaptureService _imageCaptureService;

  @override
  void initState() {
    super.initState();
    _imageCaptureService =
        widget.imageCaptureService ?? PlatformImageCaptureService();
    _controller = AppController(
      widget.repository,
      syncScheduler: widget.syncScheduler,
      uploadScheduler: widget.uploadScheduler,
    );
    unawaited(_controller.bootstrap());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      controller: _controller,
      repository: widget.repository,
      imageCaptureService: _imageCaptureService,
      exportLinkOpener: widget.exportLinkOpener ?? openExportLink,
      pdfPreviewServices:
          widget.pdfPreviewServices ?? const PlatformPdfPreviewServices(),
      child: MaterialApp(
        navigatorKey: widget.navigatorKey,
        title: '错题本',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
          inputDecorationTheme: const InputDecorationTheme(
            border: OutlineInputBorder(),
          ),
        ),
        home: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            if (_controller.isBootstrapping &&
                widget.repository.sessionState == AppSessionState.unknown) {
              return const Scaffold(
                body: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 16),
                      Text('正在恢复会话…'),
                    ],
                  ),
                ),
              );
            }
            if (widget.repository.isAuthenticated) {
              return const AppShell();
            }
            return const LoginPage();
          },
        ),
      ),
    );
  }
}
