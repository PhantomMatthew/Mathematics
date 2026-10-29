package com.mathmistake.shared.export

import com.mathmistake.shared.model.ExportJob
import com.mathmistake.shared.model.ExportStatus
import com.mathmistake.shared.net.ApiHttpException
import com.mathmistake.shared.time.UtcTime
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

/** 预签名下载地址返回的非 2xx（403/410 = 链接过期）。 */
class PdfDownloadException(val status: Int) : Exception("PDF download failed: HTTP $status")

enum class PdfPreviewError {
    NOT_READY, // 任务尚未 DONE
    NO_DOWNLOAD_URL,
    LOCAL_PATH_ONLY, // local dev 模式：服务端本地路径，客户端无法下载
    NETWORK,
    NOT_FOUND,
    SERVER,
    INVALID_PDF,
    UNAUTHORIZED,
    UNKNOWN,
}

sealed interface PdfPreviewState {
    data object Idle : PdfPreviewState
    data class Downloading(val job: ExportJob, val refreshedUrl: Boolean = false) : PdfPreviewState
    data class Ready(val job: ExportJob, val bytes: ByteArray) : PdfPreviewState
    /** 链接过期且刷新后仍过期：提示用户重新获取。 */
    data class Expired(val job: ExportJob) : PdfPreviewState
    data class Failed(val job: ExportJob, val error: PdfPreviewError) : PdfPreviewState
}

private fun statusToError(status: Int): PdfPreviewError = when (status) {
    401 -> PdfPreviewError.UNAUTHORIZED
    404 -> PdfPreviewError.NOT_FOUND
    in 500..599 -> PdfPreviewError.SERVER
    else -> PdfPreviewError.UNKNOWN
}

/** 异常 → 用户可理解的错误类别（纯函数，便于单测）。 */
fun mapPdfError(t: Throwable): PdfPreviewError = when (t) {
    is PdfDownloadException -> statusToError(t.status)
    is ApiHttpException -> statusToError(t.status)
    else -> PdfPreviewError.NETWORK // ktor/IO 异常均归为网络
}

fun pdfErrorMessage(e: PdfPreviewError): String = when (e) {
    PdfPreviewError.NOT_READY -> "导出尚未完成，请稍后再试"
    PdfPreviewError.NO_DOWNLOAD_URL -> "下载地址缺失，请重新导出"
    PdfPreviewError.LOCAL_PATH_ONLY -> "文件位于服务端本地路径，无法在应用内预览"
    PdfPreviewError.NETWORK -> "网络异常，请检查网络后重试"
    PdfPreviewError.NOT_FOUND -> "文件已不存在，请重新导出"
    PdfPreviewError.SERVER -> "服务暂时不可用，请稍后重试"
    PdfPreviewError.INVALID_PDF -> "文件不是有效的 PDF"
    PdfPreviewError.UNAUTHORIZED -> "登录已失效，请重新登录"
    PdfPreviewError.UNKNOWN -> "下载失败，请重试"
}

/**
 * 预签名 URL（S3 SigV4：X-Amz-Date + X-Amz-Expires）是否已过期；无法解析视为未过期（交给服务端判定）。
 * [skewSec] 提前量：临近过期即视为过期，避免下载中途失效。
 */
fun isPresignedUrlExpired(url: String, nowEpochSec: Long, skewSec: Long = 30): Boolean {
    val query = url.substringAfter('?', "")
    if (query.isEmpty()) return false
    val params = query.split('&').mapNotNull { kv ->
        val i = kv.indexOf('=')
        if (i <= 0) null else kv.substring(0, i) to kv.substring(i + 1)
    }.toMap()
    val date = params["X-Amz-Date"] ?: return false
    val expires = params["X-Amz-Expires"]?.toLongOrNull() ?: return false
    if (date.length != 16 || date[8] != 'T' || !date.endsWith("Z")) return false
    val iso = "${date.substring(0, 4)}-${date.substring(4, 6)}-${date.substring(6, 8)}" +
        "T${date.substring(9, 11)}:${date.substring(11, 13)}:${date.substring(13, 15)}Z"
    val signedAt = runCatching { UtcTime.parseIsoToEpochSec(iso) }.getOrNull() ?: return false
    return nowEpochSec + skewSec >= signedAt + expires
}

private fun isHttp(url: String) = url.startsWith("http://") || url.startsWith("https://")

private fun isPdf(bytes: ByteArray): Boolean =
    bytes.size >= 5 && bytes.copyOfRange(0, 5).decodeToString() == "%PDF-"

/**
 * 下载 + 过期处理：
 * 链接已过期（客户端按 X-Amz-Expires 判断，或服务端 403/410）→ 重新 GET /exports/{id} 取新链接再试一次；
 * 刷新后仍过期 → Expired。
 */
class ExportPdfLoader(
    private val fetchJob: suspend (String) -> ExportJob,
    private val download: suspend (String) -> ByteArray,
    private val nowEpochSec: () -> Long,
) {
    suspend fun load(job: ExportJob, onRefreshing: () -> Unit = {}): PdfPreviewState {
        var current = job
        var refreshed = false
        while (true) {
            precheck(current)?.let { return PdfPreviewState.Failed(current, it) }
            val url = current.downloadUrl!!
            var expired = isPresignedUrlExpired(url, nowEpochSec())
            if (!expired) {
                try {
                    val bytes = download(url)
                    return if (isPdf(bytes)) PdfPreviewState.Ready(current, bytes)
                    else PdfPreviewState.Failed(current, PdfPreviewError.INVALID_PDF)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: PdfDownloadException) {
                    if (e.status != 403 && e.status != 410) return PdfPreviewState.Failed(current, mapPdfError(e))
                    expired = true
                } catch (e: Exception) {
                    return PdfPreviewState.Failed(current, mapPdfError(e))
                }
            }
            if (refreshed) return PdfPreviewState.Expired(current)
            refreshed = true
            onRefreshing()
            current = try {
                fetchJob(job.id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                return PdfPreviewState.Failed(job, mapPdfError(e))
            }
        }
    }

    private fun precheck(job: ExportJob): PdfPreviewError? {
        val url = job.downloadUrl
        return when {
            job.status != ExportStatus.DONE -> PdfPreviewError.NOT_READY
            url.isNullOrBlank() -> PdfPreviewError.NO_DOWNLOAD_URL
            !isHttp(url) -> PdfPreviewError.LOCAL_PATH_ONLY
            else -> null
        }
    }
}

/** 预览状态机：Idle → Downloading → Ready/Expired/Failed；close/重复 open 会取消在途下载。 */
class PdfPreviewController(private val scope: CoroutineScope, private val loader: ExportPdfLoader) {
    private val _state = MutableStateFlow<PdfPreviewState>(PdfPreviewState.Idle)
    val state: StateFlow<PdfPreviewState> = _state
    private var job: Job? = null

    fun open(export: ExportJob) {
        job?.cancel()
        _state.value = PdfPreviewState.Downloading(export)
        job = scope.launch {
            _state.value = loader.load(export) {
                _state.value = PdfPreviewState.Downloading(export, refreshedUrl = true)
            }
        }
    }

    fun close() {
        job?.cancel()
        job = null
        _state.value = PdfPreviewState.Idle
    }
}
