import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

abstract interface class DeviceIdStore {
  Future<String> getOrCreate();
}

String _newDeviceId() => const Uuid().v4();

class MemoryDeviceIdStore implements DeviceIdStore {
  MemoryDeviceIdStore({String? deviceId, String Function()? idGenerator})
    : _deviceId = deviceId,
      _idGenerator = idGenerator ?? _newDeviceId;

  String? _deviceId;
  final String Function() _idGenerator;
  Future<String>? _pending;

  @override
  Future<String> getOrCreate() {
    final deviceId = _deviceId;
    if (deviceId != null) {
      return Future<String>.value(deviceId);
    }
    return _pending ??= _resolve();
  }

  Future<String> _resolve() async {
    try {
      return _deviceId ??= _idGenerator();
    } finally {
      _pending = null;
    }
  }
}

class SecureDeviceIdStore implements DeviceIdStore {
  SecureDeviceIdStore({
    FlutterSecureStorage? storage,
    String Function()? idGenerator,
    File? fallbackFile,
  }) : _storage = storage ?? const FlutterSecureStorage(),
       _idGenerator = idGenerator ?? _newDeviceId,
       _fallbackFile = fallbackFile;

  static const String storageKey = 'device_id';

  final FlutterSecureStorage _storage;
  final String Function() _idGenerator;
  final File? _fallbackFile;
  Future<String>? _pending;

  @override
  Future<String> getOrCreate() => _pending ??= _resolve();

  Future<String> _resolve() async {
    try {
      try {
        final existing = await _storage.read(key: storageKey);
        if (existing != null && existing.isNotEmpty) {
          return existing;
        }
        final created = await _readFallback() ?? _idGenerator();
        await _storage.write(key: storageKey, value: created);
        return created;
      } on PlatformException {
        final fallback = _fallbackFile;
        if (fallback == null) rethrow;
        final created = await _readFallback() ?? _idGenerator();
        await fallback.parent.create(recursive: true);
        await fallback.writeAsString(created, flush: true);
        return created;
      }
    } finally {
      _pending = null;
    }
  }

  Future<String?> _readFallback() async {
    final fallback = _fallbackFile;
    if (fallback == null || !await fallback.exists()) return null;
    final existing = await fallback.readAsString();
    return existing.isEmpty ? null : existing;
  }
}
