package com.mathmistake.android

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.mathmistake.shared.auth.createPlatformTokenStore
import com.mathmistake.shared.db.SqlDelightLocalStore
import com.mathmistake.shared.db.createSyncDatabase
import com.mathmistake.shared.net.ApiClient
import com.mathmistake.shared.net.createPlatformETagStore
import com.mathmistake.shared.repository.AppRepository
import com.mathmistake.shared.sync.SyncEngine
import com.mathmistake.shared.sync.SyncScheduler
import com.mathmistake.shared.ui.AppState
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/** androidApp 依赖图：SQLDelight 本地库（SSOT）+ ApiClient（token/ETag 持久化、401 刷新）+ SyncEngine + 调度器 + Repository。 */
class AppGraph(context: Context) {
    private val appContext = context.applicationContext

    val store = SqlDelightLocalStore(createSyncDatabase())
    val tokenStore = createPlatformTokenStore()
    val deviceID = deviceId()
    val api = ApiClient(deviceId = deviceID, tokenStore = tokenStore, etagStore = createPlatformETagStore())
    val syncEngine = SyncEngine(api, store)
    private val pushScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    // SQLite 阻塞读写走 IO 调度器；同步失败接日志（WorkManager 兜底重试，此处只留痕迹）
    val scheduler = SyncScheduler(
        syncEngine,
        CoroutineScope(SupervisorJob() + Dispatchers.IO),
        onError = { android.util.Log.w("SyncScheduler", "sync failed", it) },
    )
    val repository = AppRepository(
        api, store, scheduler, tokenStore,
        beforeLogout = { api.unregisterPushToken(deviceID, "android") },
    )
    val appState = AppState(repository)

    fun registerPushToken(token: String) {
        pushScope.launch {
            runCatching { api.registerPushToken(deviceID, "android", token) }
                .onFailure { android.util.Log.w("PushToken", "register failed", it) }
        }
    }

    /** X-Device-Id：首次启动生成并持久化（协议 §4.1）。 */
    private fun deviceId(): String {
        val prefs = appContext.getSharedPreferences("device", Context.MODE_PRIVATE)
        return prefs.getString("device_id", null)
            ?: UUID.randomUUID().toString().also {
                prefs.edit().putString("device_id", it).apply()
            }
    }
}

/** WorkManager 后台同步（协议 §9.1 系统后台任务；§12 指数退避）。 */
class SyncWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result = try {
        (applicationContext as MistakeApplication).graph.syncEngine.syncAll()
        Result.success()
    } catch (t: Throwable) {
        if (t is CancellationException) throw t // Worker 停止（约束消失等）不转 retry
        if (runAttemptCount < 5) Result.retry() else Result.failure()
    }
}

object SyncWorkScheduler {
    private const val WORK_NAME = "sync-periodic"

    /** 周期任务（系统最小 15min）：有网约束，失败指数退避（30s 起步，§12）。 */
    fun schedule(context: Context) {
        val request = PeriodicWorkRequestBuilder<SyncWorker>(15, TimeUnit.MINUTES)
            .setConstraints(
                Constraints.Builder()
                    .setRequiredNetworkType(NetworkType.CONNECTED)
                    .build(),
            )
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .build()
        WorkManager.getInstance(context)
            .enqueueUniquePeriodicWork(WORK_NAME, ExistingPeriodicWorkPolicy.KEEP, request)
    }
}
