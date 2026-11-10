package com.mathmistake.shared.db

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import kotlin.test.Test
import kotlin.test.assertEquals

/** v3 → 最新版本升级：保留既有数据，并创建竞赛 catalog 表。 */
class MigrationUpgradeTest {

    private fun exec(driver: SqlDriver, sql: String) {
        driver.execute(null, sql, 0)
    }

    private fun rows(driver: SqlDriver, sql: String, cols: Int): List<List<String?>> =
        driver.executeQuery(
            null, sql,
            { c ->
                val out = mutableListOf<List<String?>>()
                while (c.next().value) out += (0 until cols).map { c.getString(it) }
                QueryResult.Value(out)
            },
            0,
        ).value

    @Test
    fun v3MutationsKeepDataAndGainEmptyErrorCode() {
        val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
        exec(
            driver,
            """CREATE TABLE mutations (
                mutation_id TEXT NOT NULL PRIMARY KEY,
                scope TEXT NOT NULL,
                entity_type TEXT NOT NULL,
                entity_id TEXT NOT NULL,
                op TEXT NOT NULL,
                base_seq INTEGER NOT NULL DEFAULT 0,
                client_updated_at TEXT NOT NULL DEFAULT '',
                payload TEXT,
                status TEXT NOT NULL DEFAULT 'PENDING'
            )""",
        )
        exec(driver, "CREATE INDEX idx_mutations_scope_status ON mutations(scope, status)")
        exec(driver, "INSERT INTO mutations(mutation_id,scope,entity_type,entity_id,op,base_seq,payload,status) VALUES('m1','mistake','mistake','e1','create',3,'{\"a\":1}','PENDING')")
        exec(driver, "INSERT INTO mutations(mutation_id,scope,entity_type,entity_id,op,status) VALUES('m2','tag','tag','t1','update','DEAD')")

        SyncDatabase.Schema.migrate(driver, 3, SyncDatabase.Schema.version)

        assertEquals(5L, SyncDatabase.Schema.version)
        val r = rows(driver, "SELECT mutation_id, status, base_seq, payload, error_code FROM mutations ORDER BY mutation_id", 5)
        assertEquals(listOf("m1", "PENDING", "3", "{\"a\":1}", ""), r[0])
        assertEquals(listOf("m2", "DEAD", "0", null, ""), r[1])

        // 升级后可写入并读回错误码
        exec(driver, "UPDATE mutations SET error_code='TAG_NAME_DUPLICATE' WHERE mutation_id='m2'")
        assertEquals("TAG_NAME_DUPLICATE", rows(driver, "SELECT error_code FROM mutations WHERE mutation_id='m2'", 1)[0][0])
        val competitionTables = rows(driver, "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'competition_%' ORDER BY name", 1)
        assertEquals(listOf("competition_edges", "competition_nodes", "competition_tracks"), competitionTables.map { it[0] })
    }
}
