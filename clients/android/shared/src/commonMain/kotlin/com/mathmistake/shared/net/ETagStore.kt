package com.mathmistake.shared.net

/**
 * catalog 域 ETag 持久化（协议 §5.3：ETag/If-None-Match 缓存）。
 * 进程内缓存重启即丢（重启后首个 catalog pull 只能等 200 全量重建）；
 * 持久化后重启首个请求即可带 If-None-Match，命中 304 零传输。
 *
 * 平台实现：android=SharedPreferences，desktop=用户目录文件（~/.mathmistakes/），
 * 与 TokenStore 的平台落点一致。
 */
interface ETagStore {
    suspend fun loadCatalogEtag(): String?
    suspend fun saveCatalogEtag(etag: String)

    /**
     * 410 重建（§8.2）时清除：cursor 归 0 后若仍带旧 If-None-Match，
     * 服务端 304 判断不看 version，会把空目录当最新（知识目录永久空白）。
     */
    suspend fun clearCatalogEtag()
}

/** 内存实现：ApiClient 默认值，保持既有单测（注入 MockEngine）行为不变。 */
class InMemoryETagStore : ETagStore {
    private var etag: String? = null

    override suspend fun loadCatalogEtag(): String? = etag

    override suspend fun saveCatalogEtag(etag: String) {
        this.etag = etag
    }

    override suspend fun clearCatalogEtag() {
        etag = null
    }
}

/** 各平台默认 ETagStore。 */
expect fun createPlatformETagStore(): ETagStore
