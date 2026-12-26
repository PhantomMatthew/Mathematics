import 'dart:convert';

String? notebookAccountFromToken(String token) {
  try {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    final claims =
        jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))))
            as Map;
    final account = claims['sub'] as String?;
    return account != null && RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(account)
        ? account
        : null;
  } catch (_) {
    return null;
  }
}

abstract interface class NotebookApi {
  String get notebookEnvironment;
  String get deviceId;
  Future<Map<String, dynamic>> notebookRequest(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    String? expectedScope,
  });
}
