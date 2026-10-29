package com.mathmistake.shared.export

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color as AColor
import android.graphics.pdf.PdfRenderer
import android.os.Bundle
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.PrintManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream

/** FileProvider authority = applicationId + 此后缀（androidApp 清单声明）。 */
const val PDF_SHARE_AUTHORITY_SUFFIX = ".pdfshare"

private fun Context.findActivity(): Activity? {
    var c: Context? = this
    while (c is ContextWrapper) {
        if (c is Activity) return c
        c = c.baseContext
    }
    return null
}

private fun safeFileName(title: String): String =
    title.replace(Regex("[^\\w\\u4e00-\\u9fa5.-]"), "_").ifBlank { "export" }.take(60) + ".pdf"

@Composable
actual fun PdfPreviewDialog(title: String, bytes: ByteArray, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val fileName = remember(title) { safeFileName(title) }
    // null = 加载中；Result.failure = 无法渲染
    val rendererResult by produceState<Result<PdfRenderer>?>(null, bytes) {
        val opened = withContext(Dispatchers.IO) {
            runCatching {
                val f = File(context.cacheDir, "exports").apply { mkdirs() }.resolve(fileName).also { it.writeBytes(bytes) }
                PdfRenderer(ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY))
            }
        }
        value = opened
        awaitDispose { opened.getOrNull()?.let { runCatching { it.close() } } }
    }

    val saveLauncher = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/pdf")) { uri ->
        if (uri != null) runCatching {
            context.contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
        }
    }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().padding(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    TextButton(onClick = {
                        runCatching {
                            val f = File(context.cacheDir, "exports/$fileName")
                            val uri = FileProvider.getUriForFile(context, context.packageName + PDF_SHARE_AUTHORITY_SUFFIX, f)
                            val send = Intent(Intent.ACTION_SEND).apply {
                                type = "application/pdf"
                                putExtra(Intent.EXTRA_STREAM, uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            context.startActivity(Intent.createChooser(send, "分享 PDF").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        }
                    }) { Text("分享") }
                    TextButton(onClick = { saveLauncher.launch(fileName) }) { Text("保存") }
                    TextButton(onClick = {
                        val activity = context.findActivity() ?: return@TextButton
                        val pm = activity.getSystemService(Context.PRINT_SERVICE) as PrintManager
                        pm.print(fileName, BytesPrintAdapter(fileName, bytes), null)
                    }) { Text("打印") }
                    TextButton(onClick = onDismiss) { Text("关闭") }
                }
                val result = rendererResult
                when {
                    result == null -> CircularProgressIndicator()
                    result.isFailure -> Text("PDF 无法渲染，请使用分享/保存后用其他应用打开", color = MaterialTheme.colorScheme.error)
                    else -> ZoomablePages(result.getOrThrow())
                }
            }
        }
    }
}

@Composable
private fun ZoomablePages(renderer: PdfRenderer) {
    val mutex = remember(renderer) { Mutex() } // PdfRenderer 同一时刻只允许打开一页
    var scale by remember { mutableFloatStateOf(1f) }
    var tx by remember { mutableFloatStateOf(0f) }
    var ty by remember { mutableFloatStateOf(0f) }
    val currentScale by rememberUpdatedState(scale)
    Box(
        Modifier
            .fillMaxSize()
            .clipToBounds()
            .semantics { contentDescription = "PDF 预览，共 ${renderer.pageCount} 页，双指缩放" }
            .pointerInput(Unit) {
                // 仅在多指或已放大时消费手势，未放大的单指滑动留给列表滚动
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false)
                    do {
                        val event = awaitPointerEvent()
                        if (event.changes.size >= 2 || currentScale > 1f) {
                            val zoom = event.calculateZoom()
                            val pan = event.calculatePan()
                            scale = (scale * zoom).coerceIn(1f, 5f)
                            if (scale <= 1f) { tx = 0f; ty = 0f } else { tx += pan.x; ty += pan.y }
                            event.changes.forEach { if (it.pressed) it.consume() }
                        }
                    } while (event.changes.any { it.pressed })
                }
            },
    ) {
        LazyColumn(
            Modifier.fillMaxSize().graphicsLayer(scaleX = scale, scaleY = scale, translationX = tx, translationY = ty),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            items((0 until renderer.pageCount).toList(), key = { it }) { index ->
                PdfPageImage(renderer, mutex, index)
            }
        }
    }
}

@Composable
private fun PdfPageImage(renderer: PdfRenderer, mutex: Mutex, index: Int) {
    val targetWidth = 1400 // 像素；位图缩放放大，兼顾清晰度与内存
    val bitmap by produceState<Bitmap?>(null, renderer, index) {
        value = withContext(Dispatchers.IO) {
            mutex.withLock {
                runCatching {
                    renderer.openPage(index).use { page ->
                        val h = (targetWidth.toFloat() * page.height / page.width).toInt().coerceAtLeast(1)
                        Bitmap.createBitmap(targetWidth, h, Bitmap.Config.ARGB_8888).also {
                            it.eraseColor(AColor.WHITE)
                            page.render(it, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        }
                    }
                }.getOrNull()
            }
        }
    }
    val bmp = bitmap
    if (bmp == null) {
        Box(Modifier.fillMaxWidth().height(240.dp)) { CircularProgressIndicator(Modifier.padding(16.dp)) }
    } else {
        Image(
            bitmap = bmp.asImageBitmap(),
            contentDescription = "第 ${index + 1} 页",
            contentScale = ContentScale.FillWidth,
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

/** 将已有 PDF 字节直接写给系统打印服务。 */
private class BytesPrintAdapter(private val name: String, private val bytes: ByteArray) : PrintDocumentAdapter() {
    override fun onLayout(
        oldAttributes: PrintAttributes?,
        newAttributes: PrintAttributes?,
        cancellationSignal: CancellationSignal?,
        callback: LayoutResultCallback,
        extras: Bundle?,
    ) {
        if (cancellationSignal?.isCanceled == true) {
            callback.onLayoutCancelled()
            return
        }
        callback.onLayoutFinished(
            PrintDocumentInfo.Builder(name)
                .setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT)
                .setPageCount(PrintDocumentInfo.PAGE_COUNT_UNKNOWN)
                .build(),
            true,
        )
    }

    override fun onWrite(
        pages: Array<out PageRange>?,
        destination: ParcelFileDescriptor,
        cancellationSignal: CancellationSignal?,
        callback: WriteResultCallback,
    ) {
        try {
            FileOutputStream(destination.fileDescriptor).use { it.write(bytes) }
            callback.onWriteFinished(arrayOf(PageRange.ALL_PAGES))
        } catch (e: Exception) {
            callback.onWriteFailed(e.message)
        }
    }
}
