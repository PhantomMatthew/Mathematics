package com.mathmistake.shared.auth

import com.mathmistake.shared.model.TokenPair
import kotlinx.serialization.json.Json

/**
 * 字符串键值存储抽象：Android 侧由（Encrypted）SharedPreferences 适配。
 * 加解密在适配层之下完成，本层不含平台 API，序列化与迁移逻辑可在 jvmTest 直接单测。
 */
interface StringKeyValueStore {
    fun get(key: String): String?
    fun put(key: String, value: String)
    fun remove(key: String)
}

/**
 * KV 版 TokenStore：TokenPair JSON 序列化后存 primary（Android 为 EncryptedSharedPreferences，
 * refresh/access 均落加密存储）。
 * legacy（旧版明文 SharedPreferences）非空时做一次迁移：读出 → 写 primary → 删旧值，
 * 仅首个 load/save 触发一次；primary 已有值时只删旧值不覆盖。
 */
class KVTokenStore(
    private val primary: StringKeyValueStore,
    private val legacy: StringKeyValueStore? = null,
    private val key: String = KEY,
) : TokenStore {
    private val json = Json { ignoreUnknownKeys = true }
    private var migrated = false

    override suspend fun load(): TokenPair? {
        migrateLegacyOnce()
        return primary.get(key)?.let { runCatching { json.decodeFromString<TokenPair>(it) }.getOrNull() }
    }

    override suspend fun save(tokens: TokenPair) {
        migrateLegacyOnce()
        primary.put(key, json.encodeToString(TokenPair.serializer(), tokens))
    }

    override suspend fun clear() {
        migrated = true
        primary.remove(key)
        legacy?.remove(key)
    }

    private fun migrateLegacyOnce() {
        if (migrated) return
        migrated = true
        val from = legacy ?: return
        val value = from.get(key) ?: return
        if (primary.get(key) == null) primary.put(key, value)
        from.remove(key)
    }

    companion object {
        /** 与旧版明文存储相同的键，保证迁移可命中。 */
        const val KEY = "token_pair"
    }
}
