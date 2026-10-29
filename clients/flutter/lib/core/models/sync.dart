import 'json_utils.dart';

abstract final class SyncScopes {
  static const String userData = 'user_data';
  static const String reviewData = 'review_data';
  static const String practiceData = 'practice_data';
  static const String catalog = 'catalog';

  static const List<String> all = <String>[
    catalog,
    userData,
    reviewData,
    practiceData,
  ];
}

abstract final class SyncOps {
  static const String create = 'create';
  static const String update = 'update';
  static const String delete = 'delete';
  static const String upsert = 'upsert';
}

abstract final class MutationStatus {
  static const String applied = 'applied';
  static const String duplicate = 'duplicate';
  static const String conflict = 'conflict';
  static const String error = 'error';
}

class Mutation {
  Mutation({
    required this.mutationId,
    required this.entityType,
    required this.entityId,
    required this.op,
    this.baseSeq = 0,
    required DateTime clientUpdatedAt,
    this.payload,
  }) : clientUpdatedAt = clientUpdatedAt.toUtc();

  factory Mutation.fromJson(JsonObject json) {
    return Mutation(
      mutationId: json['mutation_id'] as String,
      entityType: json['entity_type'] as String,
      entityId: json['entity_id'] as String,
      op: json['op'] as String,
      baseSeq: jsonInt(json, 'base_seq'),
      clientUpdatedAt: DateTime.parse(
        json['client_updated_at'] as String,
      ).toUtc(),
      payload: json['payload'] == null ? null : asJsonObject(json['payload']),
    );
  }

  final String mutationId;
  final String entityType;
  final String entityId;
  final String op;
  final int baseSeq;
  final DateTime clientUpdatedAt;
  final JsonObject? payload;

  Mutation copyWith({
    String? mutationId,
    String? entityType,
    String? entityId,
    String? op,
    int? baseSeq,
    DateTime? clientUpdatedAt,
    JsonObject? payload,
  }) {
    return Mutation(
      mutationId: mutationId ?? this.mutationId,
      entityType: entityType ?? this.entityType,
      entityId: entityId ?? this.entityId,
      op: op ?? this.op,
      baseSeq: baseSeq ?? this.baseSeq,
      clientUpdatedAt: clientUpdatedAt ?? this.clientUpdatedAt,
      payload: payload ?? this.payload,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'mutation_id': mutationId,
      'entity_type': entityType,
      'entity_id': entityId,
      'op': op,
      'base_seq': baseSeq,
      'client_updated_at': formatRfc3339(clientUpdatedAt),
      'payload': payload,
    };
  }
}

class PushRequest {
  const PushRequest({required this.scope, this.mutations = const <Mutation>[]});

  factory PushRequest.fromJson(JsonObject json) {
    return PushRequest(
      scope: json['scope'] as String,
      mutations: jsonList(json, 'mutations')
          .map((value) => Mutation.fromJson(asJsonObject(value)))
          .toList(growable: false),
    );
  }

  final String scope;
  final List<Mutation> mutations;

  PushRequest copyWith({String? scope, List<Mutation>? mutations}) {
    return PushRequest(
      scope: scope ?? this.scope,
      mutations: mutations ?? this.mutations,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'scope': scope,
      'mutations': mutations.map((mutation) => mutation.toJson()).toList(),
    };
  }
}

class MutationResult {
  const MutationResult({
    required this.mutationId,
    required this.status,
    this.entityId = '',
    this.entityType = '',
    this.syncSeq = 0,
    this.serverVersion,
    this.code = '',
    this.message = '',
  });

  factory MutationResult.fromJson(JsonObject json) {
    return MutationResult(
      mutationId: json['mutation_id'] as String,
      status: json['status'] as String,
      entityId: jsonString(json, 'entity_id'),
      entityType: jsonString(json, 'entity_type'),
      syncSeq: jsonInt(json, 'sync_seq'),
      serverVersion: json['server_version'] == null
          ? null
          : asJsonObject(json['server_version']),
      code: jsonString(json, 'code'),
      message: jsonString(json, 'message'),
    );
  }

  final String mutationId;
  final String status;
  final String entityId;
  final String entityType;
  final int syncSeq;
  final JsonObject? serverVersion;
  final String code;
  final String message;

  MutationResult copyWith({
    String? mutationId,
    String? status,
    String? entityId,
    String? entityType,
    int? syncSeq,
    JsonObject? serverVersion,
    String? code,
    String? message,
  }) {
    return MutationResult(
      mutationId: mutationId ?? this.mutationId,
      status: status ?? this.status,
      entityId: entityId ?? this.entityId,
      entityType: entityType ?? this.entityType,
      syncSeq: syncSeq ?? this.syncSeq,
      serverVersion: serverVersion ?? this.serverVersion,
      code: code ?? this.code,
      message: message ?? this.message,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'mutation_id': mutationId,
      'status': status,
      'entity_id': entityId,
      'entity_type': entityType,
      'sync_seq': syncSeq,
      'server_version': serverVersion,
      'code': code,
      'message': message,
    };
  }
}

class PushResponse {
  PushResponse({
    required this.scope,
    this.results = const <MutationResult>[],
    DateTime? serverTime,
  }) : serverTime = serverTime?.toUtc();

  factory PushResponse.fromJson(JsonObject json) {
    return PushResponse(
      scope: json['scope'] as String,
      results: jsonList(json, 'results')
          .map((value) => MutationResult.fromJson(asJsonObject(value)))
          .toList(growable: false),
      serverTime: parseRfc3339(json['server_time']),
    );
  }

  final String scope;
  final List<MutationResult> results;
  final DateTime? serverTime;

  PushResponse copyWith({
    String? scope,
    List<MutationResult>? results,
    DateTime? serverTime,
  }) {
    return PushResponse(
      scope: scope ?? this.scope,
      results: results ?? this.results,
      serverTime: serverTime ?? this.serverTime,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'scope': scope,
      'results': results.map((result) => result.toJson()).toList(),
      'server_time': formatRfc3339(serverTime),
    };
  }
}

class PullChange {
  PullChange({
    required this.syncSeq,
    required this.entityType,
    required this.entityId,
    required this.op,
    DateTime? updatedAt,
    this.payload,
  }) : updatedAt = updatedAt?.toUtc();

  factory PullChange.fromJson(JsonObject json) {
    return PullChange(
      syncSeq: jsonInt(json, 'sync_seq'),
      entityType: json['entity_type'] as String,
      entityId: _entityIdFromJson(json['entity_id']),
      op: json['op'] as String,
      updatedAt: parseRfc3339(json['updated_at']),
      payload: json['payload'] == null ? null : asJsonObject(json['payload']),
    );
  }

  final int syncSeq;
  final String entityType;
  final String entityId;
  final String op;
  final DateTime? updatedAt;
  final JsonObject? payload;

  PullChange copyWith({
    int? syncSeq,
    String? entityType,
    String? entityId,
    String? op,
    DateTime? updatedAt,
    JsonObject? payload,
  }) {
    return PullChange(
      syncSeq: syncSeq ?? this.syncSeq,
      entityType: entityType ?? this.entityType,
      entityId: entityId ?? this.entityId,
      op: op ?? this.op,
      updatedAt: updatedAt ?? this.updatedAt,
      payload: payload ?? this.payload,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'sync_seq': syncSeq,
      'entity_type': entityType,
      'entity_id': entityId,
      'op': op,
      'updated_at': formatRfc3339(updatedAt),
      'payload': payload,
    };
  }
}

class PullResponse {
  PullResponse({
    required this.scope,
    this.changes = const <PullChange>[],
    required this.nextCursor,
    this.hasMore = false,
    DateTime? serverTime,
  }) : serverTime = serverTime?.toUtc();

  factory PullResponse.fromJson(JsonObject json) {
    return PullResponse(
      scope: json['scope'] as String,
      changes: jsonList(json, 'changes')
          .map((value) => PullChange.fromJson(asJsonObject(value)))
          .toList(growable: false),
      nextCursor: jsonInt(json, 'next_cursor'),
      hasMore: jsonBool(json, 'has_more'),
      serverTime: parseRfc3339(json['server_time']),
    );
  }

  final String scope;
  final List<PullChange> changes;
  final int nextCursor;
  final bool hasMore;
  final DateTime? serverTime;

  PullResponse copyWith({
    String? scope,
    List<PullChange>? changes,
    int? nextCursor,
    bool? hasMore,
    DateTime? serverTime,
  }) {
    return PullResponse(
      scope: scope ?? this.scope,
      changes: changes ?? this.changes,
      nextCursor: nextCursor ?? this.nextCursor,
      hasMore: hasMore ?? this.hasMore,
      serverTime: serverTime ?? this.serverTime,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'scope': scope,
      'changes': changes.map((change) => change.toJson()).toList(),
      'next_cursor': nextCursor,
      'has_more': hasMore,
      'server_time': formatRfc3339(serverTime),
    };
  }
}

String _entityIdFromJson(Object? value) {
  if (value is String) {
    return value;
  }
  if (value is num) {
    return value.toString();
  }
  throw const FormatException('entity_id must be a string or number.');
}
