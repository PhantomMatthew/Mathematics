package com.exercitare.shared.textbook

import kotlin.random.Random
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

@Serializable
enum class TextbookKind { PDF, IMAGE, TEXT }

@Serializable
data class TextbookItem(
    val id: String,
    val name: String,
    val storedName: String,
    val kind: TextbookKind,
    val paragraphs: List<String>,
    val createdAt: Long,
)

data class TextbookSourceFile(val name: String, val bytes: ByteArray)
data class TextbookSearchResult(val item: TextbookItem, val paragraph: String, val index: Int)

interface TextbookStorage {
    fun readManifest(): String?
    fun writeManifest(value: String)
    fun writeFile(name: String, bytes: ByteArray)
    fun readFile(item: TextbookItem): ByteArray
    fun deleteFile(item: TextbookItem)
    fun pathFor(item: TextbookItem): String
    suspend fun <T> withLock(action: suspend () -> T): T
}

interface TextbookContentProcessor {
    suspend fun pdfPageCount(path: String): Int
    suspend fun extractPdf(path: String): String
    suspend fun recognizeImage(bytes: ByteArray): String
}

expect fun platformTextbookStorage(scope: String): TextbookStorage
expect fun platformTextbookProcessor(): TextbookContentProcessor
expect fun deleteTextbookLibrary(scope: String)

object TextbookLibraries {
    private val repositories = mutableMapOf<String, TextbookRepository>()

    fun get(scope: String): TextbookRepository = repositories.getOrPut(scope) {
        TextbookRepository(platformTextbookStorage(scope), platformTextbookProcessor())
    }

    fun delete(scope: String) {
        repositories.remove(scope)?.invalidate()
        deleteTextbookLibrary(scope)
    }
}

class TextbookRepository(
    private val storage: TextbookStorage,
    private val processor: TextbookContentProcessor,
    private val idGenerator: () -> String = ::newTextbookId,
) {
    private val json = Json { prettyPrint = true }
    val items = mutableListOf<TextbookItem>()
    @Volatile private var active = true

    fun invalidate() { active = false }
    private fun checkActive() = check(active) { "教材库已清理，导入已取消" }

    fun load() {
        items.clear()
        val manifest = storage.readManifest() ?: return
        items += json.decodeFromString<List<TextbookItem>>(manifest).sortedByDescending { it.createdAt }
    }

    suspend fun import(source: TextbookSourceFile): TextbookItem = storage.withLock {
        checkActive()
        val extension = source.name.substringAfterLast('.', "").lowercase()
        require(extension in supportedExtensions) { "只支持 PDF、Markdown、纯文本和常用图片格式" }
        val image = extension in imageExtensions
        val limit = if (image) maxImageBytes else maxDocumentBytes
        require(source.bytes.size <= limit) { "单个${if (image) "图片" else "文件"}不能超过 ${limit / 1024 / 1024} MiB" }
        require(source.bytes.isNotEmpty()) { "文件为空" }
        load()
        val id = idGenerator()
        val storedName = "$id.$extension"
        storage.writeFile(storedName, source.bytes)
        try {
            val kind = when (extension) {
                "pdf" -> TextbookKind.PDF
                "md", "markdown", "txt", "text" -> TextbookKind.TEXT
                else -> TextbookKind.IMAGE
            }
            val path = storage.pathFor(TextbookItem(id, source.name, storedName, kind, emptyList(), 0))
            if (kind == TextbookKind.PDF) {
                require(processor.pdfPageCount(path) <= maxPdfPages) { "单个 PDF 不能超过 500 页" }
            }
            val text = when (kind) {
                TextbookKind.PDF -> processor.extractPdf(path)
                TextbookKind.IMAGE -> processor.recognizeImage(source.bytes)
                TextbookKind.TEXT -> decodeTextbookText(source.bytes)
            }
            val item = TextbookItem(
                id = id,
                name = source.name,
                storedName = storedName,
                kind = kind,
                paragraphs = textbookParagraphs(text),
                createdAt = (items.maxOfOrNull { it.createdAt } ?: 0) + 1,
            )
            checkActive()
            items.add(0, item)
            save()
            item
        } catch (error: Throwable) {
            items.removeAll { it.id == id }
            runCatching { storage.deleteFile(TextbookItem(id, source.name, storedName, TextbookKind.TEXT, emptyList(), 0)) }
            throw error
        }
    }

    suspend fun delete(item: TextbookItem) = storage.withLock {
        checkActive()
        load()
        items.removeAll { it.id == item.id }
        save()
        try {
            storage.deleteFile(item)
        } catch (error: Throwable) {
            items.add(0, item)
            save()
            throw error
        }
    }

    fun fileFor(item: TextbookItem): ByteArray = storage.readFile(item)
    fun pathFor(item: TextbookItem): String = storage.pathFor(item)

    private fun save() {
        storage.writeManifest(json.encodeToString(items))
    }

    companion object {
        const val maxDocumentBytes = 200 * 1024 * 1024
        const val maxImageBytes = 25 * 1024 * 1024
        const val maxPdfPages = 500
        val supportedExtensions = setOf(
            "pdf", "md", "markdown", "txt", "text",
            "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tif", "tiff",
        )
        val imageExtensions = supportedExtensions - setOf("pdf", "md", "markdown", "txt", "text")
    }
}

fun decodeTextbookText(bytes: ByteArray): String {
    if (bytes.size >= 2 && bytes[0] == 0xFF.toByte() && bytes[1] == 0xFE.toByte()) {
        return buildString {
            var i = 2
            while (i + 1 < bytes.size) {
                append(((bytes[i].toInt() and 0xFF) or (bytes[i + 1].toInt() shl 8)).toChar())
                i += 2
            }
        }
    }
    if (bytes.size >= 2 && bytes[0] == 0xFE.toByte() && bytes[1] == 0xFF.toByte()) {
        return buildString {
            var i = 2
            while (i + 1 < bytes.size) {
                append(((bytes[i].toInt() shl 8) or (bytes[i + 1].toInt() and 0xFF)).toChar())
                i += 2
            }
        }
    }
    return bytes.decodeToString()
}

fun textbookParagraphs(source: String): List<String> {
    val normalized = source.replace("\r\n", "\n").replace('\r', '\n')
    val output = mutableListOf<String>()
    var current = ""
    fun append(value: String) {
        val text = value.trim()
        if (text.isNotEmpty()) output += splitTextbookParagraph(text)
    }
    normalized.split('\n').forEach { rawLine ->
        val line = rawLine.trim()
        if (line.isEmpty()) {
            append(current)
            current = ""
        } else {
            val heading = Regex("^#{1,6}\\s+").find(line)
            if (heading != null) {
                append(current)
                current = ""
                append(line.substring(heading.range.last + 1))
            } else {
                current += (if (current.isEmpty()) "" else "\n") + line
            }
        }
    }
    append(current)
    return output
}

fun splitTextbookParagraph(text: String, limit: Int = 1600): List<String> {
    if (text.length <= limit) return listOf(text)
    val result = mutableListOf<String>()
    var remaining = text
    while (remaining.length > limit) {
        val candidate = remaining.substring(0, limit)
        val breakAt = listOf('\n', '。', '！', '？', ';', '；').asSequence()
            .map { candidate.lastIndexOf(it) }.firstOrNull { it >= 0 }
        val cut = breakAt?.plus(1) ?: limit
        result += remaining.substring(0, cut).trim()
        remaining = remaining.substring(cut)
    }
    if (remaining.isNotBlank()) result += remaining.trim()
    return result.filter { it.isNotEmpty() }
}

fun searchTextbooks(items: List<TextbookItem>, query: String): List<TextbookSearchResult> {
    val needle = query.trim().lowercase()
    if (needle.isEmpty()) return emptyList()
    return items.flatMap { item ->
        item.paragraphs.mapIndexedNotNull { index, paragraph ->
            if (needle in paragraph.lowercase()) TextbookSearchResult(item, paragraph, index) else null
        }
    }
}

private fun newTextbookId(): String = buildString {
    repeat(4) {
        if (isNotEmpty()) append('-')
        append(Random.nextLong().toULong().toString(16).padStart(16, '0'))
    }
}
