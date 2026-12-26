import '../../core/models/catalog.dart';
import '../../core/models/curriculum.dart';
import '../../core/models/json_utils.dart';
import '../../core/models/mistake.dart';
import '../../core/models/practice.dart';
import '../../core/models/review.dart';
import '../../core/models/sync.dart';
import '../../core/upload/pending_upload.dart';

abstract final class LocalSyncStatus {
  static const String synced = 'SYNCED';
  static const String pending = 'PENDING';
  static const String failed = 'FAILED';
}

class LocalEntity {
  const LocalEntity({
    required this.scope,
    required this.entityType,
    required this.entityId,
    required this.payload,
    required this.syncSeq,
    required this.syncStatus,
    this.dueAtEpoch,
  });

  final String scope;
  final String entityType;
  final String entityId;
  final JsonObject payload;
  final int syncSeq;
  final String syncStatus;
  final int? dueAtEpoch;
}

class LocalSnapshot {
  const LocalSnapshot({
    required this.scope,
    required this.entityType,
    required this.entityId,
    required this.payload,
    required this.replacedBySeq,
    required this.createdAtEpoch,
    required this.expiresAtEpoch,
  });

  final String scope;
  final String entityType;
  final String entityId;
  final JsonObject payload;
  final int replacedBySeq;
  final int createdAtEpoch;
  final int expiresAtEpoch;
}

class DeadMutation {
  const DeadMutation({
    required this.scope,
    required this.mutation,
    this.failureCode = '',
    this.failureMessage = '',
  });

  final String scope;
  final Mutation mutation;
  final String failureCode;
  final String failureMessage;
}

abstract interface class LocalStore {
  Future<int> cursor(String scope);

  Future<void> setCursor(String scope, int cursor);

  Future<List<Mutation>> pendingMutations(String scope, [int limit = 200]);

  Future<void> markSynced(String scope, String mutationId, int syncSeq);

  Future<void> markFailed(
    String scope,
    String mutationId, {
    String code = '',
    String message = '',
  });

  Future<LocalEntity?> getEntity(
    String scope,
    String entityType,
    String entityId,
  );

  /// Acknowledges one mutation and rebases remaining local overlays.
  /// Without [mutationId], compatibility callers adjudicate the oldest pending edit.
  Future<void> applyConflict({
    required String scope,
    required String entityType,
    required String entityId,
    required JsonObject serverVersion,
    required int syncSeq,
    String? mutationId,
  });

  Future<void> applyDuplicate({
    required String scope,
    required String entityType,
    required String discardedEntityId,
    required String existingEntityId,
    required JsonObject serverVersion,
    required int syncSeq,
  });

  Future<void> applyChanges(
    String scope,
    List<PullChange> changes,
    int nextCursor,
  );

  Future<void> applyLocalMutation(String scope, Mutation mutation);

  Future<void> clearScope(String scope);

  /// Drops only remote cache rows, retaining local overlays and recovery data.
  Future<void> rebuildScope(String scope);

  Future<void> resetAll();

  Future<List<Mistake>> fetchMistakes();

  Future<List<Tag>> fetchTags();

  Future<List<Subject>> fetchSubjects();

  Future<List<KnowledgePoint>> fetchKnowledgePoints();

  Future<List<KnowledgeEdge>> fetchKnowledgeEdges();

  Future<List<Curriculum>> fetchCurricula();

  Future<List<KpMappingRecord>> fetchKpMappings();

  Future<List<ReviewPlan>> fetchDueReviewPlans({DateTime? now, int limit = 50});

  Future<List<PracticeSet>> fetchPracticeSets();

  Future<List<PracticeItem>> fetchPracticeItems(String setId);

  Future<List<GeneratedProblem>> generatedProblemsByIds(Iterable<String> ids);

  Future<List<PracticeAttempt>> fetchPracticeAttempts();

  Future<List<Mistake>> mistakesByIds(Iterable<String> ids);

  Future<List<LocalSnapshot>> fetchConflictSnapshots(
    String scope,
    String entityType,
    String entityId,
  );

  Future<List<DeadMutation>> fetchDeadMutations();

  Future<void> retryFailedMutation(String scope, String mutationId);

  Future<void> discardFailedMutation(String scope, String mutationId);

  Future<Map<String, int>> deadMutationCounts();

  Future<void> clearAllSnapshots();

  Future<void> savePendingUpload(PendingUpload upload);

  Future<PendingUpload?> getPendingUpload(String id);

  /// Ordered by creation time, oldest first.
  Future<List<PendingUpload>> fetchPendingUploads();

  Future<void> deletePendingUpload(String id);
}
