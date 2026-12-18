import 'dart:io';

import 'package:math_mistakes/core/sync/process_sync_lock.dart';
import 'package:math_mistakes/core/sync/sync_engine.dart';
import 'package:math_mistakes/core/sync/sync_scheduler.dart';
import 'package:math_mistakes/core/upload/connectivity_monitor.dart';
import 'package:math_mistakes/core/upload/pending_upload_file_store.dart';
import 'package:math_mistakes/core/upload/upload_scheduler.dart';
import 'package:math_mistakes/data/api/api_client.dart';
import 'package:math_mistakes/data/api/catalog_etag_store.dart';
import 'package:math_mistakes/data/auth/device_id_store.dart';
import 'package:math_mistakes/data/auth/token_store.dart';
import 'package:math_mistakes/data/db/database_factory.dart';
import 'package:math_mistakes/data/db/drift_local_store.dart';
import 'package:math_mistakes/data/repository/api_client_app_gateway.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:path_provider/path_provider.dart';

class ProductionDependencies {
  const ProductionDependencies({
    required this.repository,
    required this.syncScheduler,
    required this.uploadScheduler,
    required this.store,
  });

  final AppRepository repository;
  final SyncScheduler syncScheduler;
  final UploadScheduler uploadScheduler;
  final DriftLocalStore store;

  Future<void> close() async {
    syncScheduler.dispose();
    uploadScheduler.dispose();
    await repository.dispose();
    await store.close();
  }
}

Future<ProductionDependencies> createProductionDependencies() async {
  final database = await LocalDatabaseFactory.openProduction();
  final store = DriftLocalStore(database);
  final tokenStore = SecureTokenStore();
  final catalogEtagStore = SecureCatalogEtagStore();
  final applicationSupport = await getApplicationSupportDirectory();
  final deviceId = await SecureDeviceIdStore(
    fallbackFile: File('${applicationSupport.path}/device_id'),
  ).getOrCreate();

  late final AppRepository repository;
  late final SyncScheduler syncScheduler;
  final apiClient = ApiClient(
    deviceId: deviceId,
    tokenStore: tokenStore,
    catalogEtagStore: catalogEtagStore,
    onSessionInvalidated: () {
      Future.microtask(repository.handleSessionInvalidated).ignore();
    },
  );
  final gateway = ApiClientAppGateway(apiClient);
  final lock = ProcessSyncLock(database);
  final syncEngine = SyncEngine(
    api: gateway,
    store: store,
    executor: lock.run,
    prepareSession: gateway.prepareSyncSession,
  );
  repository = AppRepository(
    api: gateway,
    store: store,
    syncEngine: syncEngine,
    syncExecutor: lock.run,
    onLocalChange: () => syncScheduler.onLocalChange(),
    onBeforeLogout: () async {
      if (Platform.isAndroid || Platform.isIOS) {
        await apiClient.unregisterPushToken(
          Platform.isIOS ? 'fcm_ios' : 'android',
        );
      }
    },
    uploadFileStore: DiskPendingUploadFileStore(() async => applicationSupport),
  );
  syncScheduler = SyncScheduler(repository.syncNow);
  final uploadScheduler = UploadScheduler(
    run: ({bool ignoreBackoff = false}) =>
        repository.processPendingUploads(ignoreBackoff: ignoreBackoff),
    nextDue: repository.nextUploadAttemptAt,
    kicks: repository.uploadKicks,
    connectivity: PlatformConnectivityMonitor(),
  );
  return ProductionDependencies(
    repository: repository,
    syncScheduler: syncScheduler,
    uploadScheduler: uploadScheduler,
    store: store,
  );
}

Future<void> runBackgroundSync() async {
  final dependencies = await createProductionDependencies();
  try {
    await dependencies.repository.restoreSession();
    await dependencies.repository.syncNow();
  } finally {
    await dependencies.close();
  }
}
