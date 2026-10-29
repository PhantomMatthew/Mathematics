import '../models/sync.dart';

class CursorExpiredException implements Exception {
  const CursorExpiredException(this.scope, this.minAvailableSeq);

  final String scope;
  final int minAvailableSeq;

  @override
  String toString() =>
      'CURSOR_EXPIRED scope=$scope min_available_seq=$minAvailableSeq';
}

abstract interface class SyncApi {
  Future<PushResponse> push(String scope, List<Mutation> mutations);

  Future<PullResponse> pull(String scope, int cursor, int limit);

  Future<void> clearCatalogEtag();

  void cancelSync();
}
