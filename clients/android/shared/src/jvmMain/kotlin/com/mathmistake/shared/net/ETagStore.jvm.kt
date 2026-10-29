package com.mathmistake.shared.net

import java.io.File

/** desktop（jvm）：catalog ETag 存用户目录文件（模式同 FileTokenStore）。 */
class FileETagStore(
    private val file: File = File(System.getProperty("user.home"), ".mathmistakes/catalog-etag"),
) : ETagStore {
    override suspend fun loadCatalogEtag(): String? =
        if (!file.isFile) null else file.readText().trim().ifBlank { null }

    override suspend fun saveCatalogEtag(etag: String) {
        file.parentFile?.mkdirs()
        file.writeText(etag)
    }

    override suspend fun clearCatalogEtag() {
        file.delete()
    }
}

actual fun createPlatformETagStore(): ETagStore = FileETagStore()
