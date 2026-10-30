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
import 'package:math_mistakes/features/notebook/focus_page.dart';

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
  late final GlobalKey<NavigatorState> _navigatorKey =
      widget.navigatorKey ?? GlobalKey<NavigatorState>();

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
        navigatorKey: _navigatorKey,
        builder: (context, child) => AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final s = _controller.focusSession;
            return Column(
              children: [
                if (s?.session != null && s!.status != 'ended')
                  SafeArea(
                    bottom: false,
                    child: Material(
                      color: Theme.of(context).colorScheme.secondaryContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '学习会话 · 已确认约 ${s.confirmedSeconds} 秒 · ${s.status == 'resting' ? '休息剩余 ${s.breakSeconds}' : '学习剩余 ${s.remainingSeconds}'} 秒',
                            ),
                            if (!s.active && s.status == 'working')
                              const Text('本机未继续计时，请明确继续'),
                            if (s.status == 'paused') const Text('已暂停；请明确继续'),
                            if (s.prompt != null)
                              Text(
                                s.prompt!,
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                            if (_controller.focusError != null)
                              Text(_controller.focusError!),
                            Wrap(
                              spacing: 8,
                              children: [
                                TextButton(
                                  onPressed: () =>
                                      _navigatorKey.currentState?.push(
                                        MaterialPageRoute<void>(
                                          builder: (_) => FocusPage(
                                            session: s,
                                            managed: true,
                                          ),
                                        ),
                                      ),
                                  child: const Text('会话控制 / 设置'),
                                ),
                                for (final entry in {
                                  'pause': '暂停',
                                  'resume': '明确继续',
                                  'start_break': '休息',
                                  'snooze': '稍后5分钟',
                                  'end': '结束',
                                }.entries)
                                  TextButton(
                                    onPressed:
                                        s.busy ||
                                            !s.foreground ||
                                            (!s.owner &&
                                                [
                                                  'start_break',
                                                  'snooze',
                                                ].contains(entry.key)) ||
                                            ([
                                                  'start_break',
                                                  'snooze',
                                                  'pause',
                                                ].contains(entry.key) &&
                                                s.status != 'working') ||
                                            (entry.key == 'snooze' && !s.active)
                                        ? null
                                        : () => _controller.focusAction(
                                            () => s.command(
                                              entry.key,
                                              minutes: entry.key == 'snooze'
                                                  ? 5
                                                  : null,
                                            ),
                                          ),
                                    child: Text(
                                      entry.key == 'resume' && !s.owner
                                          ? '明确继续并接管'
                                          : entry.value,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                Expanded(child: child ?? const SizedBox.shrink()),
              ],
            );
          },
        ),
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
