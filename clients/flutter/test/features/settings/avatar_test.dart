import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';
import 'package:math_mistakes/shared/error_message.dart';

import '../test_doubles.dart';

const _sts = StsResponse(
  objectKey: 'avatars/user-1/abc.jpg',
  credential: StsCredential(url: 'https://upload.test/avatar'),
  maxBytes: 1048576,
  contentType: 'image/jpeg',
);

CapturedImage _bigPng() {
  final image = img.Image(width: 2000, height: 1500);
  for (final p in image) {
    p
      ..r = (p.x * 7) % 256
      ..g = (p.y * 13) % 256
      ..b = (p.x * p.y) % 256;
  }
  final bytes = img.encodePng(image);
  return CapturedImage(
    bytes: bytes,
    fileName: 'big.png',
    fileExtension: 'png',
    mimeType: 'image/png',
    width: 2000,
    height: 1500,
    originalByteLength: bytes.length,
  );
}

void main() {
  group('uploadAvatar', () {
    test('STS(avatar) → PUT 用返回的 content_type → PATCH avatar_key', () async {
      final harness = AppWidgetHarness()..api.stsResponse = _sts;
      final fractions = <double>[];
      final user = await harness.repository.uploadAvatar(
        testCapturedImage(),
        onProgress: fractions.add,
      );
      expect(harness.api.lastStsPurpose, 'avatar');
      expect(harness.api.lastStsFileExt, 'jpg');
      expect(harness.api.lastUploadUrl, 'https://upload.test/avatar');
      expect(harness.api.lastUploadContentType, 'image/jpeg');
      expect(harness.api.lastProfileUpdate, {
        'nickname': null,
        'grade': null,
        'avatar_key': 'avatars/user-1/abc.jpg',
      });
      expect(user.avatarKey, 'avatars/user-1/abc.jpg');
      expect(fractions, [1.0]);
      expect(harness.repository.currentUser?.avatarKey, user.avatarKey);
    });

    test('大图先缩放到最长边 512 且 ≤1MB', () async {
      final harness = AppWidgetHarness()..api.stsResponse = _sts;
      await harness.repository.uploadAvatar(_bigPng());
      final bytes = harness.api.lastUploadBytes!;
      final decoded = img.decodeImage(Uint8List.fromList(bytes))!;
      expect(decoded.width, lessThanOrEqualTo(avatarMaxDimension));
      expect(decoded.height, lessThanOrEqualTo(avatarMaxDimension));
      expect(bytes.length, lessThanOrEqualTo(avatarMaxBytes));
    });

    test('损坏图片不请求 STS；凭证不完整不上传', () async {
      final harness = AppWidgetHarness();
      final broken = CapturedImage(
        bytes: Uint8List.fromList([1, 2, 3, 4]),
        fileName: 'x.jpg',
        fileExtension: 'jpg',
        mimeType: 'image/jpeg',
        width: 1,
        height: 1,
        originalByteLength: 4,
      );
      await expectLater(
        harness.repository.uploadAvatar(broken),
        throwsA(isA<AvatarException>()),
      );
      expect(harness.api.requestStsCalls, 0);

      harness.api.stsResponse = const StsResponse();
      await expectLater(
        harness.repository.uploadAvatar(testCapturedImage()),
        throwsA(isA<AvatarException>()),
      );
      expect(harness.api.uploadCalls, 0);
    });

    test('PUT 失败时不绑定头像；clearAvatar 发送空 key', () async {
      final harness = AppWidgetHarness()..api.stsResponse = _sts;
      harness.api.uploadError = const ApiHttpException(503, 'X', 'down');
      await expectLater(
        harness.repository.uploadAvatar(testCapturedImage()),
        throwsA(isA<ApiHttpException>()),
      );
      expect(harness.api.lastProfileUpdate, isNull);

      await harness.repository.clearAvatar();
      expect(harness.api.lastProfileUpdate?['avatar_key'], '');
    });
  });

  test('头像错误码与重新加入冷却提示', () {
    expect(
      friendlyErrorMessage(const ApiHttpException(400, 'AVATAR_BAD_TYPE', 'x')),
      contains('JPG'),
    );
    expect(
      friendlyErrorMessage(const ApiHttpException(400, 'AVATAR_TOO_LARGE', '')),
      contains('1MB'),
    );
    expect(
      friendlyErrorMessage(
        const ApiHttpException(409, 'REJOIN_COOLDOWN', '', retryAfterS: 172800),
      ),
      '退出后需等待约 2 天才能重新加入',
    );
    expect(rejoinCooldownMessage(null), contains('一段时间'));
    expect(rejoinCooldownMessage(7200), contains('2 小时'));
  });

  testWidgets('资料页：选择、上传、清除头像并展示错误', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final harness = AppWidgetHarness()..api.stsResponse = _sts;
    final capture = FakeImageCaptureService()
      ..results.addAll([testCapturedImage(), testCapturedImage()]);
    await tester.pumpWidget(
      MathApp(repository: harness.repository, imageCaptureService: capture),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('profileTile')));
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('默认头像'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('profileAvatarRemoveButton')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('profileAvatarPickButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('avatarSource_gallery')));
    await tester.pumpAndSettle();
    expect(capture.calls, [ImageCaptureSource.gallery]);
    expect(find.text('头像已更新'), findsOneWidget);
    expect(find.bySemanticsLabel('用户头像'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('profileAvatarRemoveButton')),
      findsOneWidget,
    );

    harness.api.uploadError = const ApiHttpException(
      400,
      'AVATAR_TOO_LARGE',
      '',
    );
    await tester.tap(find.byKey(const ValueKey('profileAvatarPickButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('avatarSource_gallery')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('profileAvatarError')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('profileAvatarRemoveButton')));
    await tester.pumpAndSettle();
    expect(harness.api.lastProfileUpdate?['avatar_key'], '');
    expect(find.bySemanticsLabel('默认头像'), findsOneWidget);
  });
}
