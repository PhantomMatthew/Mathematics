import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/data/api/api_client.dart';

import 'stub_http_client_adapter.dart';

void main() {
  test('registerPushToken 使用当前 device ID 并处理 204', () async {
    final adapter = StubHttpClientAdapter((request) {
      if (request.uri.path == '/notifications/push-token' &&
          request.options.method == 'PUT') {
        return emptyResponse();
      }
      throw StateError('Unexpected ${request.options.method} ${request.uri}');
    });
    final client = ApiClient(
      baseUrl: 'http://test',
      deviceId: 'device-1',
      dio: Dio()..httpClientAdapter = adapter,
    );

    await client.registerPushToken('android', 'fcm-token');

    final request = adapter.requests.single;
    expect(request.jsonBody, {
      'device_id': 'device-1',
      'platform': 'android',
      'token': 'fcm-token',
    });
  });

  test('unregisterPushToken 使用 DELETE 查询参数并处理 204', () async {
    final adapter = StubHttpClientAdapter((request) {
      if (request.uri.path == '/notifications/push-token' &&
          request.options.method == 'DELETE') {
        return emptyResponse();
      }
      throw StateError('Unexpected ${request.options.method} ${request.uri}');
    });
    final client = ApiClient(
      baseUrl: 'http://test',
      deviceId: 'device-1',
      dio: Dio()..httpClientAdapter = adapter,
    );

    await client.unregisterPushToken('fcm_ios');

    final request = adapter.requests.single;
    expect(request.uri.queryParameters, {
      'device_id': 'device-1',
      'platform': 'fcm_ios',
    });
  });
}
