package com.exercitare.shared.textbook

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import com.exercitare.shared.db.AndroidPlatform
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import java.io.File
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.util.Base64
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

private val androidTextbookMutex = Mutex()

private fun androidTextbookRoot(scope: String): File {
    val encoded = Base64.getUrlEncoder().withoutPadding().encodeToString(scope.toByteArray())
    return File(AndroidPlatform.requireContext().filesDir, "textbooks/$encoded")
}

actual fun deleteTextbookLibrary(scope: String) {
    androidTextbookRoot(scope).deleteRecursively()
}

actual fun platformTextbookStorage(scope: String): TextbookStorage = object : TextbookStorage {
    private val root = androidTextbookRoot(scope)
    private val manifest get() = File(root, "library.json")
    private val backup get() = File(root, "library.backup.json")

    override fun readManifest(): String? {
        if (!manifest.isFile && backup.isFile) backup.copyTo(manifest, overwrite = true)
        return manifest.takeIf { it.isFile }?.readText()
    }

    override fun writeManifest(value: String) {
        check(root.isDirectory || root.mkdirs()) { "Cannot create textbook directory" }
        val next = File(root, "library.json.next")
        next.writeText(value)
        if (manifest.isFile) manifest.copyTo(backup, overwrite = true)
        Files.move(next.toPath(), manifest.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        backup.delete()
    }

    override fun writeFile(name: String, bytes: ByteArray) {
        check(root.isDirectory || root.mkdirs()) { "Cannot create textbook directory" }
        File(root, name).writeBytes(bytes)
    }

    override fun readFile(item: TextbookItem): ByteArray = File(root, item.storedName).readBytes()

    override fun deleteFile(item: TextbookItem) {
        val file = File(root, item.storedName)
        check(!file.exists() || file.delete()) { "教材原文件删除失败" }
    }

    override fun pathFor(item: TextbookItem): String = File(root, item.storedName).absolutePath

    override suspend fun <T> withLock(action: suspend () -> T): T = androidTextbookMutex.withLock {
        check(root.isDirectory || root.mkdirs()) { "Cannot create textbook directory" }
        FileChannel.open(File(root, ".library.lock").toPath(), StandardOpenOption.CREATE, StandardOpenOption.WRITE).use { channel ->
            channel.lock().use { action() }
        }
    }
}

actual fun platformTextbookProcessor(): TextbookContentProcessor = object : TextbookContentProcessor {
    override suspend fun pdfPageCount(path: String): Int = textbookPdfPageCount(path)

    override suspend fun extractPdf(path: String): String =
        PDDocument.load(File(path)).use { PDFTextStripper().getText(it) }

    override suspend fun recognizeImage(bytes: ByteArray): String = suspendCancellableCoroutine { continuation ->
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        if (bitmap == null) {
            continuation.resume("")
            return@suspendCancellableCoroutine
        }
        val recognizer = TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
        continuation.invokeOnCancellation { recognizer.close() }
        recognizer.process(InputImage.fromBitmap(bitmap, 0))
            .addOnSuccessListener {
                recognizer.close()
                if (continuation.isActive) continuation.resume(it.text)
            }
            .addOnFailureListener { error ->
                recognizer.close()
                if (continuation.isActive) continuation.resumeWithException(error)
            }
    }
}

actual fun textbookPdfPageCount(path: String): Int {
    val descriptor = ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
    return PdfRenderer(descriptor).use { it.pageCount }
}

actual fun renderTextbookPdfPage(path: String, pageNumber: Int): ImageBitmap? = runCatching {
    val descriptor = ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
    PdfRenderer(descriptor).use { renderer ->
        renderer.openPage(pageNumber).use { page ->
            val width = 1400
            val bitmap = Bitmap.createBitmap(width, width * page.height / page.width, Bitmap.Config.ARGB_8888)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            bitmap.asImageBitmap()
        }
    }
}.getOrNull()
