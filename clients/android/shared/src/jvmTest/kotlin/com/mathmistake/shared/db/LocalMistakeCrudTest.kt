package com.mathmistake.shared.db

import com.mathmistake.shared.model.MistakeContent
import com.mathmistake.shared.model.SyncOps
import com.mathmistake.shared.model.SyncScopes
import kotlinx.coroutines.test.runTest
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

class LocalMistakeCrudTest {
    private lateinit var driver: app.cash.sqldelight.db.SqlDriver
    private lateinit var store: SqlDelightLocalStore

    @BeforeTest
    fun setUp() {
        driver = createSyncDriver(":memory:")
        store = SqlDelightLocalStore(SyncDatabase(driver), nowEpochSec = { 1_800_000_000L })
    }

    @AfterTest
    fun tearDown() {
        driver.close()
    }

    @Test
    fun manualCreatePersistsFullContentAndIsIdempotent() = runTest {
        val content = MistakeContent(stemText = "计算 1+1", stemLatex = "1+1=2", answer = "2", analysis = "加法")
        val first = store.createLocalMistake(
            subjectId = 1,
            difficulty = 2,
            objectKey = "",
            id = "m1",
            content = content,
            source = "manual",
            kpIds = listOf(11),
            tagIds = listOf("t1"),
        )
        val second = store.createLocalMistake(
            subjectId = 1,
            difficulty = 2,
            objectKey = "",
            id = "m1",
            content = content,
            source = "manual",
        )

        assertEquals(first, second)
        assertEquals("1+1=2", first.content.stemLatex)
        assertEquals(listOf(11L), first.kpIds)
        assertEquals(listOf("t1"), first.tagIds)
        val pending = store.pendingMutations(SyncScopes.USER_DATA, 10)
        assertEquals(1, pending.size)
        assertEquals(SyncOps.CREATE, pending.single().op)
        val payload = pending.single().payload.toString()
        assertTrue("manual" in payload)
        assertTrue("stem_latex" in payload)
    }

    @Test
    fun deleteRemovesLocalReadAndEnqueuesBaseSeq() = runTest {
        store.createLocalMistake(subjectId = 1, difficulty = 2, objectKey = "", id = "m1", content = MistakeContent(stemText = "题"))
        val before = store.pendingMutations(SyncScopes.USER_DATA, 10).single()
        store.markSynced(SyncScopes.USER_DATA, before.mutationId, "m1", 42)

        store.deleteLocalMistake("m1")

        assertTrue(store.fetchMistakes().isEmpty())
        assertNull(store.getEntity(SyncScopes.USER_DATA, "m1"))
        val deletion = store.pendingMutations(SyncScopes.USER_DATA, 10).single()
        assertEquals(SyncOps.DELETE, deletion.op)
        assertEquals(42, deletion.baseSeq)
        assertNull(deletion.payload)
        assertFailsWith<IllegalStateException> { store.deleteLocalMistake("m1") }
    }
}
