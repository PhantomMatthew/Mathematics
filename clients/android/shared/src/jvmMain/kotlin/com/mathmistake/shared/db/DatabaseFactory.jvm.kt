package com.mathmistake.shared.db

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import java.io.File

/**
 * desktop（jvm）驱动：sqlite-jdbc，库文件落在用户目录 ~/.mathmistakes/。
 * ":memory:" 供 jvmTest 使用。schema 版本迁移走 .sqm：
 * 新库 CREATE 到最新版本；既有库按 PRAGMA user_version 差额 migrate
 * （sqlite-jdbc 不像 AndroidSqliteDriver 自带 onUpgrade 回调，需显式执行）。
 */
actual fun createSyncDriver(dbName: String): SqlDriver {
    if (dbName == ":memory:" || dbName == JdbcSqliteDriver.IN_MEMORY) {
        return JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { SyncDatabase.Schema.create(it) }
    }
    val dir = File(System.getProperty("user.home"), ".mathmistakes").apply { mkdirs() }
    val file = File(dir, dbName)
    val isNew = !file.isFile || file.length() == 0L
    val driver = JdbcSqliteDriver("jdbc:sqlite:${file.absolutePath}")
    if (isNew) {
        SyncDatabase.Schema.create(driver)
    } else {
        val current = userVersion(driver)
        if (current < SyncDatabase.Schema.version) {
            SyncDatabase.Schema.migrate(driver, current, SyncDatabase.Schema.version)
        }
    }
    return driver
}

/** 读 PRAGMA user_version（SQLDelight Schema.create/migrate 维护），用于判定既有库是否需要迁移。 */
private fun userVersion(driver: SqlDriver): Long =
    driver.executeQuery(
        identifier = null,
        sql = "PRAGMA user_version",
        mapper = { cursor -> QueryResult.Value(if (cursor.next().value) cursor.getLong(0) ?: 0L else 0L) },
        parameters = 0,
    ).value
