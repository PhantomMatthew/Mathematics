import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/notifications/background_sync.dart';

void main() {
  test('后台同步成功后向系统返回成功', () async {
    var calls = 0;

    final result = await executeBackgroundSync(() async => calls += 1);

    expect(result, isTrue);
    expect(calls, 1);
  });

  test('后台同步失败后请求系统重试', () async {
    final result = await executeBackgroundSync(
      () async => throw StateError('offline'),
    );

    expect(result, isFalse);
  });
}
