import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/notebook/material_speech.dart';

void main() {
  const channel = MethodChannel('flutter_tts');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late List<MethodCall> calls;
  Completer<bool>? rateReady;

  setUp(() {
    calls = [];
    rateReady = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      if (call.method == 'setSpeechRate' && rateReady != null) {
        await rateReady!.future;
      }
      return 1;
    });
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  Future<GlobalKey<NavigatorState>> openSpeech(WidgetTester tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: Scaffold(
          body: MaterialSpeech(
            sources: const {'题目': 'Explain the first step'},
            sameAccount: () async => true,
          ),
        ),
      ),
    );
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('题目').last);
    await tester.pumpAndSettle();
    return navigator;
  }

  testWidgets('covered route stops speech and returning never restarts it', (
    tester,
  ) async {
    final navigator = await openSpeech(tester);
    await tester.tap(find.text('朗读所选文本'));
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'speak'), hasLength(1));
    calls.clear();

    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Other workspace')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MaterialSpeech, skipOffstage: false), findsOneWidget);
    expect(calls.where((call) => call.method == 'stop'), isNotEmpty);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('navigation cancels a speech start awaiting its engine', (
    tester,
  ) async {
    final navigator = await openSpeech(tester);
    rateReady = Completer<bool>();
    await tester.tap(find.text('朗读所选文本'));
    await tester.pump();
    expect(calls.where((call) => call.method == 'setSpeechRate'), hasLength(1));
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Other workspace')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    rateReady!.complete(true);
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
