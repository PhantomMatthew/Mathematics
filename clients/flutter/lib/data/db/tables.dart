import 'package:drift/drift.dart';

@DataClassName('LocalEntityRow')
@TableIndex(
  name: 'idx_local_entities_list',
  columns: {#scope, #entityType, #syncSeq},
)
@TableIndex(
  name: 'idx_local_entities_due',
  columns: {#scope, #entityType, #dueAtEpoch},
)
@TableIndex(name: 'idx_local_entities_cursor', columns: {#scope, #syncSeq})
class LocalEntities extends Table {
  TextColumn get scope => text()();

  TextColumn get entityType => text()();

  TextColumn get entityId => text()();

  TextColumn get payload => text()();

  IntColumn get syncSeq => integer().withDefault(const Constant(0))();

  TextColumn get syncStatus => text().withDefault(const Constant('SYNCED'))();

  IntColumn get dueAtEpoch => integer().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {scope, entityType, entityId};
}

@DataClassName('MutationRow')
@TableIndex(
  name: 'idx_mutations_pending',
  columns: {#scope, #status, #enqueueOrder},
)
@TableIndex(
  name: 'idx_mutations_entity',
  columns: {#scope, #entityType, #entityId},
)
class Mutations extends Table {
  IntColumn get enqueueOrder => integer().autoIncrement()();

  TextColumn get scope => text()();

  TextColumn get mutationId => text()();

  TextColumn get entityType => text()();

  TextColumn get entityId => text()();

  TextColumn get op => text()();

  IntColumn get baseSeq => integer().withDefault(const Constant(0))();

  TextColumn get clientUpdatedAt => text()();

  TextColumn get payload => text().nullable()();

  TextColumn get status => text().withDefault(const Constant('PENDING'))();

  TextColumn get failureCode => text().withDefault(const Constant(''))();

  TextColumn get failureMessage => text().withDefault(const Constant(''))();

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {scope, mutationId},
  ];
}

@DataClassName('LocalSnapshotRow')
@TableIndex(
  name: 'idx_local_snapshots_entity',
  columns: {#scope, #entityType, #entityId, #id},
)
@TableIndex(name: 'idx_local_snapshots_expiry', columns: {#expiresAtEpoch})
class LocalSnapshots extends Table {
  IntColumn get id => integer().autoIncrement()();

  TextColumn get scope => text()();

  TextColumn get entityType => text()();

  TextColumn get entityId => text()();

  TextColumn get payload => text()();

  IntColumn get replacedBySeq => integer().withDefault(const Constant(0))();

  IntColumn get createdAtEpoch => integer()();

  IntColumn get expiresAtEpoch => integer()();
}

@DataClassName('SyncStateRow')
class SyncStates extends Table {
  TextColumn get scope => text()();

  IntColumn get cursor => integer().withDefault(const Constant(0))();

  IntColumn get lastSyncedAtEpoch => integer().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {scope};
}
