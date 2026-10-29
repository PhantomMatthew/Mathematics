import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:math_mistakes/core/models/captured_image.dart';

export 'package:math_mistakes/core/models/captured_image.dart';

enum ImageCaptureSource { camera, gallery, file }

class ImageCaptureException implements Exception {
  const ImageCaptureException(this.message);

  final String message;

  @override
  String toString() => message;
}

abstract interface class ImageCaptureService {
  Set<ImageCaptureSource> get supportedSources;

  Future<CapturedImage?> capture(ImageCaptureSource source);
}

class ImagePreprocessor {
  ImagePreprocessor({
    this.maxBytes = 10 * 1024 * 1024,
    this.maxDimension = 2048,
    this.jpegQuality = 85,
  }) {
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'Must be positive.');
    }
    if (maxDimension <= 0) {
      throw ArgumentError.value(
        maxDimension,
        'maxDimension',
        'Must be positive.',
      );
    }
    if (jpegQuality < 1 || jpegQuality > 100) {
      throw ArgumentError.value(
        jpegQuality,
        'jpegQuality',
        'Must be from 1 to 100.',
      );
    }
  }

  final int maxBytes;
  final int maxDimension;
  final int jpegQuality;

  CapturedImage process(List<int> bytes, {String sourceName = 'mistake'}) {
    if (bytes.isEmpty) {
      throw const ImageCaptureException('图片为空，请重新选择');
    }
    final input = Uint8List.fromList(bytes);
    final img.Image? decoded;
    try {
      decoded = img.decodeImage(input);
    } catch (_) {
      throw const ImageCaptureException('图片已损坏或格式不受支持');
    }
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      throw const ImageCaptureException('无法解码图片，请换一张图片');
    }

    final format = _inferFormat(input);
    final needsResize =
        decoded.width > maxDimension || decoded.height > maxDimension;
    if (!needsResize && input.length <= maxBytes && format != null) {
      return _captured(
        input,
        sourceName,
        format,
        decoded.width,
        decoded.height,
        input.length,
      );
    }

    var output = decoded;
    if (needsResize) {
      output = decoded.width >= decoded.height
          ? img.copyResize(
              decoded,
              width: maxDimension,
              interpolation: img.Interpolation.average,
            )
          : img.copyResize(
              decoded,
              height: maxDimension,
              interpolation: img.Interpolation.average,
            );
    }

    final qualities = <int>{
      jpegQuality,
      70,
      55,
      40,
    }.where((quality) => quality <= jpegQuality);
    for (final quality in qualities) {
      final encoded = Uint8List.fromList(
        img.encodeJpg(output, quality: quality),
      );
      if (encoded.length <= maxBytes) {
        return _captured(
          encoded,
          sourceName,
          _jpegFormat,
          output.width,
          output.height,
          input.length,
        );
      }
    }
    throw const ImageCaptureException('图片压缩后仍超过大小限制，请换一张图片');
  }

  CapturedImage _captured(
    Uint8List bytes,
    String sourceName,
    _ImageFormat format,
    int width,
    int height,
    int originalByteLength,
  ) {
    final originalName = sourceName.split(RegExp(r'[\\/]')).last.trim();
    final withoutExtension = originalName.contains('.')
        ? originalName.substring(0, originalName.lastIndexOf('.'))
        : originalName;
    final baseName = withoutExtension.isEmpty ? 'mistake' : withoutExtension;
    return CapturedImage(
      bytes: bytes,
      fileName: '$baseName.${format.extension}',
      fileExtension: format.extension,
      mimeType: format.mimeType,
      width: width,
      height: height,
      originalByteLength: originalByteLength,
    );
  }

  static _ImageFormat? _inferFormat(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[2] == 0xff) {
      return _jpegFormat;
    }
    const pngSignature = <int>[137, 80, 78, 71, 13, 10, 26, 10];
    if (bytes.length >= pngSignature.length) {
      var matches = true;
      for (var index = 0; index < pngSignature.length; index += 1) {
        if (bytes[index] != pngSignature[index]) {
          matches = false;
          break;
        }
      }
      if (matches) {
        return _pngFormat;
      }
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return _webpFormat;
    }
    return null;
  }
}

class PlatformImageCaptureService implements ImageCaptureService {
  PlatformImageCaptureService({
    ImagePicker? picker,
    ImagePreprocessor? preprocessor,
  }) : _picker = picker ?? ImagePicker(),
       _preprocessor = preprocessor ?? ImagePreprocessor();

  final ImagePicker _picker;
  final ImagePreprocessor _preprocessor;

  @override
  Set<ImageCaptureSource> get supportedSources {
    return switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS => const {
        ImageCaptureSource.camera,
        ImageCaptureSource.gallery,
      },
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => const {ImageCaptureSource.file},
      TargetPlatform.fuchsia => const {},
    };
  }

  @override
  Future<CapturedImage?> capture(ImageCaptureSource source) async {
    if (!supportedSources.contains(source)) {
      throw const ImageCaptureException('当前平台不支持这种图片录入方式');
    }
    if (source == ImageCaptureSource.camera ||
        source == ImageCaptureSource.gallery) {
      final picked = await _picker.pickImage(
        source: source == ImageCaptureSource.camera
            ? ImageSource.camera
            : ImageSource.gallery,
      );
      if (picked == null) {
        return null;
      }
      return _preprocessor.process(
        await picked.readAsBytes(),
        sourceName: picked.name,
      );
    }

    final picked = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '图片',
          extensions: ['jpg', 'jpeg', 'png', 'webp'],
          uniformTypeIdentifiers: ['public.image'],
          mimeTypes: ['image/jpeg', 'image/png', 'image/webp'],
        ),
      ],
    );
    if (picked == null) {
      return null;
    }
    return _preprocessor.process(
      await picked.readAsBytes(),
      sourceName: picked.name,
    );
  }
}

class _ImageFormat {
  const _ImageFormat(this.extension, this.mimeType);

  final String extension;
  final String mimeType;
}

const _jpegFormat = _ImageFormat('jpg', 'image/jpeg');
const _pngFormat = _ImageFormat('png', 'image/png');
const _webpFormat = _ImageFormat('webp', 'image/webp');
