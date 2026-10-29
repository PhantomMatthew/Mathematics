package com.mathmistake.shared.export

import com.mathmistake.shared.model.ExportJob
import com.mathmistake.shared.model.ExportStatus
import com.mathmistake.shared.net.ApiHttpException
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CompletableDeferred
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

class PdfPreviewTest {
    private val pdf = "%PDF-1.7 body".encodeToByteArray()
    private fun job(url: String?, status: String = ExportStatus.DONE) =
        ExportJob(id = "e1", status = status, downloadUrl = url)

    // 2026-01-01T00:00:00Z = 1767225600；有效期 3600s
    private val signed = "https://s3.example/x.pdf?X-Amz-Date=20260101T000000Z&X-Amz-Expires=3600&X-Amz-Signature=abc"
    private val signedEpoch = 1767225600L

    @Test
    fun presignedExpiryParsing() {
        assertFalse(isPresignedUrlExpired(signed, signedEpoch + 100))
        assertTrue(isPresignedUrlExpired(signed, signedEpoch + 3600))
        assertTrue(isPresignedUrlExpired(signed, signedEpoch + 3590)) // 提前量 30s
        assertFalse(isPresignedUrlExpired("https://h/x.pdf", signedEpoch + 99999))
        assertFalse(isPresignedUrlExpired("https://h/x.pdf?X-Amz-Date=bad&X-Amz-Expires=1", signedEpoch))
    }

    @Test
    fun errorMapping() {
        assertEquals(PdfPreviewError.NOT_FOUND, mapPdfError(PdfDownloadException(404)))
        assertEquals(PdfPreviewError.SERVER, mapPdfError(PdfDownloadException(503)))
        assertEquals(PdfPreviewError.UNAUTHORIZED, mapPdfError(ApiHttpException(401, "X", "m")))
        assertEquals(PdfPreviewError.NETWORK, mapPdfError(RuntimeException("io")))
        assertEquals(PdfPreviewError.UNKNOWN, mapPdfError(PdfDownloadException(418)))
    }

    @Test
    fun precheckFailures() = runTest {
        val loader = ExportPdfLoader({ error("no") }, { error("no") }, { signedEpoch })
        assertEquals(PdfPreviewError.NOT_READY, (loader.load(job(signed, ExportStatus.RENDERING)) as PdfPreviewState.Failed).error)
        assertEquals(PdfPreviewError.NO_DOWNLOAD_URL, (loader.load(job(null)) as PdfPreviewState.Failed).error)
        assertEquals(PdfPreviewError.LOCAL_PATH_ONLY, (loader.load(job("/var/exports/a.pdf")) as PdfPreviewState.Failed).error)
    }

    @Test
    fun successAndInvalidPdf() = runTest {
        val ok = ExportPdfLoader({ error("no") }, { pdf }, { signedEpoch })
        assertIs<PdfPreviewState.Ready>(ok.load(job(signed)))
        val bad = ExportPdfLoader({ error("no") }, { "<html>".encodeToByteArray() }, { signedEpoch })
        assertEquals(PdfPreviewError.INVALID_PDF, (bad.load(job(signed)) as PdfPreviewState.Failed).error)
    }

    @Test
    fun expiredLinkRefreshesOnceThenSucceeds() = runTest {
        val fresh = "https://s3.example/y.pdf?X-Amz-Date=20260101T000000Z&X-Amz-Expires=3600"
        var fetches = 0
        val seen = mutableListOf<String>()
        var refreshing = 0
        // 本地时钟已超过旧链接有效期 → 不尝试下载旧链接，直接刷新
        val loader = ExportPdfLoader(
            fetchJob = { fetches++; job(fresh) },
            download = { seen += it; pdf },
            nowEpochSec = { signedEpoch + 3500 },
        )
        val r = loader.load(job(signed.replace("3600", "60"))) { refreshing++ }
        assertIs<PdfPreviewState.Ready>(r)
        assertEquals(1, fetches)
        assertEquals(1, refreshing)
        assertEquals(listOf(fresh), seen)
    }

    @Test
    fun serverSide403RefreshesThenExpiredIfStillForbidden() = runTest {
        var fetches = 0
        val loader = ExportPdfLoader(
            fetchJob = { fetches++; job("https://s3.example/z.pdf") },
            download = { throw PdfDownloadException(403) },
            nowEpochSec = { signedEpoch },
        )
        val r = loader.load(job("https://s3.example/a.pdf"))
        assertIs<PdfPreviewState.Expired>(r)
        assertEquals(1, fetches)
    }

    @Test
    fun refreshFailureAndNetworkErrorMap() = runTest {
        val l1 = ExportPdfLoader({ throw ApiHttpException(404, "NF", "gone") }, { throw PdfDownloadException(410) }, { 0 })
        assertEquals(PdfPreviewError.NOT_FOUND, (l1.load(job("https://h/a.pdf")) as PdfPreviewState.Failed).error)
        val l2 = ExportPdfLoader({ error("no") }, { throw RuntimeException("offline") }, { 0 })
        assertEquals(PdfPreviewError.NETWORK, (l2.load(job("https://h/a.pdf")) as PdfPreviewState.Failed).error)
    }

    @Test
    fun controllerTransitionsAndClose() = runTest {
        val gate = CompletableDeferred<ByteArray>()
        val loader = ExportPdfLoader({ error("no") }, { gate.await() }, { 0 })
        val controller = PdfPreviewController(CoroutineScope(UnconfinedTestDispatcher(testScheduler)), loader)
        assertEquals(PdfPreviewState.Idle, controller.state.value)
        controller.open(job("https://h/a.pdf"))
        assertIs<PdfPreviewState.Downloading>(controller.state.value)
        gate.complete(pdf)
        assertIs<PdfPreviewState.Ready>(controller.state.value)
        controller.close()
        assertEquals(PdfPreviewState.Idle, controller.state.value)
    }
}
