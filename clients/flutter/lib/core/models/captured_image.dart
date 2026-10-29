import 'dart:typed_data';

class CapturedImage {
  const CapturedImage({
    required this.bytes,
    required this.fileName,
    required this.fileExtension,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.originalByteLength,
  });

  final Uint8List bytes;
  final String fileName;
  final String fileExtension;
  final String mimeType;
  final int width;
  final int height;
  final int originalByteLength;
}
