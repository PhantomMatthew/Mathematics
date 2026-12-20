import 'dart:io';

import 'package:exercitare/data/db/database_factory.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('首次启动复制旧版数据库到 Exercitare 文件名', () async {
    final directory = await Directory.systemTemp.createTemp('exercitare-db');
    addTearDown(() => directory.delete(recursive: true));
    final legacy = File('${directory.path}/math_mistakes.db');
    await legacy.writeAsString('legacy database');
    await File('${legacy.path}-wal').writeAsString('wal');

    await LocalDatabaseFactory.migrateLegacyDatabase(directory);

    final destination = File('${directory.path}/exercitare.db');
    expect(await destination.readAsString(), 'legacy database');
    expect(await File('${destination.path}-wal').readAsString(), 'wal');
    expect(await legacy.readAsString(), 'legacy database');
  });
}
