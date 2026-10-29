import 'dart:io';

abstract final class Environment {
  static const String _definedBaseUrl = String.fromEnvironment(
    'MISTAKE_BASE_URL',
  );

  static String get mistakeBaseUrl {
    if (_definedBaseUrl.isNotEmpty) {
      return _definedBaseUrl;
    }
    return Platform.isAndroid
        ? 'http://10.0.2.2:9080'
        : 'http://localhost:9080';
  }
}
