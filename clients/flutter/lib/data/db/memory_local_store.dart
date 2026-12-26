import 'dart:convert';

import '../../core/models/catalog.dart';
import '../../core/models/curriculum.dart';
import '../../core/models/json_utils.dart';
import '../../core/models/mistake.dart';
import '../../core/models/practice.dart';
import '../../core/models/review.dart';
import '../../core/models/sync.dart';
import '../../core/upload/pending_upload.dart';
import 'local_store.dart';

class InMemoryLocalStore implements LocalStore {
  InMemoryLocalStore({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Map<String, int> _cursors = {};
  final Map<_EntityKey, LocalEntity> _entities = {};
  final Map<String, List<_MemoryMutation>> _mutations = {};
  final List<LocalSnapshot> _snapshots = [];
  final Map<String, PendingUpload> _pendingUploads = {};
  int _nextEnqueueOrder = 0;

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

  List<LocalSnapshot> get snapshots => List.unmodifiable(_snapshots);

  @override
  Future<int> cursor(String scope) async => _cursors[scope] ?? 0;

  @override
  Future<void> setCursor(String scope, int cursor) async {
    _cursors[scope] = cursor;
  }

  @override
  Future<List<Mutation>> pendingMutations(
    String scope, [
    int limit = 200,
  ]) async {
    if (limit <= 0) {
      return const [];
    }
    final pending = _mutations[scope]
        ?.where((entry) => entry.status == LocalSyncStatus.pending)
        .toList();
    if (pending == null) {
      return const [];
    }
    pending.sort((left, right) => left.order.compareTo(right.order));
    return pending
        .take(limit)
        .map((entry) => entry.mutation)
        .toList(growable: false);
  }

  @override
  Future<void> markSynced(String scope, String mutationId, int syncSeq) async {
    final queue = _mutations[scope];
    if (queue == null) {
      return;
    }
    final index = queue.indexWhere(
      (entry) => entry.mutation.mutationId == mutationId,
    );
    if (index < 0) {
      return;
    }
    final mutation = queue.removeAt(index).mutation;
    final key = _EntityKey(scope, mutation.entityType, mutation.entityId);
    final entity = _entities[key];
    final seq = entity != null && entity.syncSeq > syncSeq
        ? entity.syncSeq
        : syncSeq;
    _rebase(scope, mutation.entityType, mutation.entityId, seq);
    if (entity != null) {
      _entities[key] = _replaceEntity(
        entity,
        syncSeq: seq,
        syncStatus: _queueStatus(
          _entityMutations(scope, mutation.entityType, mutation.entityId),
        ),
      );
    }
  }

  @override
  Future<void> markFailed(
    String scope,
    String mutationId, {
    String code = '',
    String message = '',
  }) async {
    final queue = _mutations[scope];
    if (queue == null) {
      return;
    }
    final index = queue.indexWhere(
      (entry) => entry.mutation.mutationId == mutationId,
    );
    if (index < 0) {
      return;
    }
    final entry = queue[index];
    queue[index] = entry.copyWith(
      status: LocalSyncStatus.failed,
      failureCode: code,
      failureMessage: message,
    );
    final mutation = entry.mutation;
    final key = _EntityKey(scope, mutation.entityType, mutation.entityId);
    final entity = _entities[key];
    if (entity != null) {
      _entities[key] = _replaceEntity(
        entity,
        syncStatus: _queueStatus(
          _entityMutations(scope, mutation.entityType, mutation.entityId),
        ),
      );
    }
  }

  @override
  Future<LocalEntity?> getEntity(
    String scope,
    String entityType,
    String entityId,
  ) async {
    return _entities[_EntityKey(scope, entityType, entityId)];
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
    jsonEncode(serverPayload);
    final now = _epochSeconds(_clock());
    final key = _EntityKey(scope, entityType, entityId);
    final local = _entities[key];
    final queue = _entityMutations(scope, entityType, entityId);
    final adjudicated = queue
        .where(
          (entry) => mutationId == null
              ? entry.status == LocalSyncStatus.pending
              : entry.mutation.mutationId == mutationId,
        )
        .firstOrNull;
    final remaining = queue.where((entry) => entry != adjudicated).toList();
    final seq = local != null && local.syncSeq > syncSeq
        ? local.syncSeq
        : syncSeq;
    final replace =
        local == null ||
        syncSeq >= local.syncSeq ||
        local.syncStatus != LocalSyncStatus.synced;
    final displaced = remaining.isNotEmpty || !replace
        ? adjudicated?.mutation.payload
        : local?.payload;
    if (displaced != null) {
      _snapshots.add(
        LocalSnapshot(
          scope: scope,
          entityType: entityType,
          entityId: entityId,
          payload: displaced,
          replacedBySeq: syncSeq,
          createdAtEpoch: now,
          expiresAtEpoch: now + _snapshotTtlSeconds,
        ),
      );
    }
    _mutations[scope]?.remove(adjudicated);
    _rebase(scope, entityType, entityId, seq);
    if (remaining.isNotEmpty) {
      if (local != null) {
        _entities[key] = _replaceEntity(
          local,
          syncSeq: seq,
          syncStatus: _queueStatus(remaining),
        );
      }
    } else if (replace && serverVersion['deleted_at'] != null) {
      _entities.remove(key);
    } else if (replace) {
      _entities[key] = LocalEntity(
        scope: scope,
        entityType: entityType,
        entityId: entityId,
        payload: serverPayload,
        syncSeq: seq,
        syncStatus: LocalSyncStatus.synced,
        dueAtEpoch: _dueAtEpoch(entityType, serverPayload),
      );
    }
    _snapshots.removeWhere((snapshot) => snapshot.expiresAtEpoch < now);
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
    _mutations[scope]?.removeWhere(
      (entry) =>
          entry.mutation.entityType == entityType &&
          entry.mutation.entityId == discardedEntityId,
    );
    _entities.remove(_EntityKey(scope, entityType, discardedEntityId));
    final key = _EntityKey(scope, entityType, existingEntityId);
    final local = _entities[key];
    final queue = _entityMutations(scope, entityType, existingEntityId);
    final seq = local != null && local.syncSeq > syncSeq
        ? local.syncSeq
        : syncSeq;
    _rebase(scope, entityType, existingEntityId, seq);
    if (queue.isNotEmpty) {
      if (local != null) {
        _entities[key] = _replaceEntity(
          local,
          syncSeq: seq,
          syncStatus: _queueStatus(queue),
        );
      }
      return;
    }
    final payload = _withEntityId(serverVersion, entityType, existingEntityId);
    _entities[key] = LocalEntity(
      scope: scope,
      entityType: entityType,
      entityId: existingEntityId,
      payload: payload,
      syncSeq: seq,
      syncStatus: LocalSyncStatus.synced,
      dueAtEpoch: _dueAtEpoch(entityType, payload),
    );
  }

  @override
  Future<void> applyChanges(
    String scope,
    List<PullChange> changes,
    int nextCursor,
  ) async {
    final ordered = [...changes]
      ..sort((left, right) => left.syncSeq.compareTo(right.syncSeq));
    final updated = Map<_EntityKey, LocalEntity>.of(_entities);
    final rebases = <_EntityKey, int>{};
    for (final change in ordered) {
      final key = _EntityKey(scope, change.entityType, change.entityId);
      final local = updated[key];
      final queue = _entityMutations(scope, change.entityType, change.entityId);
      if (queue.isNotEmpty ||
          (local != null && local.syncStatus != LocalSyncStatus.synced)) {
        final seq = local != null && local.syncSeq > change.syncSeq
            ? local.syncSeq
            : change.syncSeq;
        rebases[key] = seq;
        if (local != null) updated[key] = _replaceEntity(local, syncSeq: seq);
        continue;
      }
      if (local != null && local.syncSeq > change.syncSeq) continue;
      if (change.op == SyncOps.delete) {
        updated.remove(key);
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
      jsonEncode(normalized);
      updated[key] = LocalEntity(
        scope: scope,
        entityType: change.entityType,
        entityId: change.entityId,
        payload: normalized,
        syncSeq: change.syncSeq,
        syncStatus: LocalSyncStatus.synced,
        dueAtEpoch: _dueAtEpoch(change.entityType, normalized),
      );
    }
    _entities
      ..clear()
      ..addAll(updated);
    for (final entry in rebases.entries) {
      _rebase(scope, entry.key.entityType, entry.key.entityId, entry.value);
    }
    _cursors[scope] = nextCursor;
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
    if (payload != null) {
      jsonEncode(payload);
    }
    final queuedMutation = Mutation(
      mutationId: mutation.mutationId,
      entityType: mutation.entityType,
      entityId: mutation.entityId,
      op: mutation.op,
      baseSeq: mutation.baseSeq,
      clientUpdatedAt: mutation.clientUpdatedAt,
      payload: payload,
    );
    final key = _EntityKey(scope, mutation.entityType, mutation.entityId);
    final existing = _entities[key];
    final queue = _mutations.putIfAbsent(scope, () => []);
    queue.removeWhere(
      (entry) => entry.mutation.mutationId == mutation.mutationId,
    );
    queue.add(
      _MemoryMutation(
        mutation: queuedMutation,
        status: LocalSyncStatus.pending,
        order: _nextEnqueueOrder++,
      ),
    );
    if (isDelete) {
      _entities.remove(key);
    } else {
      _entities[key] = LocalEntity(
        scope: scope,
        entityType: mutation.entityType,
        entityId: mutation.entityId,
        payload: payload!,
        syncSeq: existing != null && existing.syncSeq > mutation.baseSeq
            ? existing.syncSeq
            : mutation.baseSeq,
        syncStatus: LocalSyncStatus.pending,
        dueAtEpoch: _dueAtEpoch(mutation.entityType, payload),
      );
    }
  }

  @override
  Future<void> rebuildScope(String scope) async {
    _entities.removeWhere(
      (key, entity) =>
          key.scope == scope &&
          entity.syncStatus == LocalSyncStatus.synced &&
          _entityMutations(scope, key.entityType, key.entityId).isEmpty,
    );
    _cursors[scope] = 0;
  }

  List<_MemoryMutation> _entityMutations(
    String scope,
    String type,
    String id,
  ) =>
      _mutations[scope]
          ?.where(
            (entry) =>
                entry.mutation.entityType == type &&
                entry.mutation.entityId == id,
          )
          .toList() ??
      [];

  static String _queueStatus(List<_MemoryMutation> queue) =>
      queue.any((entry) => entry.status == LocalSyncStatus.pending)
      ? LocalSyncStatus.pending
      : queue.isNotEmpty
      ? LocalSyncStatus.failed
      : LocalSyncStatus.synced;

  void _rebase(String scope, String type, String id, int seq) {
    final queue = _mutations[scope];
    if (queue == null) return;
    for (var index = 0; index < queue.length; index++) {
      final entry = queue[index];
      if (entry.mutation.entityType == type &&
          entry.mutation.entityId == id &&
          entry.mutation.baseSeq < seq) {
        queue[index] = entry.copyWith(
          mutation: entry.mutation.copyWith(baseSeq: seq),
        );
      }
    }
  }

  @override
  Future<void> clearScope(String scope) async {
    _entities.removeWhere((key, _) => key.scope == scope);
    _mutations.remove(scope);
    _cursors.remove(scope);
  }

  @override
  Future<void> resetAll() async {
    _entities.clear();
    _mutations.clear();
    _cursors.clear();
    _snapshots.clear();
    _pendingUploads.clear();
  }

  @override
  Future<void> savePendingUpload(PendingUpload upload) async {
    _pendingUploads[upload.id] = upload;
  }

  @override
  Future<PendingUpload?> getPendingUpload(String id) async =>
      _pendingUploads[id];

  @override
  Future<List<PendingUpload>> fetchPendingUploads() async {
    final all = _pendingUploads.values.toList()
      ..sort((left, right) {
        final byTime = left.createdAt.compareTo(right.createdAt);
        return byTime != 0 ? byTime : left.id.compareTo(right.id);
      });
    return List.unmodifiable(all);
  }

  @override
  Future<void> deletePendingUpload(String id) async {
    _pendingUploads.remove(id);
  }

  @override
  Future<List<Mistake>> fetchMistakes() async {
    final entities = _entitiesOfType(SyncScopes.userData, _mistakeTypes);
    entities.sort((left, right) {
      final bySeq = right.syncSeq.compareTo(left.syncSeq);
      return bySeq != 0 ? bySeq : left.entityId.compareTo(right.entityId);
    });
    return entities
        .map((entity) => Mistake.fromJson(entity.payload))
        .toList(growable: false);
  }

  @override
  Future<List<Tag>> fetchTags() async {
    final tags = _entitiesOfType(
      SyncScopes.userData,
      _tagTypes,
    ).map((entity) => Tag.fromJson(entity.payload)).toList();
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
    return _entitiesOfType(
      SyncScopes.catalog,
      _subjectTypes,
    ).map((entity) => Subject.fromJson(entity.payload)).toList(growable: false);
  }

  @override
  Future<List<KnowledgePoint>> fetchKnowledgePoints() async {
    return _entitiesOfType(SyncScopes.catalog, _knowledgePointTypes)
        .map((entity) => KnowledgePoint.fromJson(entity.payload))
        .toList(growable: false);
  }

  @override
  Future<List<KnowledgeEdge>> fetchKnowledgeEdges() async {
    return _entitiesOfType(SyncScopes.catalog, _knowledgeEdgeTypes)
        .map((entity) => KnowledgeEdge.fromJson(entity.payload))
        .toList(growable: false);
  }

  @override
  Future<List<Curriculum>> fetchCurricula() async {
    return _entitiesOfType(SyncScopes.catalog, _curriculumTypes)
        .map((entity) => Curriculum.fromJson(entity.payload))
        .toList(growable: false);
  }

  @override
  Future<List<KpMappingRecord>> fetchKpMappings() async {
    return _entitiesOfType(SyncScopes.catalog, _kpMappingTypes)
        .map((entity) => KpMappingRecord.fromJson(entity.payload))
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
    final entities = _entitiesOfType(SyncScopes.reviewData, _reviewPlanTypes)
        .where(
          (entity) => entity.dueAtEpoch != null && entity.dueAtEpoch! <= epoch,
        )
        .toList();
    entities.sort((left, right) {
      final byDue = left.dueAtEpoch!.compareTo(right.dueAtEpoch!);
      return byDue != 0 ? byDue : left.entityId.compareTo(right.entityId);
    });
    return entities
        .take(limit)
        .map((entity) => ReviewPlan.fromJson(entity.payload))
        .toList(growable: false);
  }

  @override
  Future<List<PracticeSet>> fetchPracticeSets() async {
    final entities = _entitiesOfType(
      SyncScopes.practiceData,
      _practiceSetTypes,
    );
    entities.sort((left, right) {
      final bySeq = right.syncSeq.compareTo(left.syncSeq);
      return bySeq != 0 ? bySeq : left.entityId.compareTo(right.entityId);
    });
    return entities
        .map((entity) => PracticeSet.fromJson(entity.payload))
        .toList(growable: false);
  }

  @override
  Future<List<PracticeItem>> fetchPracticeItems(String setId) async {
    final entities = _entitiesOfType(
      SyncScopes.practiceData,
      _practiceItemTypes,
    ).where((entity) => entity.payload['set_id'] == setId).toList();
    entities.sort((left, right) {
      final leftSeq = tryJsonInt(left.payload['seq']) ?? 0;
      final rightSeq = tryJsonInt(right.payload['seq']) ?? 0;
      final bySeq = leftSeq.compareTo(rightSeq);
      return bySeq != 0 ? bySeq : left.entityId.compareTo(right.entityId);
    });
    return entities
        .map((entity) => PracticeItem.fromJson(entity.payload))
        .toList(growable: false);
  }

  @override
  Future<List<GeneratedProblem>> generatedProblemsByIds(
    Iterable<String> ids,
  ) async {
    final result = <GeneratedProblem>[];
    for (final id in ids.toSet()) {
      for (final type in _generatedProblemTypes) {
        final entity = _entities[_EntityKey(SyncScopes.practiceData, type, id)];
        if (entity != null) {
          result.add(GeneratedProblem.fromJson(entity.payload));
          break;
        }
      }
    }
    return result;
  }

  @override
  Future<List<PracticeAttempt>> fetchPracticeAttempts() async {
    final attempts = _entitiesOfType(
      SyncScopes.practiceData,
      _practiceAttemptTypes,
    ).map((entity) => PracticeAttempt.fromJson(entity.payload)).toList();
    attempts.sort((left, right) {
      final bySeq = right.syncSeq.compareTo(left.syncSeq);
      return bySeq != 0 ? bySeq : left.id.compareTo(right.id);
    });
    return attempts;
  }

  @override
  Future<List<Mistake>> mistakesByIds(Iterable<String> ids) async {
    final result = <Mistake>[];
    for (final id in ids.toSet()) {
      for (final type in _mistakeTypes) {
        final entity = _entities[_EntityKey(SyncScopes.userData, type, id)];
        if (entity != null) {
          result.add(Mistake.fromJson(entity.payload));
          break;
        }
      }
    }
    return result;
  }

  @override
  Future<List<LocalSnapshot>> fetchConflictSnapshots(
    String scope,
    String entityType,
    String entityId,
  ) async {
    final result = _snapshots
        .where(
          (snapshot) =>
              snapshot.scope == scope &&
              snapshot.entityType == entityType &&
              snapshot.entityId == entityId,
        )
        .toList();
    result.sort((left, right) {
      final byCreated = right.createdAtEpoch.compareTo(left.createdAtEpoch);
      return byCreated != 0
          ? byCreated
          : right.replacedBySeq.compareTo(left.replacedBySeq);
    });
    return List.unmodifiable(result);
  }

  @override
  Future<List<DeadMutation>> fetchDeadMutations() async {
    final result = <DeadMutation>[];
    for (final entry in _mutations.entries) {
      final failed =
          entry.value
              .where((item) => item.status == LocalSyncStatus.failed)
              .toList()
            ..sort((left, right) => left.order.compareTo(right.order));
      result.addAll(
        failed.map(
          (item) => DeadMutation(
            scope: entry.key,
            mutation: item.mutation,
            failureCode: item.failureCode,
            failureMessage: item.failureMessage,
          ),
        ),
      );
    }
    return List.unmodifiable(result);
  }

  @override
  Future<void> retryFailedMutation(String scope, String mutationId) async {
    final queue = _mutations[scope];
    if (queue == null) {
      return;
    }
    final index = queue.indexWhere(
      (entry) => entry.mutation.mutationId == mutationId,
    );
    if (index < 0 || queue[index].status != LocalSyncStatus.failed) {
      return;
    }
    final entry = queue[index];
    queue[index] = entry.copyWith(
      status: LocalSyncStatus.pending,
      failureCode: '',
      failureMessage: '',
    );
    final mutation = entry.mutation;
    final key = _EntityKey(scope, mutation.entityType, mutation.entityId);
    final entity = _entities[key];
    if (entity != null) {
      _entities[key] = _replaceEntity(
        entity,
        syncStatus: LocalSyncStatus.pending,
      );
    }
  }

  @override
  Future<void> discardFailedMutation(String scope, String mutationId) async {
    final queue = _mutations[scope];
    if (queue == null) {
      return;
    }
    final index = queue.indexWhere(
      (entry) => entry.mutation.mutationId == mutationId,
    );
    if (index < 0 || queue[index].status != LocalSyncStatus.failed) {
      return;
    }
    final mutation = queue.removeAt(index).mutation;
    final key = _EntityKey(scope, mutation.entityType, mutation.entityId);
    if (mutation.op == SyncOps.create) {
      _entities.remove(key);
      return;
    }
    final entity = _entities[key];
    if (entity != null) {
      _entities[key] = _replaceEntity(
        entity,
        syncStatus: LocalSyncStatus.synced,
      );
    }
  }

  @override
  Future<Map<String, int>> deadMutationCounts() async {
    final counts = <String, int>{};
    for (final entry in _mutations.entries) {
      final count = entry.value
          .where((mutation) => mutation.status == LocalSyncStatus.failed)
          .length;
      if (count > 0) {
        counts[entry.key] = count;
      }
    }
    return counts;
  }

  @override
  Future<void> clearAllSnapshots() async {
    _snapshots.clear();
  }

  List<LocalEntity> _entitiesOfType(String scope, List<String> types) {
    return _entities.values
        .where(
          (entity) =>
              entity.scope == scope && types.contains(entity.entityType),
        )
        .toList();
  }

  static LocalEntity _replaceEntity(
    LocalEntity entity, {
    int? syncSeq,
    String? syncStatus,
  }) {
    return LocalEntity(
      scope: entity.scope,
      entityType: entity.entityType,
      entityId: entity.entityId,
      payload: entity.payload,
      syncSeq: syncSeq ?? entity.syncSeq,
      syncStatus: syncStatus ?? entity.syncStatus,
      dueAtEpoch: entity.dueAtEpoch,
    );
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

class _MemoryMutation {
  const _MemoryMutation({
    required this.mutation,
    required this.status,
    required this.order,
    this.failureCode = '',
    this.failureMessage = '',
  });

  final Mutation mutation;
  final String status;
  final int order;
  final String failureCode;
  final String failureMessage;

  _MemoryMutation copyWith({
    Mutation? mutation,
    String? status,
    String? failureCode,
    String? failureMessage,
  }) {
    return _MemoryMutation(
      mutation: mutation ?? this.mutation,
      status: status ?? this.status,
      order: order,
      failureCode: failureCode ?? this.failureCode,
      failureMessage: failureMessage ?? this.failureMessage,
    );
  }
}

class _EntityKey {
  const _EntityKey(this.scope, this.entityType, this.entityId);

  final String scope;
  final String entityType;
  final String entityId;

  @override
  bool operator ==(Object other) {
    return other is _EntityKey &&
        other.scope == scope &&
        other.entityType == entityType &&
        other.entityId == entityId;
  }

  @override
  int get hashCode => Object.hash(scope, entityType, entityId);
}
