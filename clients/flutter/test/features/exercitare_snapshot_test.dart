import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:exercitare/app.dart';

import 'test_doubles.dart';

/// 把各页面渲染成 PNG，用来和 docs/design 与原生 Apple 客户端对照版式。
/// 只有设置了 EXERCITARE_SNAPSHOT_DIR 才会运行：
/// `EXERCITARE_SNAPSHOT_DIR=/tmp/exercitare-flutter flutter test test/features/exercitare_snapshot_test.dart`
void main() {
  final outDir = Platform.environment['EXERCITARE_SNAPSHOT_DIR'];

  Future<void> loadFonts() async {
    // 测试环境没有系统字体；借用 Arial Unicode 让中英文都能画出来。
    final file = File('/System/Library/Fonts/Supplemental/Arial Unicode.ttf');
    if (!file.existsSync()) return;
    final bytes = file.readAsBytesSync();
    for (final family in [
      'Roboto',
      '.AppleSystemUIFont',
      'PingFang SC',
      'Microsoft YaHei',
    ]) {
      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
    }
  }

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final boundary =
          tester.firstRenderObject(find.byType(RepaintBoundary).first)
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(outDir!).createSync(recursive: true);
      File('$outDir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  testWidgets('各页面截图', (tester) async {
    await loadFonts();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final harness = AppWidgetHarness();
    await tester.pumpWidget(ExercitareApp(repository: harness.repository));
    await tester.pumpAndSettle();
    for (final section in const [
      'home',
      'review',
      'mistakes',
      'capture',
      'tutor',
      'practice',
      'graph',
      'library',
      'plan',
      'stats',
      'compete',
      'groups',
      'settings',
      'models',
    ]) {
      if (section != 'home') {
        try {
          await openExercitareSection(tester, section);
        } catch (_) {
          // 有持续动画的页面不会 settle，截当前帧即可。
          await tester.pump(const Duration(milliseconds: 500));
        }
      }
      await shot(tester, section);
    }
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    await shot(tester, 'mobile-home');
    expect(tester.takeException(), isNull);
  }, skip: outDir == null);
}
