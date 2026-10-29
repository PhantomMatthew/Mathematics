import 'dart:io';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:math_mistakes/data/repository/production_dependencies.dart';
import 'package:workmanager/workmanager.dart';

@pragma('vm:entry-point')
void syncCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    return executeBackgroundSync(runBackgroundSync);
  });
}

Future<bool> executeBackgroundSync(Future<void> Function() sync) async {
  try {
    await sync();
    return true;
  } catch (error) {
    debugPrint('后台同步失败: $error');
    return false;
  }
}

Future<void> initializeBackgroundSync() async {
  if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
  await Workmanager().initialize(syncCallbackDispatcher);
  await Workmanager().registerPeriodicTask(
    'com.phantommatthew.math_mistakes.sync',
    'learning-sync',
    frequency: const Duration(minutes: 15),
    initialDelay: const Duration(minutes: 15),
    constraints: Constraints(networkType: NetworkType.connected),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
  );
}
