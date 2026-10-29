// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_database.dart';

// ignore_for_file: type=lint
class $LocalEntitiesTable extends LocalEntities
    with TableInfo<$LocalEntitiesTable, LocalEntityRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalEntitiesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _scopeMeta = const VerificationMeta('scope');
  @override
  late final GeneratedColumn<String> scope = GeneratedColumn<String>(
    'scope',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _entityTypeMeta = const VerificationMeta(
    'entityType',
  );
  @override
  late final GeneratedColumn<String> entityType = GeneratedColumn<String>(
    'entity_type',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _entityIdMeta = const VerificationMeta(
    'entityId',
  );
  @override
  late final GeneratedColumn<String> entityId = GeneratedColumn<String>(
    'entity_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _payloadMeta = const VerificationMeta(
    'payload',
  );
  @override
  late final GeneratedColumn<String> payload = GeneratedColumn<String>(
    'payload',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _syncSeqMeta = const VerificationMeta(
    'syncSeq',
  );
  @override
  late final GeneratedColumn<int> syncSeq = GeneratedColumn<int>(
    'sync_seq',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _syncStatusMeta = const VerificationMeta(
    'syncStatus',
  );
  @override
  late final GeneratedColumn<String> syncStatus = GeneratedColumn<String>(
    'sync_status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('SYNCED'),
  );
  static const VerificationMeta _dueAtEpochMeta = const VerificationMeta(
    'dueAtEpoch',
  );
  @override
  late final GeneratedColumn<int> dueAtEpoch = GeneratedColumn<int>(
    'due_at_epoch',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    scope,
    entityType,
    entityId,
    payload,
    syncSeq,
    syncStatus,
    dueAtEpoch,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_entities';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalEntityRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('scope')) {
      context.handle(
        _scopeMeta,
        scope.isAcceptableOrUnknown(data['scope']!, _scopeMeta),
      );
    } else if (isInserting) {
      context.missing(_scopeMeta);
    }
    if (data.containsKey('entity_type')) {
      context.handle(
        _entityTypeMeta,
        entityType.isAcceptableOrUnknown(data['entity_type']!, _entityTypeMeta),
      );
    } else if (isInserting) {
      context.missing(_entityTypeMeta);
    }
    if (data.containsKey('entity_id')) {
      context.handle(
        _entityIdMeta,
        entityId.isAcceptableOrUnknown(data['entity_id']!, _entityIdMeta),
      );
    } else if (isInserting) {
      context.missing(_entityIdMeta);
    }
    if (data.containsKey('payload')) {
      context.handle(
        _payloadMeta,
        payload.isAcceptableOrUnknown(data['payload']!, _payloadMeta),
      );
    } else if (isInserting) {
      context.missing(_payloadMeta);
    }
    if (data.containsKey('sync_seq')) {
      context.handle(
        _syncSeqMeta,
        syncSeq.isAcceptableOrUnknown(data['sync_seq']!, _syncSeqMeta),
      );
    }
    if (data.containsKey('sync_status')) {
      context.handle(
        _syncStatusMeta,
        syncStatus.isAcceptableOrUnknown(data['sync_status']!, _syncStatusMeta),
      );
    }
    if (data.containsKey('due_at_epoch')) {
      context.handle(
        _dueAtEpochMeta,
        dueAtEpoch.isAcceptableOrUnknown(
          data['due_at_epoch']!,
          _dueAtEpochMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {scope, entityType, entityId};
  @override
  LocalEntityRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalEntityRow(
      scope: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}scope'],
      )!,
      entityType: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}entity_type'],
      )!,
      entityId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}entity_id'],
      )!,
      payload: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}payload'],
      )!,
      syncSeq: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}sync_seq'],
      )!,
      syncStatus: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}sync_status'],
      )!,
      dueAtEpoch: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}due_at_epoch'],
      ),
    );
  }

  @override
  $LocalEntitiesTable createAlias(String alias) {
    return $LocalEntitiesTable(attachedDatabase, alias);
  }
}

class LocalEntityRow extends DataClass implements Insertable<LocalEntityRow> {
  final String scope;
  final String entityType;
  final String entityId;
  final String payload;
  final int syncSeq;
  final String syncStatus;
  final int? dueAtEpoch;
  const LocalEntityRow({
    required this.scope,
    required this.entityType,
    required this.entityId,
    required this.payload,
    required this.syncSeq,
    required this.syncStatus,
    this.dueAtEpoch,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['scope'] = Variable<String>(scope);
    map['entity_type'] = Variable<String>(entityType);
    map['entity_id'] = Variable<String>(entityId);
    map['payload'] = Variable<String>(payload);
    map['sync_seq'] = Variable<int>(syncSeq);
    map['sync_status'] = Variable<String>(syncStatus);
    if (!nullToAbsent || dueAtEpoch != null) {
      map['due_at_epoch'] = Variable<int>(dueAtEpoch);
    }
    return map;
  }

  LocalEntitiesCompanion toCompanion(bool nullToAbsent) {
    return LocalEntitiesCompanion(
      scope: Value(scope),
      entityType: Value(entityType),
      entityId: Value(entityId),
      payload: Value(payload),
      syncSeq: Value(syncSeq),
      syncStatus: Value(syncStatus),
      dueAtEpoch: dueAtEpoch == null && nullToAbsent
          ? const Value.absent()
          : Value(dueAtEpoch),
    );
  }

  factory LocalEntityRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalEntityRow(
      scope: serializer.fromJson<String>(json['scope']),
      entityType: serializer.fromJson<String>(json['entityType']),
      entityId: serializer.fromJson<String>(json['entityId']),
      payload: serializer.fromJson<String>(json['payload']),
      syncSeq: serializer.fromJson<int>(json['syncSeq']),
      syncStatus: serializer.fromJson<String>(json['syncStatus']),
      dueAtEpoch: serializer.fromJson<int?>(json['dueAtEpoch']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'scope': serializer.toJson<String>(scope),
      'entityType': serializer.toJson<String>(entityType),
      'entityId': serializer.toJson<String>(entityId),
      'payload': serializer.toJson<String>(payload),
      'syncSeq': serializer.toJson<int>(syncSeq),
      'syncStatus': serializer.toJson<String>(syncStatus),
      'dueAtEpoch': serializer.toJson<int?>(dueAtEpoch),
    };
  }

  LocalEntityRow copyWith({
    String? scope,
    String? entityType,
    String? entityId,
    String? payload,
    int? syncSeq,
    String? syncStatus,
    Value<int?> dueAtEpoch = const Value.absent(),
  }) => LocalEntityRow(
    scope: scope ?? this.scope,
    entityType: entityType ?? this.entityType,
    entityId: entityId ?? this.entityId,
    payload: payload ?? this.payload,
    syncSeq: syncSeq ?? this.syncSeq,
    syncStatus: syncStatus ?? this.syncStatus,
    dueAtEpoch: dueAtEpoch.present ? dueAtEpoch.value : this.dueAtEpoch,
  );
  LocalEntityRow copyWithCompanion(LocalEntitiesCompanion data) {
    return LocalEntityRow(
      scope: data.scope.present ? data.scope.value : this.scope,
      entityType: data.entityType.present
          ? data.entityType.value
          : this.entityType,
      entityId: data.entityId.present ? data.entityId.value : this.entityId,
      payload: data.payload.present ? data.payload.value : this.payload,
      syncSeq: data.syncSeq.present ? data.syncSeq.value : this.syncSeq,
      syncStatus: data.syncStatus.present
          ? data.syncStatus.value
          : this.syncStatus,
      dueAtEpoch: data.dueAtEpoch.present
          ? data.dueAtEpoch.value
          : this.dueAtEpoch,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalEntityRow(')
          ..write('scope: $scope, ')
          ..write('entityType: $entityType, ')
          ..write('entityId: $entityId, ')
          ..write('payload: $payload, ')
          ..write('syncSeq: $syncSeq, ')
          ..write('syncStatus: $syncStatus, ')
          ..write('dueAtEpoch: $dueAtEpoch')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    scope,
    entityType,
    entityId,
    payload,
    syncSeq,
    syncStatus,
    dueAtEpoch,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalEntityRow &&
          other.scope == this.scope &&
          other.entityType == this.entityType &&
          other.entityId == this.entityId &&
          other.payload == this.payload &&
          other.syncSeq == this.syncSeq &&
          other.syncStatus == this.syncStatus &&
          other.dueAtEpoch == this.dueAtEpoch);
}

class LocalEntitiesCompanion extends UpdateCompanion<LocalEntityRow> {
  final Value<String> scope;
  final Value<String> entityType;
  final Value<String> entityId;
  final Value<String> payload;
  final Value<int> syncSeq;
  final Value<String> syncStatus;
  final Value<int?> dueAtEpoch;
  final Value<int> rowid;
  const LocalEntitiesCompanion({
    this.scope = const Value.absent(),
    this.entityType = const Value.absent(),
    this.entityId = const Value.absent(),
    this.payload = const Value.absent(),
    this.syncSeq = const Value.absent(),
    this.syncStatus = const Value.absent(),
    this.dueAtEpoch = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LocalEntitiesCompanion.insert({
    required String scope,
    required String entityType,
    required String entityId,
    required String payload,
    this.syncSeq = const Value.absent(),
    this.syncStatus = const Value.absent(),
    this.dueAtEpoch = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : scope = Value(scope),
       entityType = Value(entityType),
       entityId = Value(entityId),
       payload = Value(payload);
  static Insertable<LocalEntityRow> custom({
    Expression<String>? scope,
    Expression<String>? entityType,
    Expression<String>? entityId,
    Expression<String>? payload,
    Expression<int>? syncSeq,
    Expression<String>? syncStatus,
    Expression<int>? dueAtEpoch,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (scope != null) 'scope': scope,
      if (entityType != null) 'entity_type': entityType,
      if (entityId != null) 'entity_id': entityId,
      if (payload != null) 'payload': payload,
      if (syncSeq != null) 'sync_seq': syncSeq,
      if (syncStatus != null) 'sync_status': syncStatus,
      if (dueAtEpoch != null) 'due_at_epoch': dueAtEpoch,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LocalEntitiesCompanion copyWith({
    Value<String>? scope,
    Value<String>? entityType,
    Value<String>? entityId,
    Value<String>? payload,
    Value<int>? syncSeq,
    Value<String>? syncStatus,
    Value<int?>? dueAtEpoch,
    Value<int>? rowid,
  }) {
    return LocalEntitiesCompanion(
      scope: scope ?? this.scope,
      entityType: entityType ?? this.entityType,
      entityId: entityId ?? this.entityId,
      payload: payload ?? this.payload,
      syncSeq: syncSeq ?? this.syncSeq,
      syncStatus: syncStatus ?? this.syncStatus,
      dueAtEpoch: dueAtEpoch ?? this.dueAtEpoch,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (scope.present) {
      map['scope'] = Variable<String>(scope.value);
    }
    if (entityType.present) {
      map['entity_type'] = Variable<String>(entityType.value);
    }
    if (entityId.present) {
      map['entity_id'] = Variable<String>(entityId.value);
    }
    if (payload.present) {
      map['payload'] = Variable<String>(payload.value);
    }
    if (syncSeq.present) {
      map['sync_seq'] = Variable<int>(syncSeq.value);
    }
    if (syncStatus.present) {
      map['sync_status'] = Variable<String>(syncStatus.value);
    }
    if (dueAtEpoch.present) {
      map['due_at_epoch'] = Variable<int>(dueAtEpoch.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalEntitiesCompanion(')
          ..write('scope: $scope, ')
          ..write('entityType: $entityType, ')
          ..write('entityId: $entityId, ')
          ..write('payload: $payload, ')
          ..write('syncSeq: $syncSeq, ')
          ..write('syncStatus: $syncStatus, ')
          ..write('dueAtEpoch: $dueAtEpoch, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $MutationsTable extends Mutations
    with TableInfo<$MutationsTable, MutationRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $MutationsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _enqueueOrderMeta = const VerificationMeta(
    'enqueueOrder',
  );
  @override
  late final GeneratedColumn<int> enqueueOrder = GeneratedColumn<int>(
    'enqueue_order',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _scopeMeta = const VerificationMeta('scope');
  @override
  late final GeneratedColumn<String> scope = GeneratedColumn<String>(
    'scope',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _mutationIdMeta = const VerificationMeta(
    'mutationId',
  );
  @override
  late final GeneratedColumn<String> mutationId = GeneratedColumn<String>(
    'mutation_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _entityTypeMeta = const VerificationMeta(
    'entityType',
  );
  @override
  late final GeneratedColumn<String> entityType = GeneratedColumn<String>(
    'entity_type',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _entityIdMeta = const VerificationMeta(
    'entityId',
  );
  @override
  late final GeneratedColumn<String> entityId = GeneratedColumn<String>(
    'entity_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _opMeta = const VerificationMeta('op');
  @override
  late final GeneratedColumn<String> op = GeneratedColumn<String>(
    'op',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _baseSeqMeta = const VerificationMeta(
    'baseSeq',
  );
  @override
  late final GeneratedColumn<int> baseSeq = GeneratedColumn<int>(
    'base_seq',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _clientUpdatedAtMeta = const VerificationMeta(
    'clientUpdatedAt',
  );
  @override
  late final GeneratedColumn<String> clientUpdatedAt = GeneratedColumn<String>(
    'client_updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _payloadMeta = const VerificationMeta(
    'payload',
  );
  @override
  late final GeneratedColumn<String> payload = GeneratedColumn<String>(
    'payload',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('PENDING'),
  );
  static const VerificationMeta _failureCodeMeta = const VerificationMeta(
    'failureCode',
  );
  @override
  late final GeneratedColumn<String> failureCode = GeneratedColumn<String>(
    'failure_code',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _failureMessageMeta = const VerificationMeta(
    'failureMessage',
  );
  @override
  late final GeneratedColumn<String> failureMessage = GeneratedColumn<String>(
    'failure_message',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  @override
  List<GeneratedColumn> get $columns => [
    enqueueOrder,
    scope,
    mutationId,
    entityType,
    entityId,
    op,
    baseSeq,
    clientUpdatedAt,
    payload,
    status,
    failureCode,
    failureMessage,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'mutations';
  @override
  VerificationContext validateIntegrity(
    Insertable<MutationRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('enqueue_order')) {
      context.handle(
        _enqueueOrderMeta,
        enqueueOrder.isAcceptableOrUnknown(
          data['enqueue_order']!,
          _enqueueOrderMeta,
        ),
      );
    }
    if (data.containsKey('scope')) {
      context.handle(
        _scopeMeta,
        scope.isAcceptableOrUnknown(data['scope']!, _scopeMeta),
      );
    } else if (isInserting) {
      context.missing(_scopeMeta);
    }
    if (data.containsKey('mutation_id')) {
      context.handle(
        _mutationIdMeta,
        mutationId.isAcceptableOrUnknown(data['mutation_id']!, _mutationIdMeta),
      );
    } else if (isInserting) {
      context.missing(_mutationIdMeta);
    }
    if (data.containsKey('entity_type')) {
      context.handle(
        _entityTypeMeta,
        entityType.isAcceptableOrUnknown(data['entity_type']!, _entityTypeMeta),
      );
    } else if (isInserting) {
      context.missing(_entityTypeMeta);
    }
    if (data.containsKey('entity_id')) {
      context.handle(
        _entityIdMeta,
        entityId.isAcceptableOrUnknown(data['entity_id']!, _entityIdMeta),
      );
    } else if (isInserting) {
      context.missing(_entityIdMeta);
    }
    if (data.containsKey('op')) {
      context.handle(_opMeta, op.isAcceptableOrUnknown(data['op']!, _opMeta));
    } else if (isInserting) {
      context.missing(_opMeta);
    }
    if (data.containsKey('base_seq')) {
      context.handle(
        _baseSeqMeta,
        baseSeq.isAcceptableOrUnknown(data['base_seq']!, _baseSeqMeta),
      );
    }
    if (data.containsKey('client_updated_at')) {
      context.handle(
        _clientUpdatedAtMeta,
        clientUpdatedAt.isAcceptableOrUnknown(
          data['client_updated_at']!,
          _clientUpdatedAtMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_clientUpdatedAtMeta);
    }
    if (data.containsKey('payload')) {
      context.handle(
        _payloadMeta,
        payload.isAcceptableOrUnknown(data['payload']!, _payloadMeta),
      );
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('failure_code')) {
      context.handle(
        _failureCodeMeta,
        failureCode.isAcceptableOrUnknown(
          data['failure_code']!,
          _failureCodeMeta,
        ),
      );
    }
    if (data.containsKey('failure_message')) {
      context.handle(
        _failureMessageMeta,
        failureMessage.isAcceptableOrUnknown(
          data['failure_message']!,
          _failureMessageMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {enqueueOrder};
  @override
  List<Set<GeneratedColumn>> get uniqueKeys => [
    {scope, mutationId},
  ];
  @override
  MutationRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return MutationRow(
      enqueueOrder: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}enqueue_order'],
      )!,
      scope: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}scope'],
      )!,
      mutationId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}mutation_id'],
      )!,
      entityType: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}entity_type'],
      )!,
      entityId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}entity_id'],
      )!,
      op: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}op'],
      )!,
      baseSeq: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}base_seq'],
      )!,
      clientUpdatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}client_updated_at'],
      )!,
      payload: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}payload'],
      ),
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      failureCode: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}failure_code'],
      )!,
      failureMessage: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}failure_message'],
      )!,
    );
  }

  @override
  $MutationsTable createAlias(String alias) {
    return $MutationsTable(attachedDatabase, alias);
  }
}

class MutationRow extends DataClass implements Insertable<MutationRow> {
  final int enqueueOrder;
  final String scope;
  final String mutationId;
  final String entityType;
  final String entityId;
  final String op;
  final int baseSeq;
  final String clientUpdatedAt;
  final String? payload;
  final String status;
  final String failureCode;
  final String failureMessage;
  const MutationRow({
    required this.enqueueOrder,
    required this.scope,
    required this.mutationId,
    required this.entityType,
    required this.entityId,
    required this.op,
    required this.baseSeq,
    required this.clientUpdatedAt,
    this.payload,
    required this.status,
    required this.failureCode,
    required this.failureMessage,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['enqueue_order'] = Variable<int>(enqueueOrder);
    map['scope'] = Variable<String>(scope);
    map['mutation_id'] = Variable<String>(mutationId);
    map['entity_type'] = Variable<String>(entityType);
    map['entity_id'] = Variable<String>(entityId);
    map['op'] = Variable<String>(op);
    map['base_seq'] = Variable<int>(baseSeq);
    map['client_updated_at'] = Variable<String>(clientUpdatedAt);
    if (!nullToAbsent || payload != null) {
      map['payload'] = Variable<String>(payload);
    }
    map['status'] = Variable<String>(status);
    map['failure_code'] = Variable<String>(failureCode);
    map['failure_message'] = Variable<String>(failureMessage);
    return map;
  }

  MutationsCompanion toCompanion(bool nullToAbsent) {
    return MutationsCompanion(
      enqueueOrder: Value(enqueueOrder),
      scope: Value(scope),
      mutationId: Value(mutationId),
      entityType: Value(entityType),
      entityId: Value(entityId),
      op: Value(op),
      baseSeq: Value(baseSeq),
      clientUpdatedAt: Value(clientUpdatedAt),
      payload: payload == null && nullToAbsent
          ? const Value.absent()
          : Value(payload),
      status: Value(status),
      failureCode: Value(failureCode),
      failureMessage: Value(failureMessage),
    );
  }

  factory MutationRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return MutationRow(
      enqueueOrder: serializer.fromJson<int>(json['enqueueOrder']),
      scope: serializer.fromJson<String>(json['scope']),
      mutationId: serializer.fromJson<String>(json['mutationId']),
      entityType: serializer.fromJson<String>(json['entityType']),
      entityId: serializer.fromJson<String>(json['entityId']),
      op: serializer.fromJson<String>(json['op']),
      baseSeq: serializer.fromJson<int>(json['baseSeq']),
      clientUpdatedAt: serializer.fromJson<String>(json['clientUpdatedAt']),
      payload: serializer.fromJson<String?>(json['payload']),
      status: serializer.fromJson<String>(json['status']),
      failureCode: serializer.fromJson<String>(json['failureCode']),
      failureMessage: serializer.fromJson<String>(json['failureMessage']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'enqueueOrder': serializer.toJson<int>(enqueueOrder),
      'scope': serializer.toJson<String>(scope),
      'mutationId': serializer.toJson<String>(mutationId),
      'entityType': serializer.toJson<String>(entityType),
      'entityId': serializer.toJson<String>(entityId),
      'op': serializer.toJson<String>(op),
      'baseSeq': serializer.toJson<int>(baseSeq),
      'clientUpdatedAt': serializer.toJson<String>(clientUpdatedAt),
      'payload': serializer.toJson<String?>(payload),
      'status': serializer.toJson<String>(status),
      'failureCode': serializer.toJson<String>(failureCode),
      'failureMessage': serializer.toJson<String>(failureMessage),
    };
  }

  MutationRow copyWith({
    int? enqueueOrder,
    String? scope,
    String? mutationId,
    String? entityType,
    String? entityId,
    String? op,
    int? baseSeq,
    String? clientUpdatedAt,
    Value<String?> payload = const Value.absent(),
    String? status,
    String? failureCode,
    String? failureMessage,
  }) => MutationRow(
    enqueueOrder: enqueueOrder ?? this.enqueueOrder,
    scope: scope ?? this.scope,
    mutationId: mutationId ?? this.mutationId,
    entityType: entityType ?? this.entityType,
    entityId: entityId ?? this.entityId,
    op: op ?? this.op,
    baseSeq: baseSeq ?? this.baseSeq,
    clientUpdatedAt: clientUpdatedAt ?? this.clientUpdatedAt,
    payload: payload.present ? payload.value : this.payload,
    status: status ?? this.status,
    failureCode: failureCode ?? this.failureCode,
    failureMessage: failureMessage ?? this.failureMessage,
  );
  MutationRow copyWithCompanion(MutationsCompanion data) {
    return MutationRow(
      enqueueOrder: data.enqueueOrder.present
          ? data.enqueueOrder.value
          : this.enqueueOrder,
      scope: data.scope.present ? data.scope.value : this.scope,
      mutationId: data.mutationId.present
          ? data.mutationId.value
          : this.mutationId,
      entityType: data.entityType.present
          ? data.entityType.value
          : this.entityType,
      entityId: data.entityId.present ? data.entityId.value : this.entityId,
      op: data.op.present ? data.op.value : this.op,
      baseSeq: data.baseSeq.present ? data.baseSeq.value : this.baseSeq,
      clientUpdatedAt: data.clientUpdatedAt.present
          ? data.clientUpdatedAt.value
          : this.clientUpdatedAt,
      payload: data.payload.present ? data.payload.value : this.payload,
      status: data.status.present ? data.status.value : this.status,
      failureCode: data.failureCode.present
          ? data.failureCode.value
          : this.failureCode,
      failureMessage: data.failureMessage.present
          ? data.failureMessage.value
          : this.failureMessage,
    );
  }

  @override
  String toString() {
    return (StringBuffer('MutationRow(')
          ..write('enqueueOrder: $enqueueOrder, ')
          ..write('scope: $scope, ')
          ..write('mutationId: $mutationId, ')
          ..write('entityType: $entityType, ')
          ..write('entityId: $entityId, ')
          ..write('op: $op, ')
          ..write('baseSeq: $baseSeq, ')
          ..write('clientUpdatedAt: $clientUpdatedAt, ')
          ..write('payload: $payload, ')
          ..write('status: $status, ')
          ..write('failureCode: $failureCode, ')
          ..write('failureMessage: $failureMessage')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    enqueueOrder,
    scope,
    mutationId,
    entityType,
    entityId,
    op,
    baseSeq,
    clientUpdatedAt,
    payload,
    status,
    failureCode,
    failureMessage,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MutationRow &&
          other.enqueueOrder == this.enqueueOrder &&
          other.scope == this.scope &&
          other.mutationId == this.mutationId &&
          other.entityType == this.entityType &&
          other.entityId == this.entityId &&
          other.op == this.op &&
          other.baseSeq == this.baseSeq &&
          other.clientUpdatedAt == this.clientUpdatedAt &&
          other.payload == this.payload &&
          other.status == this.status &&
          other.failureCode == this.failureCode &&
          other.failureMessage == this.failureMessage);
}

class MutationsCompanion extends UpdateCompanion<MutationRow> {
  final Value<int> enqueueOrder;
  final Value<String> scope;
  final Value<String> mutationId;
  final Value<String> entityType;
  final Value<String> entityId;
  final Value<String> op;
  final Value<int> baseSeq;
  final Value<String> clientUpdatedAt;
  final Value<String?> payload;
  final Value<String> status;
  final Value<String> failureCode;
  final Value<String> failureMessage;
  const MutationsCompanion({
    this.enqueueOrder = const Value.absent(),
    this.scope = const Value.absent(),
    this.mutationId = const Value.absent(),
    this.entityType = const Value.absent(),
    this.entityId = const Value.absent(),
    this.op = const Value.absent(),
    this.baseSeq = const Value.absent(),
    this.clientUpdatedAt = const Value.absent(),
    this.payload = const Value.absent(),
    this.status = const Value.absent(),
    this.failureCode = const Value.absent(),
    this.failureMessage = const Value.absent(),
  });
  MutationsCompanion.insert({
    this.enqueueOrder = const Value.absent(),
    required String scope,
    required String mutationId,
    required String entityType,
    required String entityId,
    required String op,
    this.baseSeq = const Value.absent(),
    required String clientUpdatedAt,
    this.payload = const Value.absent(),
    this.status = const Value.absent(),
    this.failureCode = const Value.absent(),
    this.failureMessage = const Value.absent(),
  }) : scope = Value(scope),
       mutationId = Value(mutationId),
       entityType = Value(entityType),
       entityId = Value(entityId),
       op = Value(op),
       clientUpdatedAt = Value(clientUpdatedAt);
  static Insertable<MutationRow> custom({
    Expression<int>? enqueueOrder,
    Expression<String>? scope,
    Expression<String>? mutationId,
    Expression<String>? entityType,
    Expression<String>? entityId,
    Expression<String>? op,
    Expression<int>? baseSeq,
    Expression<String>? clientUpdatedAt,
    Expression<String>? payload,
    Expression<String>? status,
    Expression<String>? failureCode,
    Expression<String>? failureMessage,
  }) {
    return RawValuesInsertable({
      if (enqueueOrder != null) 'enqueue_order': enqueueOrder,
      if (scope != null) 'scope': scope,
      if (mutationId != null) 'mutation_id': mutationId,
      if (entityType != null) 'entity_type': entityType,
      if (entityId != null) 'entity_id': entityId,
      if (op != null) 'op': op,
      if (baseSeq != null) 'base_seq': baseSeq,
      if (clientUpdatedAt != null) 'client_updated_at': clientUpdatedAt,
      if (payload != null) 'payload': payload,
      if (status != null) 'status': status,
      if (failureCode != null) 'failure_code': failureCode,
      if (failureMessage != null) 'failure_message': failureMessage,
    });
  }

  MutationsCompanion copyWith({
    Value<int>? enqueueOrder,
    Value<String>? scope,
    Value<String>? mutationId,
    Value<String>? entityType,
    Value<String>? entityId,
    Value<String>? op,
    Value<int>? baseSeq,
    Value<String>? clientUpdatedAt,
    Value<String?>? payload,
    Value<String>? status,
    Value<String>? failureCode,
    Value<String>? failureMessage,
  }) {
    return MutationsCompanion(
      enqueueOrder: enqueueOrder ?? this.enqueueOrder,
      scope: scope ?? this.scope,
      mutationId: mutationId ?? this.mutationId,
      entityType: entityType ?? this.entityType,
      entityId: entityId ?? this.entityId,
      op: op ?? this.op,
      baseSeq: baseSeq ?? this.baseSeq,
      clientUpdatedAt: clientUpdatedAt ?? this.clientUpdatedAt,
      payload: payload ?? this.payload,
      status: status ?? this.status,
      failureCode: failureCode ?? this.failureCode,
      failureMessage: failureMessage ?? this.failureMessage,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (enqueueOrder.present) {
      map['enqueue_order'] = Variable<int>(enqueueOrder.value);
    }
    if (scope.present) {
      map['scope'] = Variable<String>(scope.value);
    }
    if (mutationId.present) {
      map['mutation_id'] = Variable<String>(mutationId.value);
    }
    if (entityType.present) {
      map['entity_type'] = Variable<String>(entityType.value);
    }
    if (entityId.present) {
      map['entity_id'] = Variable<String>(entityId.value);
    }
    if (op.present) {
      map['op'] = Variable<String>(op.value);
    }
    if (baseSeq.present) {
      map['base_seq'] = Variable<int>(baseSeq.value);
    }
    if (clientUpdatedAt.present) {
      map['client_updated_at'] = Variable<String>(clientUpdatedAt.value);
    }
    if (payload.present) {
      map['payload'] = Variable<String>(payload.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (failureCode.present) {
      map['failure_code'] = Variable<String>(failureCode.value);
    }
    if (failureMessage.present) {
      map['failure_message'] = Variable<String>(failureMessage.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('MutationsCompanion(')
          ..write('enqueueOrder: $enqueueOrder, ')
          ..write('scope: $scope, ')
          ..write('mutationId: $mutationId, ')
          ..write('entityType: $entityType, ')
          ..write('entityId: $entityId, ')
          ..write('op: $op, ')
          ..write('baseSeq: $baseSeq, ')
          ..write('clientUpdatedAt: $clientUpdatedAt, ')
          ..write('payload: $payload, ')
          ..write('status: $status, ')
          ..write('failureCode: $failureCode, ')
          ..write('failureMessage: $failureMessage')
          ..write(')'))
        .toString();
  }
}

class $LocalSnapshotsTable extends LocalSnapshots
    with TableInfo<$LocalSnapshotsTable, LocalSnapshotRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalSnapshotsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _scopeMeta = const VerificationMeta('scope');
  @override
  late final GeneratedColumn<String> scope = GeneratedColumn<String>(
    'scope',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _entityTypeMeta = const VerificationMeta(
    'entityType',
  );
  @override
  late final GeneratedColumn<String> entityType = GeneratedColumn<String>(
    'entity_type',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _entityIdMeta = const VerificationMeta(
    'entityId',
  );
  @override
  late final GeneratedColumn<String> entityId = GeneratedColumn<String>(
    'entity_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _payloadMeta = const VerificationMeta(
    'payload',
  );
  @override
  late final GeneratedColumn<String> payload = GeneratedColumn<String>(
    'payload',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _replacedBySeqMeta = const VerificationMeta(
    'replacedBySeq',
  );
  @override
  late final GeneratedColumn<int> replacedBySeq = GeneratedColumn<int>(
    'replaced_by_seq',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _createdAtEpochMeta = const VerificationMeta(
    'createdAtEpoch',
  );
  @override
  late final GeneratedColumn<int> createdAtEpoch = GeneratedColumn<int>(
    'created_at_epoch',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _expiresAtEpochMeta = const VerificationMeta(
    'expiresAtEpoch',
  );
  @override
  late final GeneratedColumn<int> expiresAtEpoch = GeneratedColumn<int>(
    'expires_at_epoch',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    scope,
    entityType,
    entityId,
    payload,
    replacedBySeq,
    createdAtEpoch,
    expiresAtEpoch,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_snapshots';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalSnapshotRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('scope')) {
      context.handle(
        _scopeMeta,
        scope.isAcceptableOrUnknown(data['scope']!, _scopeMeta),
      );
    } else if (isInserting) {
      context.missing(_scopeMeta);
    }
    if (data.containsKey('entity_type')) {
      context.handle(
        _entityTypeMeta,
        entityType.isAcceptableOrUnknown(data['entity_type']!, _entityTypeMeta),
      );
    } else if (isInserting) {
      context.missing(_entityTypeMeta);
    }
    if (data.containsKey('entity_id')) {
      context.handle(
        _entityIdMeta,
        entityId.isAcceptableOrUnknown(data['entity_id']!, _entityIdMeta),
      );
    } else if (isInserting) {
      context.missing(_entityIdMeta);
    }
    if (data.containsKey('payload')) {
      context.handle(
        _payloadMeta,
        payload.isAcceptableOrUnknown(data['payload']!, _payloadMeta),
      );
    } else if (isInserting) {
      context.missing(_payloadMeta);
    }
    if (data.containsKey('replaced_by_seq')) {
      context.handle(
        _replacedBySeqMeta,
        replacedBySeq.isAcceptableOrUnknown(
          data['replaced_by_seq']!,
          _replacedBySeqMeta,
        ),
      );
    }
    if (data.containsKey('created_at_epoch')) {
      context.handle(
        _createdAtEpochMeta,
        createdAtEpoch.isAcceptableOrUnknown(
          data['created_at_epoch']!,
          _createdAtEpochMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_createdAtEpochMeta);
    }
    if (data.containsKey('expires_at_epoch')) {
      context.handle(
        _expiresAtEpochMeta,
        expiresAtEpoch.isAcceptableOrUnknown(
          data['expires_at_epoch']!,
          _expiresAtEpochMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_expiresAtEpochMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LocalSnapshotRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalSnapshotRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      scope: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}scope'],
      )!,
      entityType: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}entity_type'],
      )!,
      entityId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}entity_id'],
      )!,
      payload: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}payload'],
      )!,
      replacedBySeq: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}replaced_by_seq'],
      )!,
      createdAtEpoch: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}created_at_epoch'],
      )!,
      expiresAtEpoch: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}expires_at_epoch'],
      )!,
    );
  }

  @override
  $LocalSnapshotsTable createAlias(String alias) {
    return $LocalSnapshotsTable(attachedDatabase, alias);
  }
}

class LocalSnapshotRow extends DataClass
    implements Insertable<LocalSnapshotRow> {
  final int id;
  final String scope;
  final String entityType;
  final String entityId;
  final String payload;
  final int replacedBySeq;
  final int createdAtEpoch;
  final int expiresAtEpoch;
  const LocalSnapshotRow({
    required this.id,
    required this.scope,
    required this.entityType,
    required this.entityId,
    required this.payload,
    required this.replacedBySeq,
    required this.createdAtEpoch,
    required this.expiresAtEpoch,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['scope'] = Variable<String>(scope);
    map['entity_type'] = Variable<String>(entityType);
    map['entity_id'] = Variable<String>(entityId);
    map['payload'] = Variable<String>(payload);
    map['replaced_by_seq'] = Variable<int>(replacedBySeq);
    map['created_at_epoch'] = Variable<int>(createdAtEpoch);
    map['expires_at_epoch'] = Variable<int>(expiresAtEpoch);
    return map;
  }

  LocalSnapshotsCompanion toCompanion(bool nullToAbsent) {
    return LocalSnapshotsCompanion(
      id: Value(id),
      scope: Value(scope),
      entityType: Value(entityType),
      entityId: Value(entityId),
      payload: Value(payload),
      replacedBySeq: Value(replacedBySeq),
      createdAtEpoch: Value(createdAtEpoch),
      expiresAtEpoch: Value(expiresAtEpoch),
    );
  }

  factory LocalSnapshotRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalSnapshotRow(
      id: serializer.fromJson<int>(json['id']),
      scope: serializer.fromJson<String>(json['scope']),
      entityType: serializer.fromJson<String>(json['entityType']),
      entityId: serializer.fromJson<String>(json['entityId']),
      payload: serializer.fromJson<String>(json['payload']),
      replacedBySeq: serializer.fromJson<int>(json['replacedBySeq']),
      createdAtEpoch: serializer.fromJson<int>(json['createdAtEpoch']),
      expiresAtEpoch: serializer.fromJson<int>(json['expiresAtEpoch']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'scope': serializer.toJson<String>(scope),
      'entityType': serializer.toJson<String>(entityType),
      'entityId': serializer.toJson<String>(entityId),
      'payload': serializer.toJson<String>(payload),
      'replacedBySeq': serializer.toJson<int>(replacedBySeq),
      'createdAtEpoch': serializer.toJson<int>(createdAtEpoch),
      'expiresAtEpoch': serializer.toJson<int>(expiresAtEpoch),
    };
  }

  LocalSnapshotRow copyWith({
    int? id,
    String? scope,
    String? entityType,
    String? entityId,
    String? payload,
    int? replacedBySeq,
    int? createdAtEpoch,
    int? expiresAtEpoch,
  }) => LocalSnapshotRow(
    id: id ?? this.id,
    scope: scope ?? this.scope,
    entityType: entityType ?? this.entityType,
    entityId: entityId ?? this.entityId,
    payload: payload ?? this.payload,
    replacedBySeq: replacedBySeq ?? this.replacedBySeq,
    createdAtEpoch: createdAtEpoch ?? this.createdAtEpoch,
    expiresAtEpoch: expiresAtEpoch ?? this.expiresAtEpoch,
  );
  LocalSnapshotRow copyWithCompanion(LocalSnapshotsCompanion data) {
    return LocalSnapshotRow(
      id: data.id.present ? data.id.value : this.id,
      scope: data.scope.present ? data.scope.value : this.scope,
      entityType: data.entityType.present
          ? data.entityType.value
          : this.entityType,
      entityId: data.entityId.present ? data.entityId.value : this.entityId,
      payload: data.payload.present ? data.payload.value : this.payload,
      replacedBySeq: data.replacedBySeq.present
          ? data.replacedBySeq.value
          : this.replacedBySeq,
      createdAtEpoch: data.createdAtEpoch.present
          ? data.createdAtEpoch.value
          : this.createdAtEpoch,
      expiresAtEpoch: data.expiresAtEpoch.present
          ? data.expiresAtEpoch.value
          : this.expiresAtEpoch,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalSnapshotRow(')
          ..write('id: $id, ')
          ..write('scope: $scope, ')
          ..write('entityType: $entityType, ')
          ..write('entityId: $entityId, ')
          ..write('payload: $payload, ')
          ..write('replacedBySeq: $replacedBySeq, ')
          ..write('createdAtEpoch: $createdAtEpoch, ')
          ..write('expiresAtEpoch: $expiresAtEpoch')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    scope,
    entityType,
    entityId,
    payload,
    replacedBySeq,
    createdAtEpoch,
    expiresAtEpoch,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalSnapshotRow &&
          other.id == this.id &&
          other.scope == this.scope &&
          other.entityType == this.entityType &&
          other.entityId == this.entityId &&
          other.payload == this.payload &&
          other.replacedBySeq == this.replacedBySeq &&
          other.createdAtEpoch == this.createdAtEpoch &&
          other.expiresAtEpoch == this.expiresAtEpoch);
}

class LocalSnapshotsCompanion extends UpdateCompanion<LocalSnapshotRow> {
  final Value<int> id;
  final Value<String> scope;
  final Value<String> entityType;
  final Value<String> entityId;
  final Value<String> payload;
  final Value<int> replacedBySeq;
  final Value<int> createdAtEpoch;
  final Value<int> expiresAtEpoch;
  const LocalSnapshotsCompanion({
    this.id = const Value.absent(),
    this.scope = const Value.absent(),
    this.entityType = const Value.absent(),
    this.entityId = const Value.absent(),
    this.payload = const Value.absent(),
    this.replacedBySeq = const Value.absent(),
    this.createdAtEpoch = const Value.absent(),
    this.expiresAtEpoch = const Value.absent(),
  });
  LocalSnapshotsCompanion.insert({
    this.id = const Value.absent(),
    required String scope,
    required String entityType,
    required String entityId,
    required String payload,
    this.replacedBySeq = const Value.absent(),
    required int createdAtEpoch,
    required int expiresAtEpoch,
  }) : scope = Value(scope),
       entityType = Value(entityType),
       entityId = Value(entityId),
       payload = Value(payload),
       createdAtEpoch = Value(createdAtEpoch),
       expiresAtEpoch = Value(expiresAtEpoch);
  static Insertable<LocalSnapshotRow> custom({
    Expression<int>? id,
    Expression<String>? scope,
    Expression<String>? entityType,
    Expression<String>? entityId,
    Expression<String>? payload,
    Expression<int>? replacedBySeq,
    Expression<int>? createdAtEpoch,
    Expression<int>? expiresAtEpoch,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (scope != null) 'scope': scope,
      if (entityType != null) 'entity_type': entityType,
      if (entityId != null) 'entity_id': entityId,
      if (payload != null) 'payload': payload,
      if (replacedBySeq != null) 'replaced_by_seq': replacedBySeq,
      if (createdAtEpoch != null) 'created_at_epoch': createdAtEpoch,
      if (expiresAtEpoch != null) 'expires_at_epoch': expiresAtEpoch,
    });
  }

  LocalSnapshotsCompanion copyWith({
    Value<int>? id,
    Value<String>? scope,
    Value<String>? entityType,
    Value<String>? entityId,
    Value<String>? payload,
    Value<int>? replacedBySeq,
    Value<int>? createdAtEpoch,
    Value<int>? expiresAtEpoch,
  }) {
    return LocalSnapshotsCompanion(
      id: id ?? this.id,
      scope: scope ?? this.scope,
      entityType: entityType ?? this.entityType,
      entityId: entityId ?? this.entityId,
      payload: payload ?? this.payload,
      replacedBySeq: replacedBySeq ?? this.replacedBySeq,
      createdAtEpoch: createdAtEpoch ?? this.createdAtEpoch,
      expiresAtEpoch: expiresAtEpoch ?? this.expiresAtEpoch,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (scope.present) {
      map['scope'] = Variable<String>(scope.value);
    }
    if (entityType.present) {
      map['entity_type'] = Variable<String>(entityType.value);
    }
    if (entityId.present) {
      map['entity_id'] = Variable<String>(entityId.value);
    }
    if (payload.present) {
      map['payload'] = Variable<String>(payload.value);
    }
    if (replacedBySeq.present) {
      map['replaced_by_seq'] = Variable<int>(replacedBySeq.value);
    }
    if (createdAtEpoch.present) {
      map['created_at_epoch'] = Variable<int>(createdAtEpoch.value);
    }
    if (expiresAtEpoch.present) {
      map['expires_at_epoch'] = Variable<int>(expiresAtEpoch.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalSnapshotsCompanion(')
          ..write('id: $id, ')
          ..write('scope: $scope, ')
          ..write('entityType: $entityType, ')
          ..write('entityId: $entityId, ')
          ..write('payload: $payload, ')
          ..write('replacedBySeq: $replacedBySeq, ')
          ..write('createdAtEpoch: $createdAtEpoch, ')
          ..write('expiresAtEpoch: $expiresAtEpoch')
          ..write(')'))
        .toString();
  }
}

class $SyncStatesTable extends SyncStates
    with TableInfo<$SyncStatesTable, SyncStateRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $SyncStatesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _scopeMeta = const VerificationMeta('scope');
  @override
  late final GeneratedColumn<String> scope = GeneratedColumn<String>(
    'scope',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _cursorMeta = const VerificationMeta('cursor');
  @override
  late final GeneratedColumn<int> cursor = GeneratedColumn<int>(
    'cursor',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _lastSyncedAtEpochMeta = const VerificationMeta(
    'lastSyncedAtEpoch',
  );
  @override
  late final GeneratedColumn<int> lastSyncedAtEpoch = GeneratedColumn<int>(
    'last_synced_at_epoch',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [scope, cursor, lastSyncedAtEpoch];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'sync_states';
  @override
  VerificationContext validateIntegrity(
    Insertable<SyncStateRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('scope')) {
      context.handle(
        _scopeMeta,
        scope.isAcceptableOrUnknown(data['scope']!, _scopeMeta),
      );
    } else if (isInserting) {
      context.missing(_scopeMeta);
    }
    if (data.containsKey('cursor')) {
      context.handle(
        _cursorMeta,
        cursor.isAcceptableOrUnknown(data['cursor']!, _cursorMeta),
      );
    }
    if (data.containsKey('last_synced_at_epoch')) {
      context.handle(
        _lastSyncedAtEpochMeta,
        lastSyncedAtEpoch.isAcceptableOrUnknown(
          data['last_synced_at_epoch']!,
          _lastSyncedAtEpochMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {scope};
  @override
  SyncStateRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return SyncStateRow(
      scope: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}scope'],
      )!,
      cursor: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}cursor'],
      )!,
      lastSyncedAtEpoch: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}last_synced_at_epoch'],
      ),
    );
  }

  @override
  $SyncStatesTable createAlias(String alias) {
    return $SyncStatesTable(attachedDatabase, alias);
  }
}

class SyncStateRow extends DataClass implements Insertable<SyncStateRow> {
  final String scope;
  final int cursor;
  final int? lastSyncedAtEpoch;
  const SyncStateRow({
    required this.scope,
    required this.cursor,
    this.lastSyncedAtEpoch,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['scope'] = Variable<String>(scope);
    map['cursor'] = Variable<int>(cursor);
    if (!nullToAbsent || lastSyncedAtEpoch != null) {
      map['last_synced_at_epoch'] = Variable<int>(lastSyncedAtEpoch);
    }
    return map;
  }

  SyncStatesCompanion toCompanion(bool nullToAbsent) {
    return SyncStatesCompanion(
      scope: Value(scope),
      cursor: Value(cursor),
      lastSyncedAtEpoch: lastSyncedAtEpoch == null && nullToAbsent
          ? const Value.absent()
          : Value(lastSyncedAtEpoch),
    );
  }

  factory SyncStateRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return SyncStateRow(
      scope: serializer.fromJson<String>(json['scope']),
      cursor: serializer.fromJson<int>(json['cursor']),
      lastSyncedAtEpoch: serializer.fromJson<int?>(json['lastSyncedAtEpoch']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'scope': serializer.toJson<String>(scope),
      'cursor': serializer.toJson<int>(cursor),
      'lastSyncedAtEpoch': serializer.toJson<int?>(lastSyncedAtEpoch),
    };
  }

  SyncStateRow copyWith({
    String? scope,
    int? cursor,
    Value<int?> lastSyncedAtEpoch = const Value.absent(),
  }) => SyncStateRow(
    scope: scope ?? this.scope,
    cursor: cursor ?? this.cursor,
    lastSyncedAtEpoch: lastSyncedAtEpoch.present
        ? lastSyncedAtEpoch.value
        : this.lastSyncedAtEpoch,
  );
  SyncStateRow copyWithCompanion(SyncStatesCompanion data) {
    return SyncStateRow(
      scope: data.scope.present ? data.scope.value : this.scope,
      cursor: data.cursor.present ? data.cursor.value : this.cursor,
      lastSyncedAtEpoch: data.lastSyncedAtEpoch.present
          ? data.lastSyncedAtEpoch.value
          : this.lastSyncedAtEpoch,
    );
  }

  @override
  String toString() {
    return (StringBuffer('SyncStateRow(')
          ..write('scope: $scope, ')
          ..write('cursor: $cursor, ')
          ..write('lastSyncedAtEpoch: $lastSyncedAtEpoch')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(scope, cursor, lastSyncedAtEpoch);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncStateRow &&
          other.scope == this.scope &&
          other.cursor == this.cursor &&
          other.lastSyncedAtEpoch == this.lastSyncedAtEpoch);
}

class SyncStatesCompanion extends UpdateCompanion<SyncStateRow> {
  final Value<String> scope;
  final Value<int> cursor;
  final Value<int?> lastSyncedAtEpoch;
  final Value<int> rowid;
  const SyncStatesCompanion({
    this.scope = const Value.absent(),
    this.cursor = const Value.absent(),
    this.lastSyncedAtEpoch = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  SyncStatesCompanion.insert({
    required String scope,
    this.cursor = const Value.absent(),
    this.lastSyncedAtEpoch = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : scope = Value(scope);
  static Insertable<SyncStateRow> custom({
    Expression<String>? scope,
    Expression<int>? cursor,
    Expression<int>? lastSyncedAtEpoch,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (scope != null) 'scope': scope,
      if (cursor != null) 'cursor': cursor,
      if (lastSyncedAtEpoch != null) 'last_synced_at_epoch': lastSyncedAtEpoch,
      if (rowid != null) 'rowid': rowid,
    });
  }

  SyncStatesCompanion copyWith({
    Value<String>? scope,
    Value<int>? cursor,
    Value<int?>? lastSyncedAtEpoch,
    Value<int>? rowid,
  }) {
    return SyncStatesCompanion(
      scope: scope ?? this.scope,
      cursor: cursor ?? this.cursor,
      lastSyncedAtEpoch: lastSyncedAtEpoch ?? this.lastSyncedAtEpoch,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (scope.present) {
      map['scope'] = Variable<String>(scope.value);
    }
    if (cursor.present) {
      map['cursor'] = Variable<int>(cursor.value);
    }
    if (lastSyncedAtEpoch.present) {
      map['last_synced_at_epoch'] = Variable<int>(lastSyncedAtEpoch.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('SyncStatesCompanion(')
          ..write('scope: $scope, ')
          ..write('cursor: $cursor, ')
          ..write('lastSyncedAtEpoch: $lastSyncedAtEpoch, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppDatabase extends GeneratedDatabase {
  _$AppDatabase(QueryExecutor e) : super(e);
  $AppDatabaseManager get managers => $AppDatabaseManager(this);
  late final $LocalEntitiesTable localEntities = $LocalEntitiesTable(this);
  late final $MutationsTable mutations = $MutationsTable(this);
  late final $LocalSnapshotsTable localSnapshots = $LocalSnapshotsTable(this);
  late final $SyncStatesTable syncStates = $SyncStatesTable(this);
  late final Index idxLocalEntitiesList = Index(
    'idx_local_entities_list',
    'CREATE INDEX idx_local_entities_list ON local_entities (scope, entity_type, sync_seq)',
  );
  late final Index idxLocalEntitiesDue = Index(
    'idx_local_entities_due',
    'CREATE INDEX idx_local_entities_due ON local_entities (scope, entity_type, due_at_epoch)',
  );
  late final Index idxLocalEntitiesCursor = Index(
    'idx_local_entities_cursor',
    'CREATE INDEX idx_local_entities_cursor ON local_entities (scope, sync_seq)',
  );
  late final Index idxMutationsPending = Index(
    'idx_mutations_pending',
    'CREATE INDEX idx_mutations_pending ON mutations (scope, status, enqueue_order)',
  );
  late final Index idxMutationsEntity = Index(
    'idx_mutations_entity',
    'CREATE INDEX idx_mutations_entity ON mutations (scope, entity_type, entity_id)',
  );
  late final Index idxLocalSnapshotsEntity = Index(
    'idx_local_snapshots_entity',
    'CREATE INDEX idx_local_snapshots_entity ON local_snapshots (scope, entity_type, entity_id, id)',
  );
  late final Index idxLocalSnapshotsExpiry = Index(
    'idx_local_snapshots_expiry',
    'CREATE INDEX idx_local_snapshots_expiry ON local_snapshots (expires_at_epoch)',
  );
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    localEntities,
    mutations,
    localSnapshots,
    syncStates,
    idxLocalEntitiesList,
    idxLocalEntitiesDue,
    idxLocalEntitiesCursor,
    idxMutationsPending,
    idxMutationsEntity,
    idxLocalSnapshotsEntity,
    idxLocalSnapshotsExpiry,
  ];
}

typedef $$LocalEntitiesTableCreateCompanionBuilder =
    LocalEntitiesCompanion Function({
      required String scope,
      required String entityType,
      required String entityId,
      required String payload,
      Value<int> syncSeq,
      Value<String> syncStatus,
      Value<int?> dueAtEpoch,
      Value<int> rowid,
    });
typedef $$LocalEntitiesTableUpdateCompanionBuilder =
    LocalEntitiesCompanion Function({
      Value<String> scope,
      Value<String> entityType,
      Value<String> entityId,
      Value<String> payload,
      Value<int> syncSeq,
      Value<String> syncStatus,
      Value<int?> dueAtEpoch,
      Value<int> rowid,
    });

class $$LocalEntitiesTableFilterComposer
    extends Composer<_$AppDatabase, $LocalEntitiesTable> {
  $$LocalEntitiesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get scope => $composableBuilder(
    column: $table.scope,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get entityType => $composableBuilder(
    column: $table.entityType,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get entityId => $composableBuilder(
    column: $table.entityId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get payload => $composableBuilder(
    column: $table.payload,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get syncSeq => $composableBuilder(
    column: $table.syncSeq,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get syncStatus => $composableBuilder(
    column: $table.syncStatus,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get dueAtEpoch => $composableBuilder(
    column: $table.dueAtEpoch,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalEntitiesTableOrderingComposer
    extends Composer<_$AppDatabase, $LocalEntitiesTable> {
  $$LocalEntitiesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get scope => $composableBuilder(
    column: $table.scope,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get entityType => $composableBuilder(
    column: $table.entityType,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get entityId => $composableBuilder(
    column: $table.entityId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get payload => $composableBuilder(
    column: $table.payload,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get syncSeq => $composableBuilder(
    column: $table.syncSeq,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get syncStatus => $composableBuilder(
    column: $table.syncStatus,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get dueAtEpoch => $composableBuilder(
    column: $table.dueAtEpoch,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalEntitiesTableAnnotationComposer
    extends Composer<_$AppDatabase, $LocalEntitiesTable> {
  $$LocalEntitiesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get scope =>
      $composableBuilder(column: $table.scope, builder: (column) => column);

  GeneratedColumn<String> get entityType => $composableBuilder(
    column: $table.entityType,
    builder: (column) => column,
  );

  GeneratedColumn<String> get entityId =>
      $composableBuilder(column: $table.entityId, builder: (column) => column);

  GeneratedColumn<String> get payload =>
      $composableBuilder(column: $table.payload, builder: (column) => column);

  GeneratedColumn<int> get syncSeq =>
      $composableBuilder(column: $table.syncSeq, builder: (column) => column);

  GeneratedColumn<String> get syncStatus => $composableBuilder(
    column: $table.syncStatus,
    builder: (column) => column,
  );

  GeneratedColumn<int> get dueAtEpoch => $composableBuilder(
    column: $table.dueAtEpoch,
    builder: (column) => column,
  );
}

class $$LocalEntitiesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $LocalEntitiesTable,
          LocalEntityRow,
          $$LocalEntitiesTableFilterComposer,
          $$LocalEntitiesTableOrderingComposer,
          $$LocalEntitiesTableAnnotationComposer,
          $$LocalEntitiesTableCreateCompanionBuilder,
          $$LocalEntitiesTableUpdateCompanionBuilder,
          (
            LocalEntityRow,
            BaseReferences<_$AppDatabase, $LocalEntitiesTable, LocalEntityRow>,
          ),
          LocalEntityRow,
          PrefetchHooks Function()
        > {
  $$LocalEntitiesTableTableManager(_$AppDatabase db, $LocalEntitiesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalEntitiesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalEntitiesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalEntitiesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> scope = const Value.absent(),
                Value<String> entityType = const Value.absent(),
                Value<String> entityId = const Value.absent(),
                Value<String> payload = const Value.absent(),
                Value<int> syncSeq = const Value.absent(),
                Value<String> syncStatus = const Value.absent(),
                Value<int?> dueAtEpoch = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalEntitiesCompanion(
                scope: scope,
                entityType: entityType,
                entityId: entityId,
                payload: payload,
                syncSeq: syncSeq,
                syncStatus: syncStatus,
                dueAtEpoch: dueAtEpoch,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String scope,
                required String entityType,
                required String entityId,
                required String payload,
                Value<int> syncSeq = const Value.absent(),
                Value<String> syncStatus = const Value.absent(),
                Value<int?> dueAtEpoch = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalEntitiesCompanion.insert(
                scope: scope,
                entityType: entityType,
                entityId: entityId,
                payload: payload,
                syncSeq: syncSeq,
                syncStatus: syncStatus,
                dueAtEpoch: dueAtEpoch,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalEntitiesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $LocalEntitiesTable,
      LocalEntityRow,
      $$LocalEntitiesTableFilterComposer,
      $$LocalEntitiesTableOrderingComposer,
      $$LocalEntitiesTableAnnotationComposer,
      $$LocalEntitiesTableCreateCompanionBuilder,
      $$LocalEntitiesTableUpdateCompanionBuilder,
      (
        LocalEntityRow,
        BaseReferences<_$AppDatabase, $LocalEntitiesTable, LocalEntityRow>,
      ),
      LocalEntityRow,
      PrefetchHooks Function()
    >;
typedef $$MutationsTableCreateCompanionBuilder =
    MutationsCompanion Function({
      Value<int> enqueueOrder,
      required String scope,
      required String mutationId,
      required String entityType,
      required String entityId,
      required String op,
      Value<int> baseSeq,
      required String clientUpdatedAt,
      Value<String?> payload,
      Value<String> status,
      Value<String> failureCode,
      Value<String> failureMessage,
    });
typedef $$MutationsTableUpdateCompanionBuilder =
    MutationsCompanion Function({
      Value<int> enqueueOrder,
      Value<String> scope,
      Value<String> mutationId,
      Value<String> entityType,
      Value<String> entityId,
      Value<String> op,
      Value<int> baseSeq,
      Value<String> clientUpdatedAt,
      Value<String?> payload,
      Value<String> status,
      Value<String> failureCode,
      Value<String> failureMessage,
    });

class $$MutationsTableFilterComposer
    extends Composer<_$AppDatabase, $MutationsTable> {
  $$MutationsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get enqueueOrder => $composableBuilder(
    column: $table.enqueueOrder,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get scope => $composableBuilder(
    column: $table.scope,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get mutationId => $composableBuilder(
    column: $table.mutationId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get entityType => $composableBuilder(
    column: $table.entityType,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get entityId => $composableBuilder(
    column: $table.entityId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get op => $composableBuilder(
    column: $table.op,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get baseSeq => $composableBuilder(
    column: $table.baseSeq,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get clientUpdatedAt => $composableBuilder(
    column: $table.clientUpdatedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get payload => $composableBuilder(
    column: $table.payload,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get failureCode => $composableBuilder(
    column: $table.failureCode,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get failureMessage => $composableBuilder(
    column: $table.failureMessage,
    builder: (column) => ColumnFilters(column),
  );
}

class $$MutationsTableOrderingComposer
    extends Composer<_$AppDatabase, $MutationsTable> {
  $$MutationsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get enqueueOrder => $composableBuilder(
    column: $table.enqueueOrder,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get scope => $composableBuilder(
    column: $table.scope,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get mutationId => $composableBuilder(
    column: $table.mutationId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get entityType => $composableBuilder(
    column: $table.entityType,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get entityId => $composableBuilder(
    column: $table.entityId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get op => $composableBuilder(
    column: $table.op,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get baseSeq => $composableBuilder(
    column: $table.baseSeq,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get clientUpdatedAt => $composableBuilder(
    column: $table.clientUpdatedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get payload => $composableBuilder(
    column: $table.payload,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get failureCode => $composableBuilder(
    column: $table.failureCode,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get failureMessage => $composableBuilder(
    column: $table.failureMessage,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$MutationsTableAnnotationComposer
    extends Composer<_$AppDatabase, $MutationsTable> {
  $$MutationsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get enqueueOrder => $composableBuilder(
    column: $table.enqueueOrder,
    builder: (column) => column,
  );

  GeneratedColumn<String> get scope =>
      $composableBuilder(column: $table.scope, builder: (column) => column);

  GeneratedColumn<String> get mutationId => $composableBuilder(
    column: $table.mutationId,
    builder: (column) => column,
  );

  GeneratedColumn<String> get entityType => $composableBuilder(
    column: $table.entityType,
    builder: (column) => column,
  );

  GeneratedColumn<String> get entityId =>
      $composableBuilder(column: $table.entityId, builder: (column) => column);

  GeneratedColumn<String> get op =>
      $composableBuilder(column: $table.op, builder: (column) => column);

  GeneratedColumn<int> get baseSeq =>
      $composableBuilder(column: $table.baseSeq, builder: (column) => column);

  GeneratedColumn<String> get clientUpdatedAt => $composableBuilder(
    column: $table.clientUpdatedAt,
    builder: (column) => column,
  );

  GeneratedColumn<String> get payload =>
      $composableBuilder(column: $table.payload, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get failureCode => $composableBuilder(
    column: $table.failureCode,
    builder: (column) => column,
  );

  GeneratedColumn<String> get failureMessage => $composableBuilder(
    column: $table.failureMessage,
    builder: (column) => column,
  );
}

class $$MutationsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $MutationsTable,
          MutationRow,
          $$MutationsTableFilterComposer,
          $$MutationsTableOrderingComposer,
          $$MutationsTableAnnotationComposer,
          $$MutationsTableCreateCompanionBuilder,
          $$MutationsTableUpdateCompanionBuilder,
          (
            MutationRow,
            BaseReferences<_$AppDatabase, $MutationsTable, MutationRow>,
          ),
          MutationRow,
          PrefetchHooks Function()
        > {
  $$MutationsTableTableManager(_$AppDatabase db, $MutationsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$MutationsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$MutationsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$MutationsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> enqueueOrder = const Value.absent(),
                Value<String> scope = const Value.absent(),
                Value<String> mutationId = const Value.absent(),
                Value<String> entityType = const Value.absent(),
                Value<String> entityId = const Value.absent(),
                Value<String> op = const Value.absent(),
                Value<int> baseSeq = const Value.absent(),
                Value<String> clientUpdatedAt = const Value.absent(),
                Value<String?> payload = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String> failureCode = const Value.absent(),
                Value<String> failureMessage = const Value.absent(),
              }) => MutationsCompanion(
                enqueueOrder: enqueueOrder,
                scope: scope,
                mutationId: mutationId,
                entityType: entityType,
                entityId: entityId,
                op: op,
                baseSeq: baseSeq,
                clientUpdatedAt: clientUpdatedAt,
                payload: payload,
                status: status,
                failureCode: failureCode,
                failureMessage: failureMessage,
              ),
          createCompanionCallback:
              ({
                Value<int> enqueueOrder = const Value.absent(),
                required String scope,
                required String mutationId,
                required String entityType,
                required String entityId,
                required String op,
                Value<int> baseSeq = const Value.absent(),
                required String clientUpdatedAt,
                Value<String?> payload = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String> failureCode = const Value.absent(),
                Value<String> failureMessage = const Value.absent(),
              }) => MutationsCompanion.insert(
                enqueueOrder: enqueueOrder,
                scope: scope,
                mutationId: mutationId,
                entityType: entityType,
                entityId: entityId,
                op: op,
                baseSeq: baseSeq,
                clientUpdatedAt: clientUpdatedAt,
                payload: payload,
                status: status,
                failureCode: failureCode,
                failureMessage: failureMessage,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$MutationsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $MutationsTable,
      MutationRow,
      $$MutationsTableFilterComposer,
      $$MutationsTableOrderingComposer,
      $$MutationsTableAnnotationComposer,
      $$MutationsTableCreateCompanionBuilder,
      $$MutationsTableUpdateCompanionBuilder,
      (
        MutationRow,
        BaseReferences<_$AppDatabase, $MutationsTable, MutationRow>,
      ),
      MutationRow,
      PrefetchHooks Function()
    >;
typedef $$LocalSnapshotsTableCreateCompanionBuilder =
    LocalSnapshotsCompanion Function({
      Value<int> id,
      required String scope,
      required String entityType,
      required String entityId,
      required String payload,
      Value<int> replacedBySeq,
      required int createdAtEpoch,
      required int expiresAtEpoch,
    });
typedef $$LocalSnapshotsTableUpdateCompanionBuilder =
    LocalSnapshotsCompanion Function({
      Value<int> id,
      Value<String> scope,
      Value<String> entityType,
      Value<String> entityId,
      Value<String> payload,
      Value<int> replacedBySeq,
      Value<int> createdAtEpoch,
      Value<int> expiresAtEpoch,
    });

class $$LocalSnapshotsTableFilterComposer
    extends Composer<_$AppDatabase, $LocalSnapshotsTable> {
  $$LocalSnapshotsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get scope => $composableBuilder(
    column: $table.scope,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get entityType => $composableBuilder(
    column: $table.entityType,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get entityId => $composableBuilder(
    column: $table.entityId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get payload => $composableBuilder(
    column: $table.payload,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get replacedBySeq => $composableBuilder(
    column: $table.replacedBySeq,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get createdAtEpoch => $composableBuilder(
    column: $table.createdAtEpoch,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get expiresAtEpoch => $composableBuilder(
    column: $table.expiresAtEpoch,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalSnapshotsTableOrderingComposer
    extends Composer<_$AppDatabase, $LocalSnapshotsTable> {
  $$LocalSnapshotsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get scope => $composableBuilder(
    column: $table.scope,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get entityType => $composableBuilder(
    column: $table.entityType,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get entityId => $composableBuilder(
    column: $table.entityId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get payload => $composableBuilder(
    column: $table.payload,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get replacedBySeq => $composableBuilder(
    column: $table.replacedBySeq,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get createdAtEpoch => $composableBuilder(
    column: $table.createdAtEpoch,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get expiresAtEpoch => $composableBuilder(
    column: $table.expiresAtEpoch,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalSnapshotsTableAnnotationComposer
    extends Composer<_$AppDatabase, $LocalSnapshotsTable> {
  $$LocalSnapshotsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get scope =>
      $composableBuilder(column: $table.scope, builder: (column) => column);

  GeneratedColumn<String> get entityType => $composableBuilder(
    column: $table.entityType,
    builder: (column) => column,
  );

  GeneratedColumn<String> get entityId =>
      $composableBuilder(column: $table.entityId, builder: (column) => column);

  GeneratedColumn<String> get payload =>
      $composableBuilder(column: $table.payload, builder: (column) => column);

  GeneratedColumn<int> get replacedBySeq => $composableBuilder(
    column: $table.replacedBySeq,
    builder: (column) => column,
  );

  GeneratedColumn<int> get createdAtEpoch => $composableBuilder(
    column: $table.createdAtEpoch,
    builder: (column) => column,
  );

  GeneratedColumn<int> get expiresAtEpoch => $composableBuilder(
    column: $table.expiresAtEpoch,
    builder: (column) => column,
  );
}

class $$LocalSnapshotsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $LocalSnapshotsTable,
          LocalSnapshotRow,
          $$LocalSnapshotsTableFilterComposer,
          $$LocalSnapshotsTableOrderingComposer,
          $$LocalSnapshotsTableAnnotationComposer,
          $$LocalSnapshotsTableCreateCompanionBuilder,
          $$LocalSnapshotsTableUpdateCompanionBuilder,
          (
            LocalSnapshotRow,
            BaseReferences<
              _$AppDatabase,
              $LocalSnapshotsTable,
              LocalSnapshotRow
            >,
          ),
          LocalSnapshotRow,
          PrefetchHooks Function()
        > {
  $$LocalSnapshotsTableTableManager(
    _$AppDatabase db,
    $LocalSnapshotsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalSnapshotsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalSnapshotsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalSnapshotsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> scope = const Value.absent(),
                Value<String> entityType = const Value.absent(),
                Value<String> entityId = const Value.absent(),
                Value<String> payload = const Value.absent(),
                Value<int> replacedBySeq = const Value.absent(),
                Value<int> createdAtEpoch = const Value.absent(),
                Value<int> expiresAtEpoch = const Value.absent(),
              }) => LocalSnapshotsCompanion(
                id: id,
                scope: scope,
                entityType: entityType,
                entityId: entityId,
                payload: payload,
                replacedBySeq: replacedBySeq,
                createdAtEpoch: createdAtEpoch,
                expiresAtEpoch: expiresAtEpoch,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String scope,
                required String entityType,
                required String entityId,
                required String payload,
                Value<int> replacedBySeq = const Value.absent(),
                required int createdAtEpoch,
                required int expiresAtEpoch,
              }) => LocalSnapshotsCompanion.insert(
                id: id,
                scope: scope,
                entityType: entityType,
                entityId: entityId,
                payload: payload,
                replacedBySeq: replacedBySeq,
                createdAtEpoch: createdAtEpoch,
                expiresAtEpoch: expiresAtEpoch,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalSnapshotsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $LocalSnapshotsTable,
      LocalSnapshotRow,
      $$LocalSnapshotsTableFilterComposer,
      $$LocalSnapshotsTableOrderingComposer,
      $$LocalSnapshotsTableAnnotationComposer,
      $$LocalSnapshotsTableCreateCompanionBuilder,
      $$LocalSnapshotsTableUpdateCompanionBuilder,
      (
        LocalSnapshotRow,
        BaseReferences<_$AppDatabase, $LocalSnapshotsTable, LocalSnapshotRow>,
      ),
      LocalSnapshotRow,
      PrefetchHooks Function()
    >;
typedef $$SyncStatesTableCreateCompanionBuilder =
    SyncStatesCompanion Function({
      required String scope,
      Value<int> cursor,
      Value<int?> lastSyncedAtEpoch,
      Value<int> rowid,
    });
typedef $$SyncStatesTableUpdateCompanionBuilder =
    SyncStatesCompanion Function({
      Value<String> scope,
      Value<int> cursor,
      Value<int?> lastSyncedAtEpoch,
      Value<int> rowid,
    });

class $$SyncStatesTableFilterComposer
    extends Composer<_$AppDatabase, $SyncStatesTable> {
  $$SyncStatesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get scope => $composableBuilder(
    column: $table.scope,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get cursor => $composableBuilder(
    column: $table.cursor,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get lastSyncedAtEpoch => $composableBuilder(
    column: $table.lastSyncedAtEpoch,
    builder: (column) => ColumnFilters(column),
  );
}

class $$SyncStatesTableOrderingComposer
    extends Composer<_$AppDatabase, $SyncStatesTable> {
  $$SyncStatesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get scope => $composableBuilder(
    column: $table.scope,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get cursor => $composableBuilder(
    column: $table.cursor,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get lastSyncedAtEpoch => $composableBuilder(
    column: $table.lastSyncedAtEpoch,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$SyncStatesTableAnnotationComposer
    extends Composer<_$AppDatabase, $SyncStatesTable> {
  $$SyncStatesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get scope =>
      $composableBuilder(column: $table.scope, builder: (column) => column);

  GeneratedColumn<int> get cursor =>
      $composableBuilder(column: $table.cursor, builder: (column) => column);

  GeneratedColumn<int> get lastSyncedAtEpoch => $composableBuilder(
    column: $table.lastSyncedAtEpoch,
    builder: (column) => column,
  );
}

class $$SyncStatesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $SyncStatesTable,
          SyncStateRow,
          $$SyncStatesTableFilterComposer,
          $$SyncStatesTableOrderingComposer,
          $$SyncStatesTableAnnotationComposer,
          $$SyncStatesTableCreateCompanionBuilder,
          $$SyncStatesTableUpdateCompanionBuilder,
          (
            SyncStateRow,
            BaseReferences<_$AppDatabase, $SyncStatesTable, SyncStateRow>,
          ),
          SyncStateRow,
          PrefetchHooks Function()
        > {
  $$SyncStatesTableTableManager(_$AppDatabase db, $SyncStatesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$SyncStatesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$SyncStatesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$SyncStatesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> scope = const Value.absent(),
                Value<int> cursor = const Value.absent(),
                Value<int?> lastSyncedAtEpoch = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => SyncStatesCompanion(
                scope: scope,
                cursor: cursor,
                lastSyncedAtEpoch: lastSyncedAtEpoch,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String scope,
                Value<int> cursor = const Value.absent(),
                Value<int?> lastSyncedAtEpoch = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => SyncStatesCompanion.insert(
                scope: scope,
                cursor: cursor,
                lastSyncedAtEpoch: lastSyncedAtEpoch,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$SyncStatesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $SyncStatesTable,
      SyncStateRow,
      $$SyncStatesTableFilterComposer,
      $$SyncStatesTableOrderingComposer,
      $$SyncStatesTableAnnotationComposer,
      $$SyncStatesTableCreateCompanionBuilder,
      $$SyncStatesTableUpdateCompanionBuilder,
      (
        SyncStateRow,
        BaseReferences<_$AppDatabase, $SyncStatesTable, SyncStateRow>,
      ),
      SyncStateRow,
      PrefetchHooks Function()
    >;

class $AppDatabaseManager {
  final _$AppDatabase _db;
  $AppDatabaseManager(this._db);
  $$LocalEntitiesTableTableManager get localEntities =>
      $$LocalEntitiesTableTableManager(_db, _db.localEntities);
  $$MutationsTableTableManager get mutations =>
      $$MutationsTableTableManager(_db, _db.mutations);
  $$LocalSnapshotsTableTableManager get localSnapshots =>
      $$LocalSnapshotsTableTableManager(_db, _db.localSnapshots);
  $$SyncStatesTableTableManager get syncStates =>
      $$SyncStatesTableTableManager(_db, _db.syncStates);
}
