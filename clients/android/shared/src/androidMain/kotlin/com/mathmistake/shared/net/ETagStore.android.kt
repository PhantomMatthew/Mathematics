package com.mathmistake.shared.net

import android.content.Context
import com.mathmistake.shared.db.AndroidPlatform

/** android：catalog ETag 存 SharedPreferences（模式同 SharedPreferencesTokenStore）。 */
class SharedPreferencesETagStore(context: Context) : ETagStore {
    private val prefs = context.getSharedPreferences("catalog", Context.MODE_PRIVATE)

    override suspend fun loadCatalogEtag(): String? = prefs.getString(KEY, null)

    override suspend fun saveCatalogEtag(etag: String) {
        prefs.edit().putString(KEY, etag).apply()
    }

    override suspend fun clearCatalogEtag() {
        prefs.edit().remove(KEY).apply()
    }

    private companion object {
        const val KEY = "catalog_etag"
    }
}

actual fun createPlatformETagStore(): ETagStore =
    SharedPreferencesETagStore(AndroidPlatform.requireContext())
