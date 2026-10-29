import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/export.dart';
import 'package:math_mistakes/features/export/export_link_opener.dart';
import 'package:math_mistakes/features/export/pdf_preview_services.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

/// In-app PDF viewer: download (with link refresh), pinch/button zoom,
/// vertical scroll, share/save and platform print.
///
/// Budget: the PDF is held in memory once and pages are rasterised at 144 dpi
/// as a stream; exports are a few MB / tens of pages.
class PdfPreviewPage extends StatefulWidget {
  const PdfPreviewPage({super.key, required this.job});

  final ExportJob job;

  @override
  State<PdfPreviewPage> createState() => _PdfPreviewPageState();
}

class _PdfPreviewPageState extends State<PdfPreviewPage> {
  final TransformationController _transform = TransformationController();
  final CancelToken _cancel = CancelToken();
  PdfPreviewServices? _services;
  Uint8List? _pdf;
  final List<PdfPreviewPageImage> _pages = [];
  StreamSubscription<PdfPreviewPageImage>? _rasterSub;
  bool _loading = true;
  bool _rendering = false;
  Object? _error;
  bool _started = false;

  String get _fileName => 'export-${widget.job.id}.pdf';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _services = AppScope.pdfPreviewServicesOf(context);
    if (!_started) {
      _started = true;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _cancel.cancel();
    unawaited(_rasterSub?.cancel());
    _transform.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _pages.clear();
    });
    try {
      final repository = AppScope.repositoryOf(context).exports;
      final bytes = await repository.downloadPdf(
        widget.job,
        cancelToken: _cancel,
      );
      if (!mounted) {
        return;
      }
      _pdf = bytes;
      _startRaster(bytes);
      setState(() => _loading = false);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error;
          _loading = false;
        });
      }
    }
  }

  void _startRaster(Uint8List bytes) {
    setState(() => _rendering = true);
    _rasterSub = _services!
        .rasterize(bytes)
        .listen(
          (page) {
            if (mounted) {
              setState(() => _pages.add(page));
            }
          },
          onError: (Object error) {
            if (mounted) {
              setState(() {
                _error = error;
                _rendering = false;
              });
            }
          },
          onDone: () {
            if (mounted) {
              setState(() => _rendering = false);
            }
          },
          cancelOnError: true,
        );
  }

  @override
  Widget build(BuildContext context) {
    final ready = _pdf != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('PDF 预览'),
        actions: [
          IconButton(
            key: const ValueKey('pdfZoomOutButton'),
            tooltip: '缩小',
            onPressed: ready ? () => _zoom(1 / 1.25) : null,
            icon: const Icon(Icons.zoom_out),
          ),
          IconButton(
            key: const ValueKey('pdfZoomInButton'),
            tooltip: '放大',
            onPressed: ready ? () => _zoom(1.25) : null,
            icon: const Icon(Icons.zoom_in),
          ),
          IconButton(
            key: const ValueKey('pdfShareButton'),
            tooltip: '分享 / 保存',
            onPressed: ready ? _share : null,
            icon: const Icon(Icons.ios_share),
          ),
          IconButton(
            key: const ValueKey('pdfPrintButton'),
            tooltip: '打印',
            onPressed: ready ? _print : null,
            icon: const Icon(Icons.print_outlined),
          ),
          IconButton(
            key: const ValueKey('pdfOpenExternalButton'),
            tooltip: '用外部应用打开',
            onPressed: _openExternal,
            icon: const Icon(Icons.open_in_new),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(key: ValueKey('pdfDownloading')),
      );
    }
    if (_pdf == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                friendlyErrorMessage(_error ?? '下载失败'),
                key: const ValueKey('pdfDownloadError'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton(
                key: const ValueKey('pdfRetryButton'),
                onPressed: _load,
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      children: [
        if (_rendering) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              '无法在应用内渲染：${friendlyErrorMessage(_error!)}。可分享、打印或用外部应用打开。',
              key: const ValueKey('pdfRenderError'),
            ),
          ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => ClipRect(
              child: InteractiveViewer(
                key: const ValueKey('pdfViewer'),
                transformationController: _transform,
                constrained: false,
                minScale: 1,
                maxScale: 5,
                child: SizedBox(
                  width: constraints.maxWidth,
                  child: Column(
                    children: [
                      for (var i = 0; i < _pages.length; i++)
                        _pageView(i, _pages[i]),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_pages.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(6),
            child: Text(
              _rendering ? '已加载 ${_pages.length} 页…' : '共 ${_pages.length} 页',
              key: const ValueKey('pdfPageCount'),
            ),
          ),
      ],
    );
  }

  Widget _pageView(int index, PdfPreviewPageImage page) {
    return Padding(
      key: ValueKey('pdfPage_$index'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Semantics(
        label: '第 ${index + 1} 页',
        image: true,
        child: Material(
          elevation: 2,
          color: Colors.white,
          child: AspectRatio(
            aspectRatio: page.aspectRatio,
            child: Image(
              image: page.image,
              fit: BoxFit.fill,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) =>
                  const Center(child: Icon(Icons.broken_image_outlined)),
            ),
          ),
        ),
      ),
    );
  }

  void _zoom(double factor) {
    final current = _transform.value.getMaxScaleOnAxis();
    final next = (current * factor).clamp(1.0, 5.0);
    final scale = next / current;
    _transform.value = _transform.value.clone()
      ..scaleByDouble(scale, scale, 1, 1);
  }

  Future<void> _share() =>
      _run(() => _services!.sharePdf(_pdf!, fileName: _fileName), '分享失败');

  Future<void> _print() =>
      _run(() => _services!.printPdf(_pdf!, jobName: _fileName), '无法打印');

  Future<void> _run(Future<bool> Function() action, String failure) async {
    try {
      await action();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$failure：${friendlyErrorMessage(error)}')),
        );
      }
    }
  }

  Future<void> _openExternal() async {
    final uri = exportDownloadUri(widget.job.downloadUrl);
    if (uri == null) {
      return;
    }
    await _run(() => AppScope.exportLinkOpenerOf(context)(uri), '打开导出文件失败');
  }
}
