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
  }) : _storage = storage ?? const FlutterSecureStorage(),
       _idGenerator = idGenerator ?? _newDeviceId;

  static const String storageKey = 'device_id';

  final FlutterSecureStorage _storage;
  final String Function() _idGenerator;
  Future<String>? _pending;

  @override
  Future<String> getOrCreate() => _pending ??= _resolve();

  Future<String> _resolve() async {
    try {
      final existing = await _storage.read(key: storageKey);
      if (existing != null && existing.isNotEmpty) {
        return existing;
      }
      final created = _idGenerator();
      await _storage.write(key: storageKey, value: created);
      return created;
    } finally {
      _pending = null;
    }
  }
}
