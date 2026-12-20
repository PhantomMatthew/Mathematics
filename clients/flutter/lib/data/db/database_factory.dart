import 'dart:io';

import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3_flutter_libs/sqlite3_flutter_libs.dart';

import 'app_database.dart';

abstract final class LocalDatabaseFactory {
  static const String databaseFileName = 'exercitare.db';
  static const String legacyDatabaseFileName = 'math_mistakes.db';

  static Future<AppDatabase> openProduction() async {
    await applyWorkaroundToOpenSqlite3OnOldAndroidVersions();
    final directory = await getApplicationSupportDirectory();
    await migrateLegacyDatabase(directory);
    return openFile(File(p.join(directory.path, databaseFileName)));
  }

  static Future<void> migrateLegacyDatabase(Directory directory) async {
    final destination = File(p.join(directory.path, databaseFileName));
    if (destination.existsSync()) return;
    final legacy = File(p.join(directory.path, legacyDatabaseFileName));
    if (!legacy.existsSync()) return;
    for (final suffix in ['', '-wal', '-shm']) {
      final source = File('${legacy.path}$suffix');
      if (source.existsSync()) {
        await source.copy('${destination.path}$suffix');
      }
    }
  }

  static AppDatabase openMemory() {
    return AppDatabase(NativeDatabase.memory());
  }

  static Future<AppDatabase> openFile(File file) async {
    await file.parent.create(recursive: true);
    final database = AppDatabase(NativeDatabase.createInBackground(file));
    try {
      await _validate(database);
      return database;
    } catch (_) {
      try {
        await database.close();
      } catch (_) {}
      await _backupDatabaseFiles(file);
    }

    final replacement = AppDatabase(NativeDatabase.createInBackground(file));
    try {
      await _validate(replacement);
      return replacement;
    } catch (_) {
      await replacement.close();
      rethrow;
    }
  }

  static Future<void> _validate(AppDatabase database) async {
    final result = await database
        .customSelect('PRAGMA quick_check')
        .getSingle();
    if (result.read<String>('quick_check') != 'ok') {
      throw StateError(
        'SQLite quick_check failed for ${database.runtimeType}.',
      );
    }
  }

  static Future<void> _backupDatabaseFiles(File file) async {
    final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    for (final path in [file.path, '${file.path}-wal', '${file.path}-shm']) {
      final source = File(path);
      if (!source.existsSync()) {
        continue;
      }
      var suffix = 0;
      while (true) {
        final suffixText = suffix == 0 ? '' : '-$suffix';
        final backupPath = '$path.corrupt-$stamp$suffixText';
        if (!File(backupPath).existsSync()) {
          await source.rename(backupPath);
          break;
        }
        suffix += 1;
      }
    }
  }
}
