import 'package:flutter/material.dart';
import 'package:math_mistakes/core/upload/pending_upload.dart';

/// Status label plus retry/cancel actions for a queued image upload.
class PendingUploadStatus extends StatelessWidget {
  const PendingUploadStatus({
    super.key,
    required this.upload,
    required this.onRetry,
    required this.onCancel,
    this.compact = false,
  });

  final PendingUpload upload;
  final VoidCallback onRetry;
  final VoidCallback onCancel;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final failed = upload.state == PendingUploadState.failed;
    final uploading = upload.state == PendingUploadState.uploading;
    final label = upload.state.label;
    final color = failed ? scheme.error : scheme.primary;
    return Semantics(
      label: '图片上传状态：$label',
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (uploading)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Icon(
                  failed ? Icons.error_outline : Icons.schedule,
                  size: 16,
                  color: color,
                ),
              Text(
                label,
                key: ValueKey('pendingUploadStatus_${upload.id}'),
                style: TextStyle(color: color, fontWeight: FontWeight.w600),
              ),
              if (!compact || failed) ...[
                if (!uploading)
                  TextButton.icon(
                    key: ValueKey('retryPendingUpload_${upload.id}'),
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: Text(failed ? '重试' : '立即上传'),
                  ),
                TextButton.icon(
                  key: ValueKey('cancelPendingUpload_${upload.id}'),
                  onPressed: onCancel,
                  icon: const Icon(Icons.close, size: 18),
                  label: const Text('取消上传'),
                ),
              ],
            ],
          ),
          if (upload.lastError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                upload.lastError,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}
