import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/models/catalog.dart';
import '../../core/models/curriculum.dart';
import '../../core/models/json_utils.dart';
import '../../core/models/mistake.dart';
import '../../core/models/practice.dart';
import '../../core/models/review.dart';
import '../../core/models/sync.dart';
import '../../core/upload/pending_upload.dart';
import 'app_database.dart';
import 'local_store.dart';

class DriftLocalStore implements LocalStore {
  DriftLocalStore(this.database, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final AppDatabase database;
  final DateTime Function() _clock;

  static const int _snapshotTtlSeconds = 7 * 24 * 60 * 60;
  static const List<String> _mistakeTypes = ['mistake', 'mistakes'];
  static const List<String> _tagTypes = ['tag', 'tags'];
  static const List<String> _reviewPlanTypes = ['review_plan', 'review_plans'];
  static const List<String> _subjectTypes = ['subject', 'subjects'];
  static const List<String> _knowledgePointTypes = [
    'knowledge_point',
    'knowledge_points',
  ];
  static const List<String> _curriculumTypes = ['curriculum', 'curricula'];
  static const List<String> _kpMappingTypes = ['kp_mapping', 'kp_mappings'];
  static const List<String> _knowledgeEdgeTypes = [
    'knowledge_edge',
    'knowledge_edges',
  ];
  static const List<String> _practiceSetTypes = [
    'practice_set',
    'practice_sets',
    'bank_practice_set',
  ];
  static const List<String> _practiceItemTypes = [
    'practice_item',
    'practice_items',
    'bank_practice_item',
  ];
  static const List<String> _generatedProblemTypes = [
    'generated_problem',
    'generated_problems',
    'bank_problem',
  ];
  static const List<String> _practiceAttemptTypes = [
    'practice_attempt',
    'practice_attempts',
    'bank_practice_attempt',
  ];

  @override
  Future<int> cursor(String scope) async {
    final query = database.select(database.syncStates)
      ..where((table) => table.scope.equals(scope));
    return await query.getSingleOrNull().then((row) => row?.cursor ?? 0);
  }

  @override
  Future<void> setCursor(String scope, int cursor) async {
    await _upsertCursor(scope, cursor);
  }

  @override
  Future<List<Mutation>> pendingMutations(
    String scope, [
    int limit = 200,
  ]) async {
    if (limit <= 0) {
      return const [];
    }
    final query = database.select(database.mutations)
      ..where(
        (table) =>
            table.scope.equals(scope) &
            table.status.equals(LocalSyncStatus.pending),
      )
      ..orderBy([(table) => OrderingTerm.asc(table.enqueueOrder)])
      ..limit(limit);
    final rows = await query.get();
    return rows.map(_mutationFromRow).toList(growable: false);
  }

  @override
  Future<void> markSynced(String scope, String mutationId, int syncSeq) async {
    await database.transaction(() async {
      final mutation = await _mutationRow(scope, mutationId);
      if (mutation == null) {
        return;
      }
      await (database.delete(database.mutations)..where(
            (table) =>
                table.scope.equals(scope) & table.mutationId.equals(mutationId),
          ))
          .go();
      final remaining = await _entityMutations(
        scope,
        mutation.entityType,
        mutation.entityId,
      );
      final entity = await _entityRow(
        scope,
        mutation.entityType,
        mutation.entityId,
      );
      final seq = entity != null && entity.syncSeq > syncSeq
          ? entity.syncSeq
          : syncSeq;
      await _rebase(scope, mutation.entityType, mutation.entityId, seq);
      if (entity == null) {
        return;
      }
      await (database.update(database.localEntities)..where(
            (table) =>
                table.scope.equals(scope) &
                table.entityType.equals(mutation.entityType) &
                table.entityId.equals(mutation.entityId),
          ))
          .write(
            LocalEntitiesCompanion(
              syncSeq: Value(seq),
              syncStatus: Value(_queueStatus(remaining)),
            ),
          );
    });
  }

  @override
  Future<void> markFailed(
    String scope,
    String mutationId, {
    String code = '',
    String message = '',
  }) async {
    await database.transaction(() async {
      final mutation = await _mutationRow(scope, mutationId);
      if (mutation == null) {
        return;
      }
      await (database.update(database.mutations)..where(
            (table) =>
                table.scope.equals(scope) & table.mutationId.equals(mutationId),
          ))
          .write(
            MutationsCompanion(
              status: const Value(LocalSyncStatus.failed),
              failureCode: Value(code),
              failureMessage: Value(message),
            ),
          );
      await (database.update(database.localEntities)..where(
            (table) =>
                table.scope.equals(scope) &
                table.entityType.equals(mutation.entityType) &
                table.entityId.equals(mutation.entityId),
          ))
          .write(
            LocalEntitiesCompanion(
              syncStatus: Value(
                _queueStatus(
                  await _entityMutations(
                    scope,
                    mutation.entityType,
                    mutation.entityId,
                  ),
                ),
              ),
            ),
          );
    });
  }

  @override
  Future<LocalEntity?> getEntity(
    String scope,
    String entityType,
    String entityId,
  ) async {
    final row = await _entityRow(scope, entityType, entityId);
    return row == null ? null : _localEntityFromRow(row);
  }

  @override
  Future<void> applyConflict({
    required String scope,
    required String entityType,
    required String entityId,
    required JsonObject serverVersion,
    required int syncSeq,
    String? mutationId,
  }) async {
    final serverPayload = _withEntityId(serverVersion, entityType, entityId);
    final serverText = jsonEncode(serverPayload);
    final now = _epochSeconds(_clock());
    await database.transaction(() async {
      final local = await _entityRow(scope, entityType, entityId);
      final queue = await _entityMutations(scope, entityType, entityId);
      final adjudicated = queue
          .where(
            (row) => mutationId == null
                ? row.status == LocalSyncStatus.pending
                : row.mutationId == mutationId,
          )
          .firstOrNull;
      final remaining = queue
          .where((row) => row.mutationId != adjudicated?.mutationId)
          .toList();
      final seq = local != null && local.syncSeq > syncSeq
          ? local.syncSeq
          : syncSeq;
      final replace =
          local == null ||
          syncSeq >= local.syncSeq ||
          local.syncStatus != LocalSyncStatus.synced;
      final displaced = remaining.isNotEmpty || !replace
          ? adjudicated?.payload
          : local?.payload;
      if (displaced != null) {
        await database
            .into(database.localSnapshots)
            .insert(
              LocalSnapshotsCompanion.insert(
                scope: scope,
                entityType: entityType,
                entityId: entityId,
                payload: displaced,
                replacedBySeq: Value(syncSeq),
                createdAtEpoch: now,
                expiresAtEpoch: now + _snapshotTtlSeconds,
              ),
            );
      }
      if (adjudicated != null) {
        await (database.delete(database.mutations)..where(
              (table) =>
                  table.scope.equals(scope) &
                  table.mutationId.equals(adjudicated.mutationId),
            ))
            .go();
      }
      await _rebase(scope, entityType, entityId, seq);
      if (remaining.isNotEmpty) {
        if (local != null) {
          await (database.update(database.localEntities)..where(
                (table) =>
                    table.scope.equals(scope) &
                    table.entityType.equals(entityType) &
                    table.entityId.equals(entityId),
              ))
              .write(
                LocalEntitiesCompanion(
                  syncSeq: Value(seq),
                  syncStatus: Value(_queueStatus(remaining)),
                ),
              );
        }
      } else if (replace && serverVersion['deleted_at'] != null) {
        await (database.delete(database.localEntities)..where(
              (table) =>
                  table.scope.equals(scope) &
                  table.entityType.equals(entityType) &
                  table.entityId.equals(entityId),
            ))
            .go();
      } else if (replace) {
        await _upsertEntity(
          scope: scope,
          entityType: entityType,
          entityId: entityId,
          payloadText: serverText,
          syncSeq: seq,
          syncStatus: LocalSyncStatus.synced,
          dueAtEpoch: _dueAtEpoch(entityType, serverPayload),
        );
      }
      await (database.delete(
        database.localSnapshots,
      )..where((table) => table.expiresAtEpoch.isSmallerThanValue(now))).go();
    });
  }

  @override
  Future<void> applyDuplicate({
    required String scope,
    required String entityType,
    required String discardedEntityId,
    required String existingEntityId,
    required JsonObject serverVersion,
    required int syncSeq,
  }) async {
    await database.transaction(() async {
      final discarded = await _entityMutations(
        scope,
        entityType,
        discardedEntityId,
      );
      for (final row in discarded) {
        await (database.delete(
          database.mutations,
        )..where((table) => table.mutationId.equals(row.mutationId))).go();
      }
      await (database.delete(database.localEntities)..where(
            (table) =>
                table.scope.equals(scope) &
                table.entityType.equals(entityType) &
                table.entityId.equals(discardedEntityId),
          ))
          .go();

      final local = await _entityRow(scope, entityType, existingEntityId);
      final queue = await _entityMutations(scope, entityType, existingEntityId);
      final seq = local != null && local.syncSeq > syncSeq
          ? local.syncSeq
          : syncSeq;
      await _rebase(scope, entityType, existingEntityId, seq);
      if (queue.isNotEmpty) {
        if (local != null) {
          await (database.update(database.localEntities)..where(
                (table) =>
                    table.scope.equals(scope) &
                    table.entityType.equals(entityType) &
                    table.entityId.equals(existingEntityId),
              ))
              .write(
                LocalEntitiesCompanion(
                  syncSeq: Value(seq),
                  syncStatus: Value(_queueStatus(queue)),
                ),
              );
        }
        return;
      }
      final payload = _withEntityId(
        serverVersion,
        entityType,
        existingEntityId,
      );
      await _upsertEntity(
        scope: scope,
        entityType: entityType,
        entityId: existingEntityId,
        payloadText: jsonEncode(payload),
        syncSeq: seq,
        syncStatus: LocalSyncStatus.synced,
        dueAtEpoch: _dueAtEpoch(entityType, payload),
      );
    });
  }

  @override
  Future<void> applyChanges(
    String scope,
    List<PullChange> changes,
    int nextCursor,
  ) async {
    final ordered = [...changes]
      ..sort((left, right) => left.syncSeq.compareTo(right.syncSeq));
    await database.transaction(() async {
      for (final change in ordered) {
        final local = await _entityRow(
          scope,
          change.entityType,
          change.entityId,
        );
        final queue = await _entityMutations(
          scope,
          change.entityType,
          change.entityId,
        );
        if (queue.isNotEmpty ||
            (local != null && local.syncStatus != LocalSyncStatus.synced)) {
          final seq = local != null && local.syncSeq > change.syncSeq
              ? local.syncSeq
              : change.syncSeq;
          await _rebase(scope, change.entityType, change.entityId, seq);
          if (local != null) {
            await (database.update(database.localEntities)..where(
                  (table) =>
                      table.scope.equals(scope) &
                      table.entityType.equals(change.entityType) &
                      table.entityId.equals(change.entityId),
                ))
                .write(LocalEntitiesCompanion(syncSeq: Value(seq)));
          }
          continue;
        }
        if (local != null && local.syncSeq > change.syncSeq) continue;
        if (change.op == SyncOps.delete) {
          await (database.delete(database.localEntities)..where(
                (table) =>
                    table.scope.equals(scope) &
                    table.entityType.equals(change.entityType) &
                    table.entityId.equals(change.entityId),
              ))
              .go();
          continue;
        }

        if (change.op != SyncOps.upsert &&
            change.op != SyncOps.create &&
            change.op != SyncOps.update) {
          throw StateError('Unsupported pull op: ${change.op}');
        }
        final payload = change.payload;
        if (payload == null) {
          throw StateError(
            'Missing payload for ${change.entityType}/${change.entityId}.',
          );
        }
        final normalized = _withEntityId(
          payload,
          change.entityType,
          change.entityId,
        );
        await _upsertEntity(
          scope: scope,
          entityType: change.entityType,
          entityId: change.entityId,
          payloadText: jsonEncode(normalized),
          syncSeq: change.syncSeq,
          syncStatus: LocalSyncStatus.synced,
          dueAtEpoch: _dueAtEpoch(change.entityType, normalized),
        );
      }
      await _upsertCursor(scope, nextCursor);
    });
  }

  @override
  Future<void> rebuildScope(String scope) async {
    await database.transaction(() async {
      final rows = await (database.select(
        database.localEntities,
      )..where((table) => table.scope.equals(scope))).get();
      for (final row in rows) {
        if (row.syncStatus == LocalSyncStatus.synced &&
            (await _entityMutations(
              scope,
              row.entityType,
              row.entityId,
            )).isEmpty) {
          await (database.delete(database.localEntities)..where(
                (table) =>
                    table.scope.equals(scope) &
                    table.entityType.equals(row.entityType) &
                    table.entityId.equals(row.entityId),
              ))
              .go();
        }
      }
      await _upsertCursor(scope, 0);
    });
  }

  Future<List<MutationRow>> _entityMutations(
    String scope,
    String type,
    String id,
  ) {
    return (database.select(database.mutations)
          ..where(
            (table) =>
                table.scope.equals(scope) &
                table.entityType.equals(type) &
                table.entityId.equals(id),
          )
          ..orderBy([(table) => OrderingTerm.asc(table.enqueueOrder)]))
        .get();
  }

  static String _queueStatus(List<MutationRow> queue) =>
      queue.any((row) => row.status == LocalSyncStatus.pending)
      ? LocalSyncStatus.pending
      : queue.isNotEmpty
      ? LocalSyncStatus.failed
      : LocalSyncStatus.synced;

  Future<void> _rebase(String scope, String type, String id, int seq) async {
    await (database.update(database.mutations)..where(
          (table) =>
              table.scope.equals(scope) &
              table.entityType.equals(type) &
              table.entityId.equals(id) &
              table.baseSeq.isSmallerThanValue(seq),
        ))
        .write(MutationsCompanion(baseSeq: Value(seq)));
  }

  @override
  Future<void> applyLocalMutation(String scope, Mutation mutation) async {
    final isDelete = mutation.op == SyncOps.delete;
    final payload = isDelete
        ? null
        : _withEntityId(
            mutation.payload ??
                (throw ArgumentError.value(
                  mutation.payload,
                  'payload',
                  'A non-delete local mutation requires a payload.',
                )),
            mutation.entityType,
            mutation.entityId,
          );
    final payloadText = payload == null ? null : jsonEncode(payload);
    final queuedMutation = payload == null
        ? mutation
        : mutation.copyWith(payload: payload);
    await database.transaction(() async {
      final existing = await _entityRow(
        scope,
        mutation.entityType,
        mutation.entityId,
      );
      await database
          .into(database.mutations)
          .insert(
            MutationsCompanion.insert(
              scope: scope,
              mutationId: queuedMutation.mutationId,
              entityType: queuedMutation.entityType,
              entityId: queuedMutation.entityId,
              op: queuedMutation.op,
              baseSeq: Value(queuedMutation.baseSeq),
              clientUpdatedAt: formatRfc3339(queuedMutation.clientUpdatedAt)!,
              payload: Value(payloadText),
              status: const Value(LocalSyncStatus.pending),
              failureCode: const Value(''),
              failureMessage: const Value(''),
            ),
            mode: InsertMode.insertOrReplace,
          );
      if (isDelete) {
        await (database.delete(database.localEntities)..where(
              (table) =>
                  table.scope.equals(scope) &
                  table.entityType.equals(mutation.entityType) &
                  table.entityId.equals(mutation.entityId),
            ))
            .go();
      } else {
        await _upsertEntity(
          scope: scope,
          entityType: mutation.entityType,
          entityId: mutation.entityId,
          payloadText: payloadText!,
          syncSeq: existing != null && existing.syncSeq > mutation.baseSeq
              ? existing.syncSeq
              : mutation.baseSeq,
          syncStatus: LocalSyncStatus.pending,
          dueAtEpoch: _dueAtEpoch(mutation.entityType, payload!),
        );
      }
    });
  }

  @override
  Future<void> clearScope(String scope) async {
    await database.transaction(() async {
      await (database.delete(
        database.localEntities,
      )..where((table) => table.scope.equals(scope))).go();
      await (database.delete(
        database.mutations,
      )..where((table) => table.scope.equals(scope))).go();
      await (database.delete(
        database.syncStates,
      )..where((table) => table.scope.equals(scope))).go();
    });
  }

  @override
  Future<void> resetAll() async {
    await database.transaction(() async {
      await database.delete(database.localEntities).go();
      await database.delete(database.mutations).go();
      await database.delete(database.localSnapshots).go();
      await database.delete(database.syncStates).go();
      await database.customStatement('DELETE FROM pending_uploads');
    });
  }

  @override
  Future<List<Mistake>> fetchMistakes() async {
    final query = database.select(database.localEntities)
      ..where(
        (table) =>
            table.scope.equals(SyncScopes.userData) &
            table.entityType.isIn(_mistakeTypes),
      )
      ..orderBy([
        (table) => OrderingTerm.desc(table.syncSeq),
        (table) => OrderingTerm.asc(table.entityId),
      ]);
    final rows = await query.get();
    return rows
        .map((row) => Mistake.fromJson(_decodePayload(row.payload)))
        .toList(growable: false);
  }

  @override
  Future<List<Tag>> fetchTags() async {
    final rows = await _entitiesOfType(SyncScopes.userData, _tagTypes);
    final tags = rows
        .map((row) => Tag.fromJson(_decodePayload(row.payload)))
        .toList();
    tags.sort((left, right) {
      final byOrder = left.sortOrder.compareTo(right.sortOrder);
      if (byOrder != 0) {
        return byOrder;
      }
      final byName = left.name.compareTo(right.name);
      return byName != 0 ? byName : left.id.compareTo(right.id);
    });
    return tags;
  }

  @override
  Future<List<Subject>> fetchSubjects() async {
    final rows = await _entitiesOfType(SyncScopes.catalog, _subjectTypes);
    return rows
        .map((row) => Subject.fromJson(_decodePayload(row.payload)))
        .toList(growable: false);
  }

  @override
  Future<List<KnowledgePoint>> fetchKnowledgePoints() async {
    final rows = await _entitiesOfType(
      SyncScopes.catalog,
      _knowledgePointTypes,
    );
    return rows
        .map((row) => KnowledgePoint.fromJson(_decodePayload(row.payload)))
        .toList(growable: false);
  }

  @override
  Future<List<KnowledgeEdge>> fetchKnowledgeEdges() async {
    final rows = await _entitiesOfType(SyncScopes.catalog, _knowledgeEdgeTypes);
    return rows
        .map((row) => KnowledgeEdge.fromJson(_decodePayload(row.payload)))
        .toList(growable: false);
  }

  @override
  Future<List<Curriculum>> fetchCurricula() async {
    final rows = await _entitiesOfType(SyncScopes.catalog, _curriculumTypes);
    return rows
        .map((row) => Curriculum.fromJson(_decodePayload(row.payload)))
        .toList(growable: false);
  }

  @override
  Future<List<KpMappingRecord>> fetchKpMappings() async {
    final rows = await _entitiesOfType(SyncScopes.catalog, _kpMappingTypes);
    return rows
        .map((row) => KpMappingRecord.fromJson(_decodePayload(row.payload)))
        .toList(growable: false);
  }

  @override
  Future<List<ReviewPlan>> fetchDueReviewPlans({
    DateTime? now,
    int limit = 50,
  }) async {
    if (limit <= 0) {
      return const [];
    }
    final epoch = _epochSeconds(now ?? _clock());
    final query = database.select(database.localEntities)
      ..where(
        (table) =>
            table.scope.equals(SyncScopes.reviewData) &
            table.entityType.isIn(_reviewPlanTypes) &
            table.dueAtEpoch.isNotNull() &
            table.dueAtEpoch.isSmallerOrEqualValue(epoch),
      )
      ..orderBy([
        (table) => OrderingTerm.asc(table.dueAtEpoch),
        (table) => OrderingTerm.asc(table.entityId),
      ])
      ..limit(limit);
    final rows = await query.get();
    return rows
        .map((row) => ReviewPlan.fromJson(_decodePayload(row.payload)))
        .toList(growable: false);
  }

  @override
  Future<List<PracticeSet>> fetchPracticeSets() async {
    final query = database.select(database.localEntities)
      ..where(
        (table) =>
            table.scope.equals(SyncScopes.practiceData) &
            table.entityType.isIn(_practiceSetTypes),
      )
      ..orderBy([
        (table) => OrderingTerm.desc(table.syncSeq),
        (table) => OrderingTerm.asc(table.entityId),
      ]);
    final rows = await query.get();
    return rows
        .map((row) => PracticeSet.fromJson(_decodePayload(row.payload)))
        .toList(growable: false);
  }

  @override
  Future<List<PracticeItem>> fetchPracticeItems(String setId) async {
    final rows = await _entitiesOfType(
      SyncScopes.practiceData,
      _practiceItemTypes,
    );
    final filtered = rows
        .where((row) => _decodePayload(row.payload)['set_id'] == setId)
        .toList();
    filtered.sort((left, right) {
      final leftSeq = tryJsonInt(_decodePayload(left.payload)['seq']) ?? 0;
      final rightSeq = tryJsonInt(_decodePayload(right.payload)['seq']) ?? 0;
      final bySeq = leftSeq.compareTo(rightSeq);
      return bySeq != 0 ? bySeq : left.entityId.compareTo(right.entityId);
    });
    return filtered
        .map((row) => PracticeItem.fromJson(_decodePayload(row.payload)))
        .toList(growable: false);
  }

  @override
  Future<List<GeneratedProblem>> generatedProblemsByIds(
    Iterable<String> ids,
  ) async {
    final uniqueIds = ids.toSet().toList(growable: false);
    if (uniqueIds.isEmpty) {
      return const [];
    }
    final query = database.select(database.localEntities)
      ..where(
        (table) =>
            table.scope.equals(SyncScopes.practiceData) &
            table.entityType.isIn(_generatedProblemTypes) &
            table.entityId.isIn(uniqueIds),
      );
    final rows = await query.get();
    final byId = <String, GeneratedProblem>{};
    for (final row in rows) {
      byId[row.entityId] = GeneratedProblem.fromJson(
        _decodePayload(row.payload),
      );
    }
    return uniqueIds
        .map((id) => byId[id])
        .whereType<GeneratedProblem>()
        .toList(growable: false);
  }

  @override
  Future<List<PracticeAttempt>> fetchPracticeAttempts() async {
    final query = database.select(database.localEntities)
      ..where(
        (table) =>
            table.scope.equals(SyncScopes.practiceData) &
            table.entityType.isIn(_practiceAttemptTypes),
      )
      ..orderBy([
        (table) => OrderingTerm.desc(table.syncSeq),
        (table) => OrderingTerm.asc(table.entityId),
      ]);
    final rows = await query.get();
    return rows
        .map((row) => PracticeAttempt.fromJson(_decodePayload(row.payload)))
        .toList(growable: false);
  }

  @override
  Future<List<Mistake>> mistakesByIds(Iterable<String> ids) async {
    final uniqueIds = ids.toSet().toList(growable: false);
    if (uniqueIds.isEmpty) {
      return const [];
    }
    final query = database.select(database.localEntities)
      ..where(
        (table) =>
            table.scope.equals(SyncScopes.userData) &
            table.entityType.isIn(_mistakeTypes) &
            table.entityId.isIn(uniqueIds),
      );
    final rows = await query.get();
    final byId = <String, Mistake>{};
    for (final row in rows) {
      byId[row.entityId] = Mistake.fromJson(_decodePayload(row.payload));
    }
    return uniqueIds
        .map((id) => byId[id])
        .whereType<Mistake>()
        .toList(growable: false);
  }

  @override
  Future<List<LocalSnapshot>> fetchConflictSnapshots(
    String scope,
    String entityType,
    String entityId,
  ) async {
    final query = database.select(database.localSnapshots)
      ..where(
        (table) =>
            table.scope.equals(scope) &
            table.entityType.equals(entityType) &
            table.entityId.equals(entityId),
      )
      ..orderBy([
        (table) => OrderingTerm.desc(table.createdAtEpoch),
        (table) => OrderingTerm.desc(table.id),
      ]);
    final rows = await query.get();
    return rows
        .map(
          (row) => LocalSnapshot(
            scope: row.scope,
            entityType: row.entityType,
            entityId: row.entityId,
            payload: _decodePayload(row.payload),
            replacedBySeq: row.replacedBySeq,
            createdAtEpoch: row.createdAtEpoch,
            expiresAtEpoch: row.expiresAtEpoch,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<List<DeadMutation>> fetchDeadMutations() async {
    final query = database.select(database.mutations)
      ..where((table) => table.status.equals(LocalSyncStatus.failed))
      ..orderBy([(table) => OrderingTerm.asc(table.enqueueOrder)]);
    final rows = await query.get();
    return rows
        .map(
          (row) => DeadMutation(
            scope: row.scope,
            mutation: _mutationFromRow(row),
            failureCode: row.failureCode,
            failureMessage: row.failureMessage,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<void> retryFailedMutation(String scope, String mutationId) async {
    await database.transaction(() async {
      final mutation = await _mutationRow(scope, mutationId);
      if (mutation == null || mutation.status != LocalSyncStatus.failed) {
        return;
      }
      await (database.update(database.mutations)..where(
            (table) =>
                table.scope.equals(scope) & table.mutationId.equals(mutationId),
          ))
          .write(
            const MutationsCompanion(
              status: Value(LocalSyncStatus.pending),
              failureCode: Value(''),
              failureMessage: Value(''),
            ),
          );
      await (database.update(database.localEntities)..where(
            (table) =>
                table.scope.equals(scope) &
                table.entityType.equals(mutation.entityType) &
                table.entityId.equals(mutation.entityId),
          ))
          .write(
            const LocalEntitiesCompanion(
              syncStatus: Value(LocalSyncStatus.pending),
            ),
          );
    });
  }

  @override
  Future<void> discardFailedMutation(String scope, String mutationId) async {
    await database.transaction(() async {
      final mutation = await _mutationRow(scope, mutationId);
      if (mutation == null || mutation.status != LocalSyncStatus.failed) {
        return;
      }
      await (database.delete(database.mutations)..where(
            (table) =>
                table.scope.equals(scope) & table.mutationId.equals(mutationId),
          ))
          .go();
      if (mutation.op == SyncOps.create) {
        await (database.delete(database.localEntities)..where(
              (table) =>
                  table.scope.equals(scope) &
                  table.entityType.equals(mutation.entityType) &
                  table.entityId.equals(mutation.entityId),
            ))
            .go();
        return;
      }
      await (database.update(database.localEntities)..where(
            (table) =>
                table.scope.equals(scope) &
                table.entityType.equals(mutation.entityType) &
                table.entityId.equals(mutation.entityId),
          ))
          .write(
            const LocalEntitiesCompanion(
              syncStatus: Value(LocalSyncStatus.synced),
            ),
          );
    });
  }

  @override
  Future<Map<String, int>> deadMutationCounts() async {
    final rows = await database
        .customSelect(
          'SELECT scope, COUNT(*) AS cnt FROM mutations '
          'WHERE status = ? GROUP BY scope',
          variables: [Variable.withString(LocalSyncStatus.failed)],
        )
        .get();
    return {
      for (final row in rows) row.read<String>('scope'): row.read<int>('cnt'),
    };
  }

  @override
  Future<void> clearAllSnapshots() async {
    await database.delete(database.localSnapshots).go();
  }

  @override
  Future<void> savePendingUpload(PendingUpload upload) async {
    await database.customInsert(
      'INSERT OR REPLACE INTO pending_uploads (id, subject_id, difficulty, '
      'file_path, file_name, file_extension, mime_type, width, height, '
      'byte_length, state, object_key, upload_url, upload_expires_at_epoch, '
      'object_uploaded, attempts, next_attempt_at_epoch, last_error, '
      'created_at_epoch, updated_at_epoch) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withString(upload.id),
        Variable.withInt(upload.subjectId),
        Variable.withInt(upload.difficulty),
        Variable.withString(upload.filePath),
        Variable.withString(upload.fileName),
        Variable.withString(upload.fileExtension),
        Variable.withString(upload.mimeType),
        Variable.withInt(upload.width),
        Variable.withInt(upload.height),
        Variable.withInt(upload.byteLength),
        Variable.withString(upload.state.wire),
        Variable.withString(upload.objectKey),
        Variable.withString(upload.uploadUrl),
        Variable<int>(_epoch(upload.uploadExpiresAt)),
        Variable.withInt(upload.objectUploaded ? 1 : 0),
        Variable.withInt(upload.attempts),
        Variable<int>(_epoch(upload.nextAttemptAt)),
        Variable.withString(upload.lastError),
        Variable.withInt(_epoch(upload.createdAt)!),
        Variable.withInt(_epoch(upload.updatedAt)!),
      ],
    );
  }

  @override
  Future<PendingUpload?> getPendingUpload(String id) async {
    final rows = await database
        .customSelect(
          'SELECT * FROM pending_uploads WHERE id = ?',
          variables: [Variable.withString(id)],
        )
        .get();
    return rows.isEmpty ? null : _pendingUpload(rows.first);
  }

  @override
  Future<List<PendingUpload>> fetchPendingUploads() async {
    final rows = await database
        .customSelect(
          'SELECT * FROM pending_uploads ORDER BY created_at_epoch, id',
        )
        .get();
    return List.unmodifiable(rows.map(_pendingUpload));
  }

  @override
  Future<void> deletePendingUpload(String id) async {
    await database.customUpdate(
      'DELETE FROM pending_uploads WHERE id = ?',
      variables: [Variable.withString(id)],
    );
  }

  static int? _epoch(DateTime? value) => value?.toUtc().millisecondsSinceEpoch;

  static DateTime? _fromEpoch(int? value) => value == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);

  static PendingUpload _pendingUpload(QueryRow row) {
    return PendingUpload(
      id: row.read<String>('id'),
      subjectId: row.read<int>('subject_id'),
      difficulty: row.read<int>('difficulty'),
      filePath: row.read<String>('file_path'),
      fileName: row.read<String>('file_name'),
      fileExtension: row.read<String>('file_extension'),
      mimeType: row.read<String>('mime_type'),
      width: row.read<int>('width'),
      height: row.read<int>('height'),
      byteLength: row.read<int>('byte_length'),
      createdAt: _fromEpoch(row.read<int>('created_at_epoch'))!,
      updatedAt: _fromEpoch(row.read<int>('updated_at_epoch'))!,
      state: PendingUploadState.parse(row.read<String>('state')),
      objectKey: row.read<String>('object_key'),
      uploadUrl: row.read<String>('upload_url'),
      uploadExpiresAt: _fromEpoch(row.read<int?>('upload_expires_at_epoch')),
      objectUploaded: row.read<int>('object_uploaded') != 0,
      attempts: row.read<int>('attempts'),
      nextAttemptAt: _fromEpoch(row.read<int?>('next_attempt_at_epoch')),
      lastError: row.read<String>('last_error'),
    );
  }

  Future<void> close() => database.close();

  Future<MutationRow?> _mutationRow(String scope, String mutationId) {
    final query = database.select(database.mutations)
      ..where(
        (table) =>
            table.scope.equals(scope) & table.mutationId.equals(mutationId),
      );
    return query.getSingleOrNull();
  }

  Future<LocalEntityRow?> _entityRow(
    String scope,
    String entityType,
    String entityId,
  ) {
    final query = database.select(database.localEntities)
      ..where(
        (table) =>
            table.scope.equals(scope) &
            table.entityType.equals(entityType) &
            table.entityId.equals(entityId),
      );
    return query.getSingleOrNull();
  }

  Future<List<LocalEntityRow>> _entitiesOfType(
    String scope,
    List<String> entityTypes,
  ) {
    final query = database.select(database.localEntities)
      ..where(
        (table) =>
            table.scope.equals(scope) & table.entityType.isIn(entityTypes),
      )
      ..orderBy([
        (table) => OrderingTerm.asc(table.entityType),
        (table) => OrderingTerm.asc(table.entityId),
      ]);
    return query.get();
  }

  Future<void> _upsertEntity({
    required String scope,
    required String entityType,
    required String entityId,
    required String payloadText,
    required int syncSeq,
    required String syncStatus,
    required int? dueAtEpoch,
  }) {
    return database
        .into(database.localEntities)
        .insert(
          LocalEntitiesCompanion.insert(
            scope: scope,
            entityType: entityType,
            entityId: entityId,
            payload: payloadText,
            syncSeq: Value(syncSeq),
            syncStatus: Value(syncStatus),
            dueAtEpoch: Value(dueAtEpoch),
          ),
          mode: InsertMode.insertOrReplace,
        );
  }

  Future<void> _upsertCursor(String scope, int cursor) {
    return database
        .into(database.syncStates)
        .insert(
          SyncStatesCompanion.insert(
            scope: scope,
            cursor: Value(cursor),
            lastSyncedAtEpoch: Value(_epochSeconds(_clock())),
          ),
          mode: InsertMode.insertOrReplace,
        );
  }

  Mutation _mutationFromRow(MutationRow row) {
    final payload = row.payload;
    return Mutation(
      mutationId: row.mutationId,
      entityType: row.entityType,
      entityId: row.entityId,
      op: row.op,
      baseSeq: row.baseSeq,
      clientUpdatedAt: DateTime.parse(row.clientUpdatedAt),
      payload: payload == null ? null : _decodePayload(payload),
    );
  }

  LocalEntity _localEntityFromRow(LocalEntityRow row) {
    return LocalEntity(
      scope: row.scope,
      entityType: row.entityType,
      entityId: row.entityId,
      payload: _decodePayload(row.payload),
      syncSeq: row.syncSeq,
      syncStatus: row.syncStatus,
      dueAtEpoch: row.dueAtEpoch,
    );
  }

  static JsonObject _decodePayload(String text) {
    return asJsonObject(jsonDecode(text));
  }

  static JsonObject _withEntityId(
    JsonObject payload,
    String entityType,
    String entityId,
  ) {
    final normalized = <String, dynamic>{...payload};
    normalized.putIfAbsent('id', () {
      const numericTypes = {
        'subject',
        'subjects',
        'knowledge_point',
        'knowledge_points',
        'knowledge_edge',
        'knowledge_edges',
        'curriculum',
        'curricula',
        'kp_mapping',
        'kp_mappings',
        'competition_track',
        'competition_node',
        'competition_edge',
      };
      return numericTypes.contains(entityType)
          ? int.tryParse(entityId) ?? entityId
          : entityId;
    });
    return normalized;
  }

  static int? _dueAtEpoch(String entityType, JsonObject payload) {
    if (!_reviewPlanTypes.contains(entityType)) {
      return null;
    }
    final value = payload['next_review_at'];
    if (value is! String || value.isEmpty) {
      return null;
    }
    final date = DateTime.tryParse(value);
    return date == null ? null : _epochSeconds(date);
  }

  static int _epochSeconds(DateTime value) {
    return value.toUtc().millisecondsSinceEpoch ~/ 1000;
  }
}
