package com.exercitare.shared.textbook

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import java.io.File
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.util.Base64
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.apache.pdfbox.pdmodel.PDDocument
import org.apache.pdfbox.rendering.PDFRenderer
import org.apache.pdfbox.text.PDFTextStripper

private val jvmTextbookMutex = Mutex()

private fun jvmTextbookRoot(scope: String): File {
    val encoded = Base64.getUrlEncoder().withoutPadding().encodeToString(scope.toByteArray())
    return File(System.getProperty("user.home"), ".exercitare/textbooks/$encoded")
}

actual fun deleteTextbookLibrary(scope: String) {
    jvmTextbookRoot(scope).deleteRecursively()
}

actual fun platformTextbookStorage(scope: String): TextbookStorage = object : TextbookStorage {
    private val root = jvmTextbookRoot(scope)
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

    override suspend fun <T> withLock(action: suspend () -> T): T = jvmTextbookMutex.withLock {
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

    override suspend fun recognizeImage(bytes: ByteArray): String = runCatching {
        val process = ProcessBuilder("tesseract", "stdin", "stdout", "-l", "chi_sim+eng").start()
        process.outputStream.use { it.write(bytes) }
        val output = CompletableFuture.supplyAsync { process.inputStream.readBytes().decodeToString() }
        val error = CompletableFuture.supplyAsync { process.errorStream.readBytes().decodeToString() }
        if (!process.waitFor(60, TimeUnit.SECONDS)) {
            process.destroyForcibly()
            throw TimeoutException("图片 OCR 超过 60 秒")
        }
        if (process.exitValue() == 0) output.get() else error.get()
    }.getOrDefault("")
}

actual fun textbookPdfPageCount(path: String): Int = PDDocument.load(File(path)).use { it.numberOfPages }

actual fun renderTextbookPdfPage(path: String, pageNumber: Int): ImageBitmap? =
    PDDocument.load(File(path)).use { document ->
        PDFRenderer(document).renderImageWithDPI(pageNumber, 144f).toComposeImageBitmap()
    }
