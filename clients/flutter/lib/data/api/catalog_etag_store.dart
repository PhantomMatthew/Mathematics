import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'catalog_etag_store_base.dart';

export 'catalog_etag_store_base.dart';

class SecureCatalogEtagStore implements CatalogEtagStore {
  SecureCatalogEtagStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const String storageKey = 'catalog_etag';

  final FlutterSecureStorage _storage;

  @override
  Future<String?> load() => _storage.read(key: storageKey);

  @override
  Future<void> save(String etag) {
    return _storage.write(key: storageKey, value: etag);
  }

  @override
  Future<void> clear() {
    return _storage.delete(key: storageKey);
  }
}
