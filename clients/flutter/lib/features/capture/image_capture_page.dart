import 'dart:async';

import 'package:flutter/material.dart';
import 'package:exercitare/core/models/mistake.dart';
import 'package:exercitare/features/capture/sheet_import_page.dart';
import 'package:exercitare/features/capture/image_capture_controller.dart';
import 'package:exercitare/features/capture/image_capture_service.dart';
import 'package:exercitare/shared/app_controller.dart';

class ImageCapturePage extends StatefulWidget {
  const ImageCapturePage({
    super.key,
    this.initialMistake,
    this.embedded = false,
    this.onCompleted,
  });
  final Mistake? initialMistake;
  final bool embedded;
  final VoidCallback? onCompleted;

  @override
  State<ImageCapturePage> createState() => _ImageCapturePageState();
}

class _ImageCapturePageState extends State<ImageCapturePage> {
  final _formKey = GlobalKey<FormState>();
  final _stemController = TextEditingController();
  final _answerController = TextEditingController();
  final _analysisController = TextEditingController();
  ImageCaptureController? _controller;
  String? _editingMistakeId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller != null) {
      return;
    }
    final controller = ImageCaptureController(
      repository: AppScope.repositoryOf(context),
      captureService: AppScope.imageCaptureServiceOf(context),
    );
    _controller = controller;
    controller.addListener(_updateEditors);
    unawaited(() async {
      await controller.loadCatalog();
      if (widget.initialMistake != null) {
        await controller.resumeUploadedMistake(widget.initialMistake!);
      }
    }());
  }

  @override
  void dispose() {
    _controller
      ?..removeListener(_updateEditors)
      ..dispose();
    _stemController.dispose();
    _answerController.dispose();
    _analysisController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      appBar: widget.embedded
          ? null
          : AppBar(
              title: Text(
                controller?.stage == ImageCaptureStage.confirming
                    ? '确认识别结果'
                    : '图片录入',
              ),
            ),
      body: controller == null
          ? const Center(child: CircularProgressIndicator())
          : AnimatedBuilder(
              animation: controller,
              builder: (context, _) => SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: _buildBody(controller),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _buildBody(ImageCaptureController controller) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.initialMistake == null)
          OutlinedButton.icon(
            icon: const Icon(Icons.document_scanner_outlined),
            label: const Text('整页试卷导入 / 人工多题裁切（在线）'),
            onPressed: controller.isBusy
                ? null
                : () => Navigator.of(context).push<void>(
                    MaterialPageRoute(builder: (_) => const SheetImportPage()),
                  ),
          ),
        const Text('图片识别需要联网；离线时可先保存到上传队列，联网后自动上传。'),
        if (controller.loadingCatalog) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
        ],
        if (controller.errorText != null) ...[
          const SizedBox(height: 12),
          _ErrorBanner(message: controller.errorText!),
        ],
        if (controller.noticeText != null) ...[
          const SizedBox(height: 12),
          _NoticeBanner(message: controller.noticeText!),
        ],
        const SizedBox(height: 16),
        if (controller.stage == ImageCaptureStage.selecting ||
            controller.stage == ImageCaptureStage.capturing)
          _buildSourcePicker(controller)
        else if (controller.stage == ImageCaptureStage.preview ||
            controller.stage == ImageCaptureStage.uploading ||
            controller.stage == ImageCaptureStage.recognizing)
          _buildUploadFlow(controller)
        else if (controller.stage == ImageCaptureStage.queued)
          _buildQueued(controller)
        else
          _buildConfirmation(controller),
      ],
    );
  }

  Widget _buildQueued(ImageCaptureController controller) {
    return Column(
      key: const ValueKey('captureQueuedView'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Icon(Icons.schedule_send_outlined, size: 64),
        const SizedBox(height: 12),
        const Text(
          '已保存到上传队列，可在错题列表查看状态；联网后会自动上传并识别。',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        FilledButton(
          key: const ValueKey('captureAnotherButton'),
          onPressed: controller.startOver,
          child: const Text('继续录入'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          key: const ValueKey('captureQueuedDoneButton'),
          onPressed: _complete,
          child: const Text('返回错题列表'),
        ),
      ],
    );
  }

  Widget _buildSourcePicker(ImageCaptureController controller) {
    final capturing = controller.stage == ImageCaptureStage.capturing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Icon(Icons.add_photo_alternate_outlined, size: 64),
        const SizedBox(height: 12),
        const Text(
          '选择清晰的题目图片，支持 JPG、PNG、WebP，单图不超过 10 MB。',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        if (controller.supportedSources.contains(ImageCaptureSource.camera))
          FilledButton.icon(
            key: const ValueKey('captureCameraButton'),
            onPressed: capturing
                ? null
                : () => controller.chooseImage(ImageCaptureSource.camera),
            icon: const Icon(Icons.photo_camera_outlined),
            label: const Text('拍照录入'),
          ),
        const SizedBox(height: 8),
        if (controller.supportedSources.contains(ImageCaptureSource.gallery))
          OutlinedButton.icon(
            key: const ValueKey('captureGalleryButton'),
            onPressed: capturing
                ? null
                : () => controller.chooseImage(ImageCaptureSource.gallery),
            icon: const Icon(Icons.photo_library_outlined),
            label: const Text('从相册选图'),
          ),
        if (controller.supportedSources.contains(ImageCaptureSource.file)) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('captureFileButton'),
            onPressed: capturing
                ? null
                : () => controller.chooseImage(ImageCaptureSource.file),
            icon: const Icon(Icons.folder_open_outlined),
            label: const Text('选择图片文件'),
          ),
        ],
        if (capturing) ...[
          const SizedBox(height: 24),
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          const Text('正在读取并校验图片…', textAlign: TextAlign.center),
        ],
      ],
    );
  }

  Widget _buildUploadFlow(ImageCaptureController controller) {
    final image = controller.image!;
    final preview = controller.stage == ImageCaptureStage.preview;
    final busy =
        controller.stage == ImageCaptureStage.uploading ||
        controller.stage == ImageCaptureStage.recognizing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ImagePreview(image: image),
        const SizedBox(height: 16),
        _buildCatalogFields(controller, enabled: preview),
        if (busy) ...[
          const SizedBox(height: 20),
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(
            controller.stage == ImageCaptureStage.uploading
                ? '正在上传图片并同步错题…'
                : '正在识别题干、答案和解析，可能需要几分钟；完成后会自动显示，请勿重复上传。',
            key: const ValueKey('captureStatus'),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            key: const ValueKey('cancelCaptureProcessButton'),
            onPressed: controller.cancelActive,
            child: const Text('取消当前操作'),
          ),
        ] else ...[
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const ValueKey('startImageCaptureButton'),
            onPressed: controller.subjects.isEmpty
                ? null
                : controller.uploadAndRecognize,
            icon: const Icon(Icons.cloud_upload_outlined),
            label: Text(controller.uploadedMistake == null ? '上传并识别' : '继续识别'),
          ),
          const SizedBox(height: 8),
          if (controller.uploadedMistake == null) ...[
            OutlinedButton.icon(
              key: const ValueKey('queueImageCaptureButton'),
              onPressed: controller.subjects.isEmpty
                  ? null
                  : controller.queueForLater,
              icon: const Icon(Icons.schedule_send_outlined),
              label: const Text('稍后上传（离线保存）'),
            ),
            const SizedBox(height: 8),
          ],
          OutlinedButton.icon(
            key: const ValueKey('restartImageCaptureButton'),
            onPressed: controller.startOver,
            icon: const Icon(Icons.refresh),
            label: const Text('重新选择图片'),
          ),
        ],
        if (controller.subjects.isEmpty && !controller.loadingCatalog) ...[
          const SizedBox(height: 12),
          const Text('暂无学科目录，请先同步知识目录', textAlign: TextAlign.center),
          TextButton(
            key: const ValueKey('reloadCaptureCatalogButton'),
            onPressed: controller.loadCatalog,
            child: const Text('重新加载目录'),
          ),
        ],
      ],
    );
  }

  Widget _buildConfirmation(ImageCaptureController controller) {
    final recognized = controller.recognizedMistake;
    if (recognized == null || controller.stage == ImageCaptureStage.completed) {
      return const Center(child: Text('录入完成'));
    }
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (controller.image != null) ...[
            _ImagePreview(image: controller.image!, compact: true),
            const SizedBox(height: 16),
          ],
          const Text('请确认识别内容。确认后会创建复习计划；放弃会删除这道图片错题。'),
          const SizedBox(height: 16),
          TextFormField(
            key: const ValueKey('captureStemField'),
            controller: _stemController,
            enabled: !controller.isConfirming,
            maxLines: 5,
            decoration: const InputDecoration(
              labelText: '题干',
              alignLabelWithHint: true,
            ),
            validator: (value) =>
                (value?.trim().isEmpty ?? true) ? '请输入题干' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            key: const ValueKey('captureAnswerField'),
            controller: _answerController,
            enabled: !controller.isConfirming,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: '答案',
              alignLabelWithHint: true,
            ),
            validator: (value) =>
                (value?.trim().isEmpty ?? true) ? '请输入答案' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            key: const ValueKey('captureAnalysisField'),
            controller: _analysisController,
            enabled: !controller.isConfirming,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: '解析（可选）',
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 12),
          _buildCatalogFields(controller, enabled: !controller.isConfirming),
          const SizedBox(height: 16),
          const Text('知识点', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          if (controller.visibleKnowledgePoints.isEmpty)
            const Text('当前学科暂无可选知识点')
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final point in controller.visibleKnowledgePoints)
                  FilterChip(
                    key: ValueKey('captureKnowledgePoint_${point.id}'),
                    label: Text(point.name),
                    selected: controller.selectedKpIds.contains(point.id),
                    onSelected: controller.isConfirming
                        ? null
                        : (selected) =>
                              controller.setKnowledgePoint(point.id, selected),
                  ),
              ],
            ),
          if (controller.isConfirming) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const ValueKey('confirmImageCaptureButton'),
            onPressed: controller.isConfirming ? null : _confirm,
            icon: const Icon(Icons.check),
            label: const Text('确认并保存'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('rejectImageCaptureButton'),
            onPressed: controller.isConfirming ? null : _reject,
            icon: const Icon(Icons.delete_outline),
            label: const Text('放弃识别结果'),
          ),
        ],
      ),
    );
  }

  Widget _buildCatalogFields(
    ImageCaptureController controller, {
    required bool enabled,
  }) {
    final subjects = [...controller.subjects];
    final subjectId = controller.subjectId;
    return Column(
      children: [
        DropdownButtonFormField<int>(
          key: const ValueKey('captureSubjectField'),
          initialValue: subjectId,
          decoration: const InputDecoration(labelText: '学科'),
          items: [
            for (final subject in subjects)
              DropdownMenuItem(value: subject.id, child: Text(subject.name)),
          ],
          onChanged: enabled ? controller.setSubject : null,
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          key: const ValueKey('captureDifficultyField'),
          initialValue: controller.difficulty,
          decoration: const InputDecoration(labelText: '难度'),
          items: [
            for (var value = 1; value <= 5; value += 1)
              DropdownMenuItem(value: value, child: Text('$value')),
          ],
          onChanged: enabled
              ? (value) => controller.setDifficulty(value ?? 3)
              : null,
        ),
      ],
    );
  }

  void _updateEditors() {
    final recognized = _controller?.recognizedMistake;
    if (recognized == null || recognized.id == _editingMistakeId) {
      return;
    }
    _editingMistakeId = recognized.id;
    _stemController.text = recognized.content.stemText;
    _answerController.text = recognized.content.answer;
    _analysisController.text = recognized.content.analysis;
  }

  void _complete() {
    final onCompleted = widget.onCompleted;
    if (onCompleted != null) {
      onCompleted();
    } else {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _confirm() async {
    final controller = _controller!;
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    final success = await controller.confirmRecognition(
      accepted: true,
      stemText: _stemController.text,
      answer: _answerController.text,
      analysis: _analysisController.text,
    );
    if (mounted && success) {
      _complete();
    }
  }

  Future<void> _reject() async {
    final controller = _controller!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃识别结果？'),
        content: const Text('放弃后这道图片错题将被删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            key: const ValueKey('confirmRejectImageCaptureButton'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('放弃并删除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) {
      return;
    }
    final success = await controller.confirmRecognition(
      accepted: false,
      stemText: _stemController.text,
      answer: _answerController.text,
      analysis: _analysisController.text,
    );
    if (mounted && success) {
      _complete();
    }
  }
}

class _ImagePreview extends StatelessWidget {
  const _ImagePreview({required this.image, this.compact = false});

  final CapturedImage image;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.memory(
            image.bytes,
            key: const ValueKey('capturePreviewImage'),
            height: compact ? 140 : 240,
            width: double.infinity,
            fit: BoxFit.contain,
            gaplessPlayback: true,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          '${image.fileName} · ${(image.bytes.length / 1024).toStringAsFixed(0)} KB'
          ' · ${image.width}×${image.height}',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        message,
        key: const ValueKey('captureNoticeText'),
        style: TextStyle(color: colors.onSecondaryContainer),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        message,
        key: const ValueKey('captureErrorText'),
        style: TextStyle(color: colors.onErrorContainer),
      ),
    );
  }
}
