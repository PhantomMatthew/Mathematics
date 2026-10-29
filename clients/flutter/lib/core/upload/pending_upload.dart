enum PendingUploadState {
  queued('QUEUED', '待上传'),
  uploading('UPLOADING', '上传中'),
  failed('FAILED', '失败可重试');

  const PendingUploadState(this.wire, this.label);

  final String wire;
  final String label;

  static PendingUploadState parse(String value) {
    return PendingUploadState.values.firstWhere(
      (state) => state.wire == value,
      orElse: () => PendingUploadState.queued,
    );
  }
}

/// A locally captured image waiting to be uploaded. [id] doubles as the
/// mistake id, which keeps the final mistake creation idempotent.
class PendingUpload {
  const PendingUpload({
    required this.id,
    required this.subjectId,
    required this.difficulty,
    required this.filePath,
    required this.fileName,
    required this.fileExtension,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.byteLength,
    required this.createdAt,
    required this.updatedAt,
    this.state = PendingUploadState.queued,
    this.objectKey = '',
    this.uploadUrl = '',
    this.uploadExpiresAt,
    this.objectUploaded = false,
    this.attempts = 0,
    this.nextAttemptAt,
    this.lastError = '',
  });

  final String id;
  final int subjectId;
  final int difficulty;
  final String filePath;
  final String fileName;
  final String fileExtension;
  final String mimeType;
  final int width;
  final int height;
  final int byteLength;
  final DateTime createdAt;
  final DateTime updatedAt;
  final PendingUploadState state;
  final String objectKey;
  final String uploadUrl;
  final DateTime? uploadExpiresAt;

  /// True once the PUT to object storage succeeded for [objectKey].
  final bool objectUploaded;
  final int attempts;
  final DateTime? nextAttemptAt;
  final String lastError;

  bool get hasCredential => objectKey.isNotEmpty && uploadUrl.isNotEmpty;

  bool credentialExpired(DateTime now, {Duration skew = Duration.zero}) {
    final expiresAt = uploadExpiresAt;
    return expiresAt != null && !expiresAt.isAfter(now.add(skew));
  }

  PendingUpload copyWith({
    PendingUploadState? state,
    String? objectKey,
    String? uploadUrl,
    DateTime? uploadExpiresAt,
    bool clearUploadExpiresAt = false,
    bool? objectUploaded,
    int? attempts,
    DateTime? nextAttemptAt,
    bool clearNextAttemptAt = false,
    String? lastError,
    DateTime? updatedAt,
  }) {
    return PendingUpload(
      id: id,
      subjectId: subjectId,
      difficulty: difficulty,
      filePath: filePath,
      fileName: fileName,
      fileExtension: fileExtension,
      mimeType: mimeType,
      width: width,
      height: height,
      byteLength: byteLength,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      state: state ?? this.state,
      objectKey: objectKey ?? this.objectKey,
      uploadUrl: uploadUrl ?? this.uploadUrl,
      uploadExpiresAt: clearUploadExpiresAt
          ? null
          : uploadExpiresAt ?? this.uploadExpiresAt,
      objectUploaded: objectUploaded ?? this.objectUploaded,
      attempts: attempts ?? this.attempts,
      nextAttemptAt: clearNextAttemptAt
          ? null
          : nextAttemptAt ?? this.nextAttemptAt,
      lastError: lastError ?? this.lastError,
    );
  }
}
