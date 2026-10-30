import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/auth.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/sync.dart';
import 'package:math_mistakes/core/sync/sync_api.dart';
import 'package:math_mistakes/data/api/api_client.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/api/catalog_etag_store.dart';
import 'package:math_mistakes/data/auth/token_store.dart';

import 'stub_http_client_adapter.dart';

const _oldTokens = TokenPair(
  accessToken: 'old_access',
  refreshToken: 'old_refresh',
);

Map<String, dynamic> _mistakeJson(String id) => <String, dynamic>{
  'id': id,
  'subject_id': 1,
  'content': <String, dynamic>{'stem_text': '1 + 1 = ?'},
  'ocr_status': 'DONE',
};

Map<String, dynamic> _newTokenJson() => <String, dynamic>{
  'access_token': 'new_access',
  'access_token_ttl_s': 1800,
  'refresh_token': 'new_refresh',
  'refresh_token_ttl_s': 3600,
};

ApiClient _client(
  StubHttpClientAdapter adapter, {
  TokenStore? tokenStore,
  CatalogEtagStore? catalogEtagStore,
  List<Duration>? sleeps,
  Set<String> allowedUploadHosts = const <String>{},
  SessionInvalidatedCallback? onSessionInvalidated,
}) {
  final dio = Dio()..httpClientAdapter = adapter;
  return ApiClient(
    baseUrl: 'http://test',
    deviceId: 'device-1',
    tokenStore: tokenStore,
    catalogEtagStore: catalogEtagStore,
    dio: dio,
    allowedUploadHosts: allowedUploadHosts,
    onSessionInvalidated: onSessionInvalidated,
    sleeper: (delay) async => sleeps?.add(delay),
    randomDouble: () => 0.5,
    now: () => DateTime.utc(2026, 10, 16, 12),
  );
}

void main() {
  group('authentication', () {
    test(
      'learner preview is public and acceptance reuses secure token lifecycle',
      () async {
        final store = MemoryTokenStore();
        final adapter = StubHttpClientAdapter((request) {
          expect(request.header('Authorization'), isNull);
          if (request.uri.path.endsWith('/preview')) {
            expect(request.jsonBody, {'code': 'one-use'});
            return jsonResponse({
              'child_id': 'learner',
              'requested_scopes': ['read_summary'],
              'expires_at': '2026-10-30T00:00:00Z',
            });
          }
          expect(request.uri.path, '/auth/learner/handoff/accept');
          expect(request.jsonBody['password'], 'a-private-password');
          expect(request.jsonBody['device_id'], 'device-1');
          expect(request.jsonBody['granted_scopes'], ['read_summary']);
          return jsonResponse(_newTokenJson());
        });
        final api = _client(adapter, tokenStore: store);
        expect(
          (await api.previewLearnerHandoff('one-use'))['child_id'],
          'learner',
        );
        expect(await store.load(), isNull);
        await api.learnerLogin({
          'code': 'one-use',
          'username': 'learner_one',
          'password': 'a-private-password',
          'confirmed': true,
          'granted_scopes': ['read_summary'],
        });
        expect((await store.load())!.refreshToken, 'new_refresh');
        await api.clearLocalCredentials();
        expect(await store.load(), isNull);
      },
    );
    test('401 refresh rotates tokens and retries once', () async {
      final store = MemoryTokenStore(_oldTokens);
      final seenAuth = <String?>[];
      var refreshCalls = 0;
      final adapter = StubHttpClientAdapter((request) {
        if (request.uri.path == '/auth/refresh') {
          refreshCalls += 1;
          expect(request.jsonBody, <String, dynamic>{
            'refresh_token': 'old_refresh',
          });
          expect(request.header('Authorization'), isNull);
          return jsonResponse(_newTokenJson());
        }
        seenAuth.add(request.header('Authorization'));
        if (request.header('Authorization') == 'Bearer new_access') {
          return jsonResponse(_mistakeJson('m1'));
        }
        return jsonResponse(<String, dynamic>{
          'code': 'TOKEN_EXPIRED',
          'message': 'expired',
        }, status: 401);
      });
      final client = _client(adapter, tokenStore: store);

      final mistake = await client.getMistake('m1');

      expect(mistake.id, 'm1');
      expect(refreshCalls, 1);
      expect(seenAuth, <String?>['Bearer old_access', 'Bearer new_access']);
      final persisted = await store.load();
      expect(persisted!.accessToken, 'new_access');
      expect(persisted.refreshToken, 'new_refresh');
      expect(persisted.savedAtEpochSec, greaterThan(0));
      for (final request in adapter.requests) {
        expect(request.header('X-Protocol-Version'), '1');
        expect(request.header('X-Device-Id'), 'device-1');
      }
    });

    test('concurrent 401 responses share one refresh future', () async {
      final store = MemoryTokenStore(_oldTokens);
      final refreshStarted = Completer<void>();
      final releaseRefresh = Completer<void>();
      var refreshCalls = 0;
      final adapter = StubHttpClientAdapter((request) async {
        if (request.uri.path == '/auth/refresh') {
          refreshCalls += 1;
          if (!refreshStarted.isCompleted) {
            refreshStarted.complete();
          }
          await releaseRefresh.future;
          return jsonResponse(_newTokenJson());
        }
        if (request.header('Authorization') == 'Bearer new_access') {
          return jsonResponse(_mistakeJson(request.uri.pathSegments.last));
        }
        return jsonResponse(<String, dynamic>{
          'code': 'TOKEN_EXPIRED',
          'message': 'expired',
        }, status: 401);
      });
      final client = _client(adapter, tokenStore: store);

      final first = client.getMistake('m1');
      final second = client.getMistake('m2');
      await refreshStarted.future;
      await Future<void>.delayed(Duration.zero);
      releaseRefresh.complete();
      final mistakes = await Future.wait(<Future<Mistake>>[first, second]);

      expect(mistakes.map((mistake) => mistake.id), <String>['m1', 'm2']);
      expect(refreshCalls, 1);
      expect((await store.load())!.refreshToken, 'new_refresh');
    });

    test('refresh rejection invalidates the session', () async {
      final store = MemoryTokenStore(_oldTokens);
      var invalidated = 0;
      var refreshCalls = 0;
      final adapter = StubHttpClientAdapter((request) {
        if (request.uri.path == '/auth/refresh') {
          refreshCalls += 1;
          return jsonResponse(<String, dynamic>{
            'code': 'TOKEN_EXPIRED',
            'message': 'refresh revoked',
          }, status: 401);
        }
        return jsonResponse(<String, dynamic>{
          'code': 'TOKEN_EXPIRED',
          'message': 'expired',
        }, status: 401);
      });
      final client = _client(
        adapter,
        tokenStore: store,
        onSessionInvalidated: () => invalidated += 1,
      );

      await expectLater(
        client.getMistake('m1'),
        throwsA(
          isA<ApiHttpException>()
              .having((error) => error.statusCode, 'statusCode', 401)
              .having((error) => error.message, 'message', 'refresh revoked'),
        ),
      );

      expect(refreshCalls, 1);
      expect(await store.load(), isNull);
      expect(await client.currentTokens(), isNull);
      expect(invalidated, 1);
      expect(
        adapter.requests.where((request) => request.uri.path == '/mistakes/m1'),
        hasLength(1),
      );
    });

    test('SMS and login follow the public auth contract', () async {
      final adapter = StubHttpClientAdapter((request) {
        if (request.uri.path == '/auth/sms-code') {
          return emptyResponse();
        }
        return jsonResponse(_newTokenJson());
      });
      final store = MemoryTokenStore();
      final client = _client(adapter, tokenStore: store);

      await client.requestSmsCode('13800138000');
      final tokens = await client.login(
        '13800138000',
        '123456',
        confirmRestore: true,
      );

      expect(adapter.requests[0].jsonBody, <String, dynamic>{
        'phone': '13800138000',
      });
      expect(adapter.requests[1].jsonBody, <String, dynamic>{
        'phone': '13800138000',
        'code': '123456',
        'device_id': 'device-1',
        'confirm_restore': true,
      });
      expect(adapter.requests[0].header('Authorization'), isNull);
      expect(adapter.requests[1].header('Authorization'), isNull);
      expect(tokens.refreshToken, 'new_refresh');
      expect((await store.load())!.accessToken, 'new_access');
    });

    test(
      'delete account authenticates without logout or early token cleanup',
      () async {
        for (final status in [204, 503, 401]) {
          final store = MemoryTokenStore(_oldTokens);
          final etags = MemoryCatalogEtagStore('"catalog-v12"');
          final adapter = StubHttpClientAdapter(
            (_) => status == 204
                ? emptyResponse()
                : jsonResponse({
                    'code': 'UNAVAILABLE',
                    'message': 'retry',
                  }, status: status),
          );
          final client = _client(
            adapter,
            tokenStore: store,
            catalogEtagStore: etags,
          );
          if (status == 204) {
            await client.deleteAccount();
          } else {
            await expectLater(
              client.deleteAccount(),
              throwsA(isA<ApiHttpException>()),
            );
          }
          expect(adapter.requests, hasLength(1));
          expect(adapter.requests.single.uri.path, '/users/me');
          expect(adapter.requests.single.options.method, 'DELETE');
          expect(adapter.requests.single.header('Authorization'), isNotNull);
          expect((await store.load())!.accessToken, _oldTokens.accessToken);
          expect(await etags.load(), '"catalog-v12"');
        }
      },
    );

    test('profile get and patch use /users/me', () async {
      final adapter = StubHttpClientAdapter(
        (_) => jsonResponse({'id': 'u1', 'nickname': 'A', 'grade': 9}),
      );
      final client = _client(adapter, tokenStore: MemoryTokenStore(_oldTokens));
      expect((await client.getProfile()).nickname, 'A');
      final user = await client.updateProfile(nickname: 'A', grade: 9);
      expect(user.grade, 9);
      final patch = adapter.requests.last;
      expect(patch.options.method, 'PATCH');
      expect(patch.uri.path, '/users/me');
    });

    test('logout clears token and catalog ETag but keeps device ID', () async {
      final store = MemoryTokenStore(_oldTokens);
      final etags = MemoryCatalogEtagStore('"catalog-v12"');
      final adapter = StubHttpClientAdapter((request) => emptyResponse());
      final client = _client(
        adapter,
        tokenStore: store,
        catalogEtagStore: etags,
      );

      await client.logout();

      expect(adapter.requests.single.uri.path, '/auth/logout');
      expect(
        adapter.requests.single.header('Authorization'),
        'Bearer old_access',
      );
      expect(await store.load(), isNull);
      expect(await client.currentTokens(), isNull);
      expect(await etags.load(), isNull);
      expect(client.deviceId, 'device-1');
    });

    test(
      'reloadTokens observes external changes and clears cached credentials',
      () async {
        final store = MemoryTokenStore(_oldTokens);
        final etags = MemoryCatalogEtagStore('"catalog-v1"');
        final adapter = StubHttpClientAdapter(
          (request) => throw StateError('Unexpected request'),
        );
        final client = _client(
          adapter,
          tokenStore: store,
          catalogEtagStore: etags,
        );

        expect((await client.reloadTokens())?.accessToken, 'old_access');
        await store.save(
          const TokenPair(
            accessToken: 'external_access',
            refreshToken: 'external_refresh',
          ),
        );
        expect((await client.reloadTokens())?.accessToken, 'external_access');

        await client.clearLocalCredentials();

        expect(await client.currentTokens(), isNull);
        expect(await store.load(), isNull);
        expect(await etags.load(), isNull);
        expect(adapter.requests, isEmpty);
      },
    );
  });

  group('retry and sync errors', () {
    test('4xx is not retried', () async {
      final sleeps = <Duration>[];
      final adapter = StubHttpClientAdapter(
        (request) => jsonResponse(<String, dynamic>{
          'code': 'BAD_REQUEST',
          'message': 'bad id',
        }, status: 400),
      );
      final client = _client(adapter, sleeps: sleeps);

      await expectLater(
        client.getMistake('bad'),
        throwsA(
          isA<ApiHttpException>()
              .having((error) => error.statusCode, 'statusCode', 400)
              .having((error) => error.code, 'code', 'BAD_REQUEST'),
        ),
      );
      expect(adapter.requests, hasLength(1));
      expect(sleeps, isEmpty);
    });

    test('429 honors Retry-After using injected sleeper', () async {
      final sleeps = <Duration>[];
      var calls = 0;
      final adapter = StubHttpClientAdapter((request) {
        calls += 1;
        if (calls == 1) {
          return jsonResponse(
            <String, dynamic>{'code': 'RATE_LIMITED', 'message': 'slow down'},
            status: 429,
            headers: <String, List<String>>{
              'Retry-After': <String>['7'],
            },
          );
        }
        return jsonResponse(_mistakeJson('m1'));
      });
      final client = _client(adapter, sleeps: sleeps);

      await client.getMistake('m1');

      expect(calls, 2);
      expect(sleeps, <Duration>[const Duration(seconds: 7)]);
    });

    test('5xx uses exponential backoff with deterministic jitter', () async {
      final sleeps = <Duration>[];
      var calls = 0;
      final adapter = StubHttpClientAdapter((request) {
        calls += 1;
        if (calls <= 2) {
          return jsonResponse(<String, dynamic>{
            'code': 'UNAVAILABLE',
            'message': 'down',
          }, status: 503);
        }
        return jsonResponse(_mistakeJson('m1'));
      });
      final client = _client(adapter, sleeps: sleeps);

      await client.getMistake('m1');

      expect(calls, 3);
      expect(sleeps, <Duration>[
        const Duration(seconds: 1),
        const Duration(seconds: 2),
      ]);
    });

    test('410 maps to the shared CursorExpiredException', () async {
      final adapter = StubHttpClientAdapter(
        (request) => jsonResponse(<String, dynamic>{
          'code': 'CURSOR_EXPIRED',
          'message': 'cursor too old',
          'min_available_seq': 88420,
        }, status: 410),
      );
      final client = _client(adapter);

      await expectLater(
        client.pull(SyncScopes.userData, 100, 500),
        throwsA(
          isA<CursorExpiredException>()
              .having((error) => error.scope, 'scope', SyncScopes.userData)
              .having(
                (error) => error.minAvailableSeq,
                'minAvailableSeq',
                88420,
              ),
        ),
      );
      expect(adapter.requests, hasLength(1));
    });

    test('catalog ETag survives restart, 304, and clear', () async {
      final etags = MemoryCatalogEtagStore();
      var calls = 0;
      final adapter = StubHttpClientAdapter((request) {
        calls += 1;
        if (calls == 1) {
          return jsonResponse(
            <String, dynamic>{
              'scope': 'catalog',
              'changes': <dynamic>[],
              'next_cursor': 12,
              'has_more': false,
            },
            headers: <String, List<String>>{
              'ETag': <String>['"catalog-v12"'],
            },
          );
        }
        if (calls == 2) {
          return emptyResponse(status: 304);
        }
        return jsonResponse(
          <String, dynamic>{
            'scope': 'catalog',
            'changes': <dynamic>[],
            'next_cursor': 13,
            'has_more': false,
          },
          headers: <String, List<String>>{
            'ETag': <String>['"catalog-v13"'],
          },
        );
      });
      final firstClient = _client(adapter, catalogEtagStore: etags);

      final first = await firstClient.pull(SyncScopes.catalog, 0, 500);
      expect(first.nextCursor, 12);
      expect(adapter.requests[0].uri.queryParameters['version'], '0');
      expect(
        adapter.requests[0].uri.queryParameters,
        isNot(contains('cursor')),
      );
      expect(await etags.load(), '"catalog-v12"');

      final restartedClient = _client(adapter, catalogEtagStore: etags);
      final second = await restartedClient.pull(SyncScopes.catalog, 12, 500);
      expect(second.nextCursor, 12);
      expect(second.changes, isEmpty);
      expect(adapter.requests[1].header('If-None-Match'), '"catalog-v12"');

      await restartedClient.clearCatalogEtag();
      expect(await etags.load(), isNull);
      final third = await restartedClient.pull(SyncScopes.catalog, 0, 500);
      expect(third.nextCursor, 13);
      expect(adapter.requests[2].header('If-None-Match'), isNull);
      expect(await etags.load(), '"catalog-v13"');
    });

    test('CancelToken is passed through to Dio', () async {
      final adapter = StubHttpClientAdapter(
        (request) => jsonResponse(_mistakeJson('m1')),
      );
      final client = _client(adapter);
      final cancelToken = CancelToken();

      await client.getMistake('m1', cancelToken: cancelToken);

      expect(adapter.requests.single.options.cancelToken, same(cancelToken));
    });

    test(
      'cancelSync interrupts retry backoff without another request',
      () async {
        final retryStarted = Completer<void>();
        final backoff = Completer<void>();
        final adapter = StubHttpClientAdapter(
          (request) => jsonResponse(<String, dynamic>{}, status: 503),
        );
        final client = ApiClient(
          baseUrl: 'http://test',
          deviceId: 'device-1',
          dio: Dio()..httpClientAdapter = adapter,
          sleeper: (_) {
            retryStarted.complete();
            return backoff.future;
          },
        );
        final pending = client.pull(SyncScopes.userData, 0, 500);
        final expectation = expectLater(
          pending,
          throwsA(
            isA<DioException>().having(
              (error) => error.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );
        await retryStarted.future;

        client.cancelSync();

        await expectation;
        backoff.complete();
        expect(adapter.requests, hasLength(1));
      },
    );
  });

  group('mistake and STS smoke helpers', () {
    test('confirmOcr and requestSts use OpenAPI snake_case bodies', () async {
      final adapter = StubHttpClientAdapter((request) {
        if (request.uri.path == '/uploads/sts') {
          return jsonResponse(<String, dynamic>{
            'endpoint': 'https://oss.example.com',
            'bucket': 'mistakes',
            'object_key': 'u1/2026-10/abc.jpg',
            'credential': <String, dynamic>{
              'method': 'PUT',
              'url':
                  'https://oss.example.com/mistakes/u1/2026-10/abc.jpg?X-Amz-Signature=abc',
            },
            'expires_at': '2026-10-16T12:15:00Z',
          });
        }
        return jsonResponse(<String, dynamic>{'id': 'm1'});
      });
      final client = _client(adapter);

      final mistake = await client.confirmOcr(
        'm1',
        const MistakeContent(stemText: '1+1=?'),
        kpIds: <int>[11, 22],
        accepted: false,
      );
      final sts = await client.requestSts(
        purpose: 'mistake_image',
        fileExt: 'jpg',
      );

      expect(mistake.id, 'm1');
      expect(mistake.subjectId, 0);
      expect(mistake.content.stemText, isEmpty);
      expect(adapter.requests[0].uri.path, '/mistakes/m1/confirm-ocr');
      expect(adapter.requests[0].jsonBody['kp_ids'], <int>[11, 22]);
      expect(adapter.requests[0].jsonBody['accepted'], isFalse);
      expect(
        (adapter.requests[0].jsonBody['content']
            as Map<String, dynamic>)['stem_text'],
        '1+1=?',
      );
      expect(adapter.requests[1].jsonBody, <String, dynamic>{
        'purpose': 'mistake_image',
        'file_ext': 'jpg',
      });
      expect(sts.objectKey, 'u1/2026-10/abc.jpg');
      expect(sts.credential.method, 'PUT');
      expect(sts.expiresAt, DateTime.utc(2026, 10, 16, 12, 15));
    });

    test('presigned STS upload omits Bearer', () async {
      final adapter = StubHttpClientAdapter(
        (request) => emptyResponse(status: 200),
      );
      final client = _client(adapter, tokenStore: MemoryTokenStore(_oldTokens));

      await client.uploadToSts(
        'https://unlisted.storage.example/bucket/u1/image.jpg?X-Amz-Signature=abc&X-Amz-Expires=900',
        <int>[1, 2, 3],
        'image/jpeg',
      );

      final request = adapter.requests.single;
      expect(request.options.method, 'PUT');
      expect(request.uri.host, 'unlisted.storage.example');
      expect(request.header('Authorization'), isNull);
      expect(request.header('Content-Type'), 'image/jpeg');
      expect(request.bodyBytes, <int>[1, 2, 3]);
      expect(request.header('X-Protocol-Version'), '1');
      expect(request.header('X-Device-Id'), 'device-1');
    });

    test('allowed non-presigned STS host receives Bearer', () async {
      final adapter = StubHttpClientAdapter(
        (request) => emptyResponse(status: 200),
      );
      final client = _client(
        adapter,
        tokenStore: MemoryTokenStore(_oldTokens),
        allowedUploadHosts: <String>{'OSS.EXAMPLE.COM'},
      );

      await client.uploadToSts(
        'https://oss.example.com/bucket/u1/image.jpg',
        <int>[9],
        'image/jpeg',
      );

      expect(
        adapter.requests.single.header('Authorization'),
        'Bearer old_access',
      );
    });

    test('unlisted STS host is rejected before upload', () async {
      final adapter = StubHttpClientAdapter(
        (request) => emptyResponse(status: 200),
      );
      final client = _client(adapter, tokenStore: MemoryTokenStore(_oldTokens));

      await expectLater(
        client.uploadToSts(
          'https://evil.example.com/bucket/u1/image.jpg',
          <int>[1],
          'image/jpeg',
        ),
        throwsA(
          isA<StsUploadHostNotAllowedException>().having(
            (error) => error.host,
            'host',
            'evil.example.com',
          ),
        ),
      );
      expect(adapter.requests, isEmpty);
    });
  });
}
