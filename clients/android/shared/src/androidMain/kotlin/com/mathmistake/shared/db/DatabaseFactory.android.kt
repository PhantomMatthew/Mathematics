package com.mathmistake.shared.db

import android.content.Context
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.android.AndroidSqliteDriver

/**
 * Android 平台上下文持有者：androidApp 的 Application.onCreate 注入。
 * :shared 的 android-KMP 库插件不提供自动 Context 入口，故显式传递。
 */
object AndroidPlatform {
    @Volatile
    var appContext: Context? = null

    fun requireContext(): Context = requireNotNull(appContext) {
        "AndroidPlatform.appContext 未初始化：请在 Application.onCreate 赋值"
    }
}

actual fun createSyncDriver(dbName: String): SqlDriver =
    AndroidSqliteDriver(SyncDatabase.Schema, AndroidPlatform.requireContext(), dbName)
