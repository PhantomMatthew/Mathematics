import 'package:drift/drift.dart';

import 'tables.dart';

part 'app_database.g.dart';

@DriftDatabase(tables: [LocalEntities, Mutations, LocalSnapshots, SyncStates])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  @override
  int get schemaVersion => 3;

  Future<void> ensureSchema([Migrator? migrator]) async {
    final creator = migrator ?? createMigrator();
    for (final entity in allSchemaEntities) {
      if (entity is Index) {
        for (final statement in entity.createStatementsByDialect.values) {
          final sql = statement.replaceFirstMapped(
            RegExp(r'^CREATE\s+(?:UNIQUE\s+)?INDEX\s+', caseSensitive: false),
            (match) => '${match[0]}IF NOT EXISTS ',
          );
          await customStatement(sql);
        }
      } else {
        await creator.create(entity);
      }
    }
  }

  /// Hand-written (not drift-generated) so the offline upload queue needs no
  /// codegen step; accessed through [DriftLocalStore] with raw SQL.
  Future<void> createPendingUploadsTable() async {
    await customStatement('''
CREATE TABLE IF NOT EXISTS pending_uploads (
  id TEXT NOT NULL PRIMARY KEY,
  subject_id INTEGER NOT NULL,
  difficulty INTEGER NOT NULL,
  file_path TEXT NOT NULL,
  file_name TEXT NOT NULL,
  file_extension TEXT NOT NULL,
  mime_type TEXT NOT NULL,
  width INTEGER NOT NULL,
  height INTEGER NOT NULL,
  byte_length INTEGER NOT NULL,
  state TEXT NOT NULL DEFAULT 'QUEUED',
  object_key TEXT NOT NULL DEFAULT '',
  upload_url TEXT NOT NULL DEFAULT '',
  upload_expires_at_epoch INTEGER,
  object_uploaded INTEGER NOT NULL DEFAULT 0,
  attempts INTEGER NOT NULL DEFAULT 0,
  next_attempt_at_epoch INTEGER,
  last_error TEXT NOT NULL DEFAULT '',
  created_at_epoch INTEGER NOT NULL,
  updated_at_epoch INTEGER NOT NULL
)''');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_pending_uploads_order '
      'ON pending_uploads (created_at_epoch)',
    );
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) async {
      await ensureSchema(migrator);
      await createPendingUploadsTable();
    },
    onUpgrade: (migrator, from, to) async {
      if (from < 2) {
        await migrator.addColumn(mutations, mutations.failureCode);
        await migrator.addColumn(mutations, mutations.failureMessage);
      }
      if (from < 3) {
        await createPendingUploadsTable();
      }
    },
  );
}
