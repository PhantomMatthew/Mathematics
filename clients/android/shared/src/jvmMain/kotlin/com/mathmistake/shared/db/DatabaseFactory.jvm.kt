package com.mathmistake.shared.db

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import java.io.File

/**
 * desktop（jvm）驱动：sqlite-jdbc，库文件落在用户目录 ~/.mathmistakes/。
 * ":memory:" 供 jvmTest 使用。schema 版本迁移走 .sqm：
 * 新库 CREATE 到最新版本；既有库按 PRAGMA user_version 差额 migrate。
 * sqlite-jdbc 不像 AndroidSqliteDriver 自带 onUpgrade 回调，Schema.create/migrate
 * 也不写 user_version，版本号须在此显式维护。
 */
actual fun createSyncDriver(dbName: String): SqlDriver {
    if (dbName == ":memory:" || dbName == JdbcSqliteDriver.IN_MEMORY) {
        return JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { SyncDatabase.Schema.create(it) }
    }
    val dir = File(System.getProperty("user.home"), ".mathmistakes").apply { mkdirs() }
    return openSyncDriver(File(dir, dbName))
}

internal fun openSyncDriver(file: File): SqlDriver {
    val isNew = !file.isFile || file.length() == 0L
    val driver = JdbcSqliteDriver("jdbc:sqlite:${file.absolutePath}")
    val latest = SyncDatabase.Schema.version
    if (isNew) {
        SyncDatabase.Schema.create(driver)
    } else {
        // 旧版本从未写入 user_version：0 表示未盖章的既有库，按实际结构推断其版本。
        val current = userVersion(driver).takeIf { it > 0 } ?: unstampedVersion(driver)
        if (current < latest) {
            SyncDatabase.Schema.migrate(driver, current, latest)
        }
    }
    driver.execute(null, "PRAGMA user_version = $latest", 0)
    return driver
}

/** 未盖章的库只可能由 v1–v5 创建；之后创建或迁移的库都带 user_version。 */
private fun unstampedVersion(driver: SqlDriver): Long = when {
    exists(driver, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='competition_tracks'") -> 5
    exists(driver, "SELECT 1 FROM pragma_table_info('mutations') WHERE name='error_code'") -> 4
    exists(driver, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='curricula'") -> 3
    exists(driver, "SELECT 1 FROM pragma_table_info('review_plans') WHERE name='next_review_at_epoch'") -> 2
    else -> 1
}

private fun exists(driver: SqlDriver, sql: String): Boolean =
    driver.executeQuery(null, sql, { cursor -> QueryResult.Value(cursor.next().value) }, 0).value

/** 读 PRAGMA user_version，用于判定既有库是否需要迁移。 */
private fun userVersion(driver: SqlDriver): Long =
    driver.executeQuery(
        identifier = null,
        sql = "PRAGMA user_version",
        mapper = { cursor -> QueryResult.Value(if (cursor.next().value) cursor.getLong(0) ?: 0L else 0L) },
        parameters = 0,
    ).value
