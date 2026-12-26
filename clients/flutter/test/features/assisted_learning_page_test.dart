import 'dart:io';

import 'package:exercitare/features/notebook/assisted_learning_page.dart';
import 'package:exercitare/features/notebook/learning_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('导师模型选择保存到会话并绑定预览', (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const sessionID = '11111111-1111-4111-8111-111111111111';
    const sourceID = '22222222-2222-4222-8222-222222222222';
    final calls = <Map<String, dynamic>>[];
    var routeID = 'glm';
    var sendCount = 0;
    final directory = Directory.systemTemp.createTempSync('tutor-route-test');
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    final store = (await tester.runAsync(
      () => LearningStore.open('api-a|alice', directory: directory),
    ))!;

    Future<Map<String, dynamic>> send(
      String path, {
      required String method,
      Map<String, dynamic>? body,
    }) async {
      calls.add({'path': path, 'method': method, 'body': body});
      if (path == '/learning/tutor/models') {
        return {
          'items': [
            {
              'route_id': '',
              'label': '跟随系统设置',
              'provider': 'kimi',
              'model': 'k3.1-pro-highspeed',
            },
            {
              'route_id': 'glm',
              'label': 'GLM',
              'provider': 'glm',
              'model': 'glm-5.4',
            },
          ],
        };
      }
      if (path == '/mistakes/$sourceID') {
        return {
          'content': {'stem_text': '求 x+1=2 中 x 的值'},
        };
      }
      if (path == '/learning/tutor/sessions' && method == 'POST') {
        routeID = body?['route_id'] as String? ?? '';
        return {
          'id': sessionID,
          'sources': body?['sources'],
          'messages': <dynamic>[],
          'route_id': routeID,
        };
      }
      if (path == '/learning/tutor/sessions/$sessionID/model' &&
          method == 'PUT') {
        routeID = body?['route_id'] as String? ?? '';
        return {
          'id': sessionID,
          'sources': body?['sources'] ?? <dynamic>[],
          'messages': <dynamic>[],
          'route_id': routeID,
        };
      }
      if (path == '/learning/tutor/sessions/$sessionID/preview') {
        return {
          'preview_token': 'preview-$routeID',
          'route_id': routeID,
          'model_label': routeID.isEmpty ? '跟随系统设置' : 'GLM',
          'provider': routeID.isEmpty ? 'kimi' : 'glm',
          'model': routeID.isEmpty ? 'k3.1-pro-highspeed' : 'glm-5.4',
          'messages': <dynamic>[],
        };
      }
      if (path == '/learning/tutor/sessions/$sessionID/messages') {
        sendCount++;
        return {
          'id': sessionID,
          'sources': <dynamic>[],
          'route_id': routeID,
          'messages': [
            {'role': 'user', 'text': body?['message']},
            {
              'role': 'assistant',
              'text': '先让等式两边同时减 1',
              'provenance': {
                'provider': routeID.isEmpty ? 'kimi' : 'glm',
                'model': routeID.isEmpty ? 'k3.1-pro-highspeed' : 'glm-5.4',
              },
            },
          ],
        };
      }
      throw StateError('unexpected $method $path');
    }

    Future<void> tapButton(String label) async {
      final target = find.widgetWithText(OutlinedButton, label);
      await tester.scrollUntilVisible(
        target,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    Future<void> selectModel(
      String label,
      LearningStore activeStore,
      String expectedRouteID,
    ) async {
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('tutorModelSelector')),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const ValueKey('tutorModelSelector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      for (var i = 0; i < 40; i++) {
        await tester.pump();
        final selector = tester.widget<DropdownButton<String>>(
          find.byKey(const ValueKey('tutorModelSelector')),
        );
        if (selector.onChanged != null &&
            activeStore.file.existsSync() &&
            activeStore.file.readAsStringSync().contains(
              '"tutor_route_id":"$expectedRouteID"',
            )) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(
        activeStore.file.readAsStringSync(),
        contains('"tutor_route_id":"$expectedRouteID"'),
      );
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(
      MaterialApp(
        home: AssistedLearningPage(
          send: send,
          sameAccount: () async => true,
          store: store,
        ),
      ),
    );
    await tapButton('加载 / 刷新导师模型');
    await selectModel('GLM · glm/glm-5.4', store, 'glm');
    expect(store.tutorRouteID, 'glm');

    await tester.pumpWidget(const SizedBox.shrink());
    final reopened = (await tester.runAsync(
      () => LearningStore.open('api-a|alice', directory: directory),
    ))!;
    expect(reopened.tutorRouteID, 'glm');
    await tester.pumpWidget(
      MaterialApp(
        home: AssistedLearningPage(
          send: send,
          sameAccount: () async => true,
          store: reopened,
        ),
      ),
    );
    await tapButton('加载 / 刷新导师模型');

    await tester.enterText(
      find.widgetWithText(TextField, '本人授权来源 UUID（评估仅当前本人错题）'),
      sourceID,
    );
    await tester.enterText(
      find.widgetWithText(TextField, '明确选取的授权原文（最多4000字）'),
      '求 x+1=2 中 x 的值',
    );
    await tester.ensureVisible(find.byType(CheckboxListTile).first);
    await tester.tap(find.byType(CheckboxListTile).first);
    await tester.pumpAndSettle();
    await tapButton('在线读取并检查所选来源');
    await tapButton('加入对话来源（最多4个 / 共8000字）');
    await tapButton('创建本人引导对话');

    final create = calls.firstWhere(
      (call) => call['path'] == '/learning/tutor/sessions',
    );
    expect((create['body'] as Map)['route_id'], 'glm');

    await tester.enterText(find.byType(TextField).first, '给我提示');
    await tapButton('预览本轮完整外发载荷');
    expect(
      calls.where((call) => call['path'].toString().endsWith('/preview')),
      hasLength(1),
      reason: calls.toString(),
    );
    expect(find.textContaining('请求未完成'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('本次模型：GLM · glm/glm-5.4'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('本次模型：GLM · glm/glm-5.4'), findsOneWidget);

    await selectModel('跟随系统设置 · kimi/k3.1-pro-highspeed', reopened, '');
    expect(find.text('仅发送本次已预览请求'), findsNothing);
    expect(sendCount, 0);
    final update = calls.firstWhere((call) => call['method'] == 'PUT');
    expect((update['body'] as Map)['route_id'], isEmpty);

    await tapButton('预览本轮完整外发载荷');
    final consent = find.widgetWithText(CheckboxListTile, '我已检查本次载荷，明确同意本次外发');
    await tester.scrollUntilVisible(
      consent,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(consent);
    await tester.pumpAndSettle();
    await tapButton('仅发送本次已预览请求');
    expect(sendCount, 1);
    final sent = calls.lastWhere(
      (call) => call['path'].toString().endsWith('/messages'),
    );
    expect((sent['body'] as Map)['preview_token'], 'preview-');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('保存的模型已下线时提示重新选择且不创建对话', (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final directory = Directory.systemTemp.createTempSync('tutor-removed-test');
    addTearDown(() => directory.deleteSync(recursive: true));
    final store = (await tester.runAsync(() async {
      final value = await LearningStore.open('api|alice', directory: directory);
      await value.saveTutorRouteID('removed');
      return value;
    }))!;
    final calls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: AssistedLearningPage(
          store: store,
          sameAccount: () async => true,
          send: (path, {required method, body}) async {
            calls.add('$method $path');
            if (path == '/learning/tutor/models') {
              return {
                'items': [
                  {
                    'route_id': '',
                    'label': '跟随系统设置',
                    'provider': 'kimi',
                    'model': 'k3',
                  },
                ],
              };
            }
            return {
              'content': {'stem_text': '题干'},
            };
          },
        ),
      ),
    );
    Future<void> tapButton(String label) async {
      final target = find.widgetWithText(OutlinedButton, label);
      await tester.scrollUntilVisible(
        target,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tester.enterText(
      find.widgetWithText(TextField, '本人授权来源 UUID（评估仅当前本人错题）'),
      '22222222-2222-4222-8222-222222222222',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '明确选取的授权原文（最多4000字）'),
      '题干',
    );
    await tester.ensureVisible(find.byType(CheckboxListTile).first);
    await tester.tap(find.byType(CheckboxListTile).first);
    await tester.pumpAndSettle();
    await tapButton('在线读取并检查所选来源');
    await tapButton('加入对话来源（最多4个 / 共8000字）');
    await tapButton('创建本人引导对话');

    expect(calls, contains('GET /learning/tutor/models'));
    expect(calls, isNot(contains('POST /learning/tutor/sessions')));
    expect(find.text('所选模型已下线，请重新选择'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('所选模型已下线，请重新选择导师模型'),
      -240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(store.tutorRouteID, 'removed');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
