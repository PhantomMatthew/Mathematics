import 'package:math_mistakes/core/models/json_utils.dart';

class ApiHttpException implements Exception {
  const ApiHttpException(
    this.statusCode,
    this.code,
    this.message, {
    this.requestId = '',
    this.retryAfterS,
  });

  final int statusCode;
  final String code;
  final String message;
  final String requestId;

  /// Seconds the server asks the client to wait (error body or Retry-After).
  final int? retryAfterS;

  int get status => statusCode;

  @override
  String toString() => 'HTTP $statusCode $code: $message';
}

class StsUploadHostNotAllowedException implements Exception {
  const StsUploadHostNotAllowedException(this.host);

  final String host;

  @override
  String toString() => 'STS upload host not in allowlist: $host';
}

class StsCredential {
  const StsCredential({this.method = 'PUT', this.url = ''});

  factory StsCredential.fromJson(JsonObject json) {
    return StsCredential(
      method: jsonString(json, 'method', 'PUT'),
      url: jsonString(json, 'url'),
    );
  }

  final String method;
  final String url;
}

class StsResponse {
  const StsResponse({
    this.endpoint = '',
    this.bucket = '',
    this.objectKey = '',
    this.credential = const StsCredential(),
    this.expiresAt,
    this.maxBytes = 0,
    this.contentType = '',
  });

  factory StsResponse.fromJson(JsonObject json) {
    return StsResponse(
      endpoint: jsonString(json, 'endpoint'),
      bucket: jsonString(json, 'bucket'),
      objectKey: jsonString(json, 'object_key'),
      credential: StsCredential.fromJson(asJsonObject(json['credential'])),
      expiresAt: parseRfc3339(json['expires_at']),
      maxBytes: jsonInt(json, 'max_bytes'),
      contentType: jsonString(json, 'content_type'),
    );
  }

  final String endpoint;
  final String bucket;
  final String objectKey;
  final StsCredential credential;
  final DateTime? expiresAt;

  /// Upload size limit and required Content-Type; 0 / empty when not provided.
  final int maxBytes;
  final String contentType;
}
