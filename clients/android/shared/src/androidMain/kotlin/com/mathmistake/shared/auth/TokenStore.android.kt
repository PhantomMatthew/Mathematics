package com.mathmistake.shared.auth

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import com.mathmistake.shared.db.AndroidPlatform

/** SharedPreferences 适配 StringKeyValueStore（KVTokenStore 的 Android 存储后端）。 */
private class SharedPreferencesKV(private val prefs: SharedPreferences) : StringKeyValueStore {
    override fun get(key: String): String? = prefs.getString(key, null)
    override fun put(key: String, value: String) {
        prefs.edit().putString(key, value).apply()
    }
    override fun remove(key: String) {
        prefs.edit().remove(key).apply()
    }
}

/**
 * android：TokenPair 存 EncryptedSharedPreferences（AES256-SIV 加密键、AES256-GCM 加密值，
 * master key 由 Android Keystore 托管，不落盘明文）。
 * 旧版明文 SharedPreferences("auth") 由 KVTokenStore 一次性迁移（读出 → 加密写入 → 删旧值）。
 * 注：EncryptedSharedPreferences 在 security-crypto 1.1.0 已被官方标弃用（建议迁 DataStore +
 * 自管加密），暂无成熟替代库前继续使用，弃用告警在此显式抑制。
 */
@Suppress("DEPRECATION")
class SharedPreferencesTokenStore(context: Context) : TokenStore by KVTokenStore(
    primary = SharedPreferencesKV(
        EncryptedSharedPreferences.create(
            context,
            "auth_encrypted",
            MasterKey.Builder(context).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build(),
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
        ),
    ),
    legacy = SharedPreferencesKV(context.getSharedPreferences("auth", Context.MODE_PRIVATE)),
)

actual fun createPlatformTokenStore(): TokenStore =
    SharedPreferencesTokenStore(AndroidPlatform.requireContext())
