package com.mathmistake.shared.auth

import com.mathmistake.shared.model.TokenPair
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

private class InMemoryKV : StringKeyValueStore {
    val map = mutableMapOf<String, String>()
    override fun get(key: String): String? = map[key]
    override fun put(key: String, value: String) {
        map[key] = value
    }
    override fun remove(key: String) {
        map.remove(key)
    }
}

/**
 * KVTokenStore 单测（纯 JVM 逻辑，不含 Keystore）：
 * 序列化往返 / 空载 / clear / 旧明文存储一次性迁移（Android EncryptedSharedPreferences 迁移的可测部分）。
 */
class KVTokenStoreTest {

    private val tokens = TokenPair(accessToken = "acc", refreshToken = "ref", accessTokenTtlS = 900)

    @Test
    fun saveThenLoadRoundTrips() = runTest {
        val store = KVTokenStore(InMemoryKV())
        store.save(tokens)
        assertEquals(tokens, store.load())
    }

    @Test
    fun loadReturnsNullWhenEmpty() = runTest {
        assertNull(KVTokenStore(InMemoryKV()).load())
    }

    @Test
    fun clearRemovesPrimaryAndLegacy() = runTest {
        val primary = InMemoryKV()
        val legacy = InMemoryKV()
        val store = KVTokenStore(primary, legacy)
        store.save(tokens)
        store.clear()
        assertNull(primary.get(KVTokenStore.KEY))
        assertNull(legacy.get(KVTokenStore.KEY))
        assertNull(store.load())
    }

    @Test
    fun migratesLegacyPlaintextOnceOnFirstLoad() = runTest {
        val primary = InMemoryKV()
        val legacy = InMemoryKV()
        // 旧版明文 SharedPreferences 里的存量值（JSON 原文）
        legacy.put(KVTokenStore.KEY, """{"access_token":"old-acc","refresh_token":"old-ref"}""")
        val store = KVTokenStore(primary, legacy)

        val loaded = store.load()

        assertEquals("old-acc", loaded?.accessToken)
        assertEquals("old-ref", loaded?.refreshToken)
        assertNull(legacy.get(KVTokenStore.KEY), "迁移后旧明文值必须删除")
        val migrated = primary.get(KVTokenStore.KEY)
        assertEquals(true, migrated?.contains("old-acc"), "迁移后值写入加密存储")
    }

    @Test
    fun migrationDoesNotOverwriteExistingPrimaryValue() = runTest {
        val primary = InMemoryKV()
        val legacy = InMemoryKV()
        // 迁移触发前两侧均有值（如降级后又升级的边缘场景）：只删旧值，不覆盖新值
        primary.put(KVTokenStore.KEY, """{"access_token":"new-acc","refresh_token":"new-ref"}""")
        legacy.put(KVTokenStore.KEY, """{"access_token":"old-acc","refresh_token":"old-ref"}""")
        val store = KVTokenStore(primary, legacy)

        val loaded = store.load()

        assertEquals("new-acc", loaded?.accessToken, "primary 已有值时不被旧值覆盖")
        assertNull(legacy.get(KVTokenStore.KEY), "旧值仍须删除")
    }

    @Test
    fun migrationRunsOnlyOnce() = runTest {
        val primary = InMemoryKV()
        val legacy = InMemoryKV()
        val store = KVTokenStore(primary, legacy)
        store.load() // 首次触发迁移（legacy 为空，无事发生）
        legacy.put(KVTokenStore.KEY, """{"access_token":"old-acc","refresh_token":"old-ref"}""")

        assertNull(store.load(), "迁移只跑一次，之后 legacy 再出现的值不迁移")
        assertEquals(
            """{"access_token":"old-acc","refresh_token":"old-ref"}""",
            legacy.get(KVTokenStore.KEY),
            "不再迁移即不再触碰 legacy",
        )
    }
}
