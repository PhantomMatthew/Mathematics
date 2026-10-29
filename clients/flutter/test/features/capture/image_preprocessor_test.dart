import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:math_mistakes/features/capture/image_capture_service.dart';

void main() {
  test('按图片内容推断 PNG 的 MIME 和扩展名并保留可用原图', () {
    final bytes = img.encodePng(_patternImage(12, 8));

    final captured = ImagePreprocessor().process(
      bytes,
      sourceName: r'folder\题目.data',
    );

    expect(captured.fileExtension, 'png');
    expect(captured.mimeType, 'image/png');
    expect(captured.fileName, '题目.png');
    expect(captured.width, 12);
    expect(captured.height, 8);
    expect(captured.originalByteLength, bytes.length);
    expect(captured.bytes, bytes);
  });

  test('超长边图片会等比缩放并压缩为后端支持的 JPEG', () {
    final bytes = img.encodePng(_patternImage(120, 60));
    final preprocessor = ImagePreprocessor(maxBytes: 4000, maxDimension: 40);

    final captured = preprocessor.process(bytes, sourceName: 'large.png');

    expect(captured.fileExtension, 'jpg');
    expect(captured.mimeType, 'image/jpeg');
    expect(captured.fileName, 'large.jpg');
    expect(captured.width, 40);
    expect(captured.height, 20);
    expect(captured.bytes.length, lessThanOrEqualTo(4000));
    final decoded = img.decodeImage(captured.bytes);
    expect(decoded?.width, 40);
    expect(decoded?.height, 20);
  });

  test('压缩后仍超过大小限制时明确失败', () {
    final bytes = img.encodeJpg(_patternImage(64, 64));

    expect(
      () => ImagePreprocessor(maxBytes: 1).process(bytes),
      throwsA(
        isA<ImageCaptureException>().having(
          (error) => error.message,
          'message',
          contains('大小限制'),
        ),
      ),
    );
  });

  test('空文件和损坏图片会在上传前被拒绝', () {
    final preprocessor = ImagePreprocessor();

    expect(
      () => preprocessor.process(Uint8List(0)),
      throwsA(isA<ImageCaptureException>()),
    );
    expect(
      () => preprocessor.process(Uint8List.fromList([1, 2, 3, 4])),
      throwsA(isA<ImageCaptureException>()),
    );
  });
}

img.Image _patternImage(int width, int height) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y += 1) {
    for (var x = 0; x < width; x += 1) {
      image.setPixelRgb(x, y, (x * 37) % 256, (y * 53) % 256, (x + y) % 256);
    }
  }
  return image;
}
