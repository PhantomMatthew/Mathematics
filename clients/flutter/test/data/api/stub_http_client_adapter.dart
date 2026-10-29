import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

class StubRequest {
  const StubRequest(this.options, this.bodyBytes);

  final RequestOptions options;
  final List<int> bodyBytes;

  Uri get uri => options.uri;

  Map<String, dynamic> get jsonBody {
    return jsonDecode(utf8.decode(bodyBytes)) as Map<String, dynamic>;
  }

  String? header(String name) {
    for (final entry in options.headers.entries) {
      if (entry.key.toLowerCase() == name.toLowerCase()) {
        return entry.value?.toString();
      }
    }
    return null;
  }
}

typedef StubHandler = FutureOr<ResponseBody> Function(StubRequest request);

class StubHttpClientAdapter implements HttpClientAdapter {
  StubHttpClientAdapter(this.handler);

  final StubHandler handler;
  final List<StubRequest> requests = <StubRequest>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = BytesBuilder(copy: false);
    if (requestStream != null) {
      await for (final chunk in requestStream) {
        body.add(chunk);
      }
    }
    final request = StubRequest(options, body.takeBytes());
    requests.add(request);
    return await handler(request);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody jsonResponse(
  Object body, {
  int status = 200,
  Map<String, List<String>> headers = const <String, List<String>>{},
}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: <String, List<String>>{
      Headers.contentTypeHeader: <String>[Headers.jsonContentType],
      ...headers,
    },
  );
}

ResponseBody emptyResponse({int status = 204}) {
  return ResponseBody.fromString('', status);
}
