import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/app.dart';

import 'features/test_doubles.dart';

void main() {
  testWidgets('首启没有会话时显示登录页', (tester) async {
    final harness = AppWidgetHarness(authenticated: false);

    await tester.pumpWidget(MathApp(repository: harness.repository));
    await tester.pumpAndSettle();

    expect(find.text('登录后同步错题与复习进度'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
  });
}
