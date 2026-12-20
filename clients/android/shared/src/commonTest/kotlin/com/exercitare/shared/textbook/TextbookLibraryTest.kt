package com.exercitare.shared.textbook

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

private class MemoryTextbookStorage : TextbookStorage {
    var manifest: String? = null
    val files = mutableMapOf<String, ByteArray>()
    var failDelete = false
    private val mutex = Mutex()
    override fun readManifest(): String? = manifest
    override fun writeManifest(value: String) { manifest = value }
    override fun writeFile(name: String, bytes: ByteArray) { files[name] = bytes }
    override fun readFile(item: TextbookItem): ByteArray = files.getValue(item.storedName)
    override fun deleteFile(item: TextbookItem) {
        if (failDelete) error("delete failed")
        files.remove(item.storedName)
    }
    override fun pathFor(item: TextbookItem): String = item.storedName
    override suspend fun <T> withLock(action: suspend () -> T): T = mutex.withLock { action() }
}

private class FakeTextbookProcessor : TextbookContentProcessor {
    var pdf = ""
    var image = ""
    var pages = 1
    var onExtract: () -> Unit = {}
    override suspend fun pdfPageCount(path: String): Int = pages
    override suspend fun extractPdf(path: String): String {
        onExtract()
        return pdf
    }
    override suspend fun recognizeImage(bytes: ByteArray): String = image
}

class TextbookLibraryTest {
    @Test
    fun markdownImportSearchRestoreAndDelete() = runTest {
        val storage = MemoryTextbookStorage()
        val repository = TextbookRepository(storage, FakeTextbookProcessor()) { "book-1" }
        val item = repository.import(TextbookSourceFile(
            "竞赛教程.md",
            "# 容斥原理\n\n两个集合并集使用容斥原理计算。\n\n公式为 $|A\\cup B|$。".encodeToByteArray(),
        ))

        assertEquals(TextbookKind.TEXT, item.kind)
        assertEquals(3, item.paragraphs.size)
        assertEquals("容斥原理", item.paragraphs.first())
        assertEquals(2, searchTextbooks(repository.items, "容斥原理").size)
        assertTrue(storage.files.containsKey(item.storedName))

        val restored = TextbookRepository(storage, FakeTextbookProcessor())
        restored.load()
        assertEquals(item.paragraphs, restored.items.single().paragraphs)
        restored.delete(item)
        assertFalse(storage.files.containsKey(item.storedName))
        assertTrue(restored.items.isEmpty())
    }

    @Test
    fun pdfUsesExtractorAndImagePersistsOcr() = runTest {
        val storage = MemoryTextbookStorage()
        val processor = FakeTextbookProcessor().apply {
            pdf = "二次函数\n\n对称轴是 x = -b / 2a。"
            image = "图片教材\n\n三角函数研究角度与边长之间的关系。"
        }
        var id = 0
        val repository = TextbookRepository(storage, processor) { "book-${++id}" }
        val pdf = repository.import(TextbookSourceFile("函数.pdf", byteArrayOf(1, 2, 3)))
        val image = repository.import(TextbookSourceFile("三角函数.png", byteArrayOf(4, 5, 6)))

        assertEquals(TextbookKind.PDF, pdf.kind)
        assertEquals(1, searchTextbooks(repository.items, "对称轴").size)
        assertEquals(TextbookKind.IMAGE, image.kind)
        assertContentEquals(listOf("图片教材", "三角函数研究角度与边长之间的关系。"), image.paragraphs)
        assertContentEquals(byteArrayOf(4, 5, 6), repository.fileFor(image))
    }

    @Test
    fun oversizedImageAndPdfPageLimitAreRejected() = runTest {
        val storage = MemoryTextbookStorage()
        val processor = FakeTextbookProcessor().apply { pages = TextbookRepository.maxPdfPages + 1 }
        val repository = TextbookRepository(storage, processor)
        assertFailsWith<IllegalArgumentException> {
            repository.import(TextbookSourceFile("large.png", ByteArray(TextbookRepository.maxImageBytes + 1)))
        }
        assertFailsWith<IllegalArgumentException> {
            repository.import(TextbookSourceFile("large.pdf", byteArrayOf(1, 2, 3)))
        }
        assertTrue(repository.items.isEmpty())
        assertTrue(storage.files.isEmpty())
    }

    @Test
    fun concurrentImportsKeepEveryManifestEntry() = runTest {
        val storage = MemoryTextbookStorage()
        val repository = TextbookRepository(storage, FakeTextbookProcessor())
        (0 until 20).map { index ->
            async { repository.import(TextbookSourceFile("book-$index.txt", "教材 $index".encodeToByteArray())) }
        }.awaitAll()

        val restored = TextbookRepository(storage, FakeTextbookProcessor())
        restored.load()
        assertEquals(20, restored.items.size)
        assertEquals(20, searchTextbooks(restored.items, "教材").size)
    }

    @Test
    fun invalidatedRepositoryRejectsLateImport() = runTest {
        val storage = MemoryTextbookStorage()
        val processor = FakeTextbookProcessor()
        val repository = TextbookRepository(storage, processor)
        processor.onExtract = { repository.invalidate() }

        val failure = runCatching {
            repository.import(TextbookSourceFile("late.pdf", byteArrayOf(1, 2, 3)))
        }.exceptionOrNull()
        assertTrue(failure is IllegalStateException)
        assertTrue(repository.items.isEmpty())
        assertTrue(storage.manifest == null)
    }

    @Test
    fun deleteFailureRollsBackManifestAndKeepsOriginal() = runTest {
        val storage = MemoryTextbookStorage()
        val repository = TextbookRepository(storage, FakeTextbookProcessor()) { "book-1" }
        val item = repository.import(TextbookSourceFile("教材.txt", "正文".encodeToByteArray()))
        storage.failDelete = true

        assertFailsWith<IllegalStateException> { repository.delete(item) }
        assertTrue(repository.items.contains(item))
        assertTrue(storage.files.containsKey(item.storedName))
        val restored = TextbookRepository(storage, FakeTextbookProcessor())
        restored.load()
        assertTrue(restored.items.contains(item))
    }

    @Test
    fun paragraphsKeepMathAndSplitHeadings() {
        val paragraphs = textbookParagraphs("# 第一章 函数\n\n二次函数 \$y=x^2\$ 的图像是抛物线。\n对称轴是 \$x=0\$。")
        assertContentEquals(listOf(
            "第一章 函数",
            "二次函数 \$y=x^2\$ 的图像是抛物线。\n对称轴是 \$x=0\$。",
        ), paragraphs)
    }
}
