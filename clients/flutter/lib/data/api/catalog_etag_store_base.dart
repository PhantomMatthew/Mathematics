abstract interface class CatalogEtagStore {
  Future<String?> load();

  Future<void> save(String etag);

  Future<void> clear();
}

class MemoryCatalogEtagStore implements CatalogEtagStore {
  MemoryCatalogEtagStore([this._etag]);

  String? _etag;

  @override
  Future<String?> load() async => _etag;

  @override
  Future<void> save(String etag) async {
    _etag = etag;
  }

  @override
  Future<void> clear() async {
    _etag = null;
  }
}
