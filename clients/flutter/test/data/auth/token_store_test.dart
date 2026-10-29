import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/auth.dart';
import 'package:math_mistakes/data/auth/device_id_store.dart';
import 'package:math_mistakes/data/auth/token_store.dart';

void main() {
  test('MemoryTokenStore round-trips JSON and clears', () async {
    final store = MemoryTokenStore();
    final tokens = TokenPair(
      accessToken: 'access',
      accessTokenTtlS: 1800,
      refreshToken: 'refresh',
      refreshTokenTtlS: 3600,
      savedAtEpochSec: 1234,
      user: User(id: 'user-1', nickname: 'Learner'),
    );

    await store.save(tokens);
    final loaded = await store.load();

    expect(loaded, isNotNull);
    expect(loaded!.accessToken, 'access');
    expect(loaded.refreshToken, 'refresh');
    expect(loaded.savedAtEpochSec, 1234);
    expect(loaded.user!.nickname, 'Learner');

    await store.clear();
    expect(await store.load(), isNull);
  });

  test('device ID is generated once and survives token clear', () async {
    var generated = 0;
    final deviceStore = MemoryDeviceIdStore(
      idGenerator: () {
        generated += 1;
        return 'generated-device';
      },
    );
    final tokenStore = MemoryTokenStore(
      const TokenPair(accessToken: 'access', refreshToken: 'refresh'),
    );

    final first = await deviceStore.getOrCreate();
    final second = await deviceStore.getOrCreate();
    await tokenStore.clear();
    final afterLogout = await deviceStore.getOrCreate();

    expect(first, 'generated-device');
    expect(second, first);
    expect(afterLogout, first);
    expect(generated, 1);
  });

  test('default device ID is a UUID v4', () async {
    final id = await MemoryDeviceIdStore().getOrCreate();

    expect(
      id,
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
  });
}
