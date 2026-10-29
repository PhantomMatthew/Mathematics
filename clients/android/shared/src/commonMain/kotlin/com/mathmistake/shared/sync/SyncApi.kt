package com.mathmistake.shared.sync

import com.mathmistake.shared.model.Mutation
import com.mathmistake.shared.model.PullResponse
import com.mathmistake.shared.model.PushResponse

/** 同步传输抽象：生产实现为 net/ApiClient（Ktor），测试用内存 Fake。 */
interface SyncApi {
    /** 协议 §4：单批 ≤ 200 条，逐条裁决。 */
    suspend fun push(scope: String, mutations: List<Mutation>): PushResponse

    /**
     * 协议 §5：cursor 之后的增量变更（含 tombstone），按 sync_seq 升序。
     * @throws com.mathmistake.shared.net.CursorExpiredException 游标过期（410）
     */
    suspend fun pull(scope: String, cursor: Long, limit: Int): PullResponse

    /**
     * catalog 域 410 重建（§8.2）时由 SyncEngine 调用：清掉 ETag 缓存
     * （内存 + 持久层），否则 version=0 的全量重拉带旧 If-None-Match，
     * 服务端 304 不看 version，会把空目录当最新。非 catalog scope 无 ETag，无需调用。
     */
    suspend fun clearCatalogEtag()
}
