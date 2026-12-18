import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';

void main() {
  test('Linux 桌面仅开放文件导入并在上传前拒绝相机来源', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final service = PlatformImageCaptureService();

    expect(service.supportedSources, {ImageCaptureSource.file});
    await expectLater(
      service.capture(ImageCaptureSource.camera),
      throwsA(
        isA<ImageCaptureException>().having(
          (error) => error.message,
          'message',
          '当前平台不支持这种图片录入方式',
        ),
      ),
    );
  });
}
