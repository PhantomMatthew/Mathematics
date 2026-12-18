import 'dart:async';
import 'dart:io';
import 'dart:ui' show DartPluginRegistrant;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/data/repository/production_dependencies.dart';
import 'package:math_mistakes/features/notifications/push_router.dart';

final FlutterLocalNotificationsPlugin _localNotifications =
    FlutterLocalNotificationsPlugin();
Future<bool?>? _localNotificationInitialization;

Future<void> _ensureLocalNotifications() async {
  _localNotificationInitialization ??= _localNotifications.initialize(
    const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(),
      macOS: DarwinInitializationSettings(),
      linux: LinuxInitializationSettings(defaultActionName: '打开通知'),
    ),
  );
  await _localNotificationInitialization;
}

Future<void> showRemoteNotification(RemoteMessage message) async {
  await _ensureLocalNotifications();
  final title = message.notification?.title ?? message.data['title'] ?? '错题本';
  final body = message.notification?.body ?? message.data['body'] ?? '学习任务已更新';
  await _localNotifications.show(
    message.messageId?.hashCode ??
        DateTime.now().millisecondsSinceEpoch ~/ 1000,
    title,
    body,
    const NotificationDetails(
      android: AndroidNotificationDetails(
        'learning_updates',
        '学习提醒',
        channelDescription: '识别、练习生成与复习提醒',
        importance: Importance.high,
        priority: Priority.high,
      ),
      iOS: DarwinNotificationDetails(),
      macOS: DarwinNotificationDetails(),
      linux: LinuxNotificationDetails(),
    ),
  );
}

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  await Firebase.initializeApp();
  await showRemoteNotification(message);
  await runBackgroundSync();
}

class PushNotifications {
  PushNotifications(this.repository, {this.router});

  final AppRepository repository;
  final PushRouter? router;
  final List<StreamSubscription<void>> _subscriptions = [];

  Future<void> initialize() async {
    await _ensureLocalNotifications();
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    await FirebaseMessaging.instance.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );
    await _registerCurrentToken();
    _subscriptions.add(
      FirebaseMessaging.instance.onTokenRefresh.listen(_registerToken),
    );
    _subscriptions.add(
      repository.sessionChanges.listen((state) async {
        if (state == AppSessionState.authenticated) {
          await _registerCurrentToken();
        }
      }),
    );
    _subscriptions.add(
      FirebaseMessaging.onMessage.listen((message) async {
        await showRemoteNotification(message);
        await repository.syncNow();
      }),
    );
    _subscriptions.add(
      FirebaseMessaging.onMessageOpenedApp.listen((message) async {
        unawaited(router?.handle(message.data) ?? Future<void>.value());
        await repository.syncNow();
      }),
    );
    final initial = await FirebaseMessaging.instance.getInitialMessage();
    if (initial != null) {
      unawaited(router?.handle(initial.data) ?? Future<void>.value());
      await repository.syncNow();
    }
  }

  Future<void> _registerCurrentToken() async {
    try {
      await _registerToken(await FirebaseMessaging.instance.getToken());
    } catch (error) {
      debugPrint('推送令牌获取失败: $error');
    }
  }

  Future<void> _registerToken(String? token) async {
    if (token == null || token.isEmpty) return;
    try {
      await repository.registerPushToken(
        Platform.isIOS ? 'fcm_ios' : 'android',
        token,
      );
    } catch (error) {
      debugPrint('推送令牌上报失败: $error');
    }
  }

  Future<void> dispose() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
  }
}
