import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:math_mistakes/app.dart';
import 'package:math_mistakes/data/repository/production_dependencies.dart';
import 'package:math_mistakes/features/notifications/background_sync.dart';
import 'package:math_mistakes/features/notifications/push_notifications.dart';
import 'package:math_mistakes/features/notifications/push_router.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final dependencies = await createProductionDependencies();
  final pushRouter = PushRouter(dependencies.repository);
  try {
    await dependencies.repository.sweepOrphanUploads();
  } catch (error) {
    debugPrint('清理孤立上传文件失败: $error');
  }
  var firebaseReady = false;
  if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
    try {
      await Firebase.initializeApp();
      firebaseReady = true;
    } catch (error) {
      debugPrint('Firebase 未配置，推送已停用: $error');
    }
  }
  if (firebaseReady) {
    try {
      await PushNotifications(
        dependencies.repository,
        router: pushRouter,
      ).initialize();
    } catch (error) {
      debugPrint('推送初始化失败: $error');
    }
  }
  try {
    await initializeBackgroundSync();
  } catch (error) {
    debugPrint('后台同步初始化失败: $error');
  }

  runApp(
    MathApp(
      repository: dependencies.repository,
      syncScheduler: dependencies.syncScheduler,
      uploadScheduler: dependencies.uploadScheduler,
      navigatorKey: pushRouter.navigatorKey,
    ),
  );
}
