package com.exercitare.shared.textbook

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest
import org.apache.pdfbox.pdmodel.PDDocument
import org.apache.pdfbox.pdmodel.PDPage
import org.apache.pdfbox.pdmodel.PDPageContentStream
import org.apache.pdfbox.pdmodel.font.PDType1Font

class TextbookPdfIntegrationTest {
    @Test
    fun accountDirectoriesAreIsolatedAndDeletedIndependently() {
        val first = platformTextbookStorage("env|account-a")
        val second = platformTextbookStorage("env|account-b")
        first.writeManifest("[]")
        second.writeManifest("[]")
        val firstItem = TextbookItem("a", "a.txt", "a.txt", TextbookKind.TEXT, emptyList(), 0)
        val secondItem = TextbookItem("b", "b.txt", "b.txt", TextbookKind.TEXT, emptyList(), 0)
        assertTrue(first.pathFor(firstItem) != second.pathFor(secondItem))

        deleteTextbookLibrary("env|account-a")
        assertTrue(!File(first.pathFor(firstItem)).parentFile.exists())
        assertTrue(File(second.pathFor(secondItem)).parentFile.exists())
        deleteTextbookLibrary("env|account-b")
    }

    @Test
    fun realPdfTextExtractionAndRendering() = runTest {
        val file = File.createTempFile("textbook-fixture", ".pdf")
        try {
            PDDocument().use { document ->
                val page = PDPage()
                document.addPage(page)
                PDPageContentStream(document, page).use { content ->
                    content.beginText()
                    content.setFont(PDType1Font.HELVETICA, 14f)
                    content.newLineAtOffset(72f, 720f)
                    content.showText("Quadratic functions and their axis of symmetry")
                    content.endText()
                }
                document.save(file)
            }

            val text = platformTextbookProcessor().extractPdf(file.absolutePath)
            assertTrue(text.contains("Quadratic functions"))
            assertEquals(1, textbookPdfPageCount(file.absolutePath))
            assertNotNull(renderTextbookPdfPage(file.absolutePath, 0))
        } finally {
            file.delete()
        }
    }
}
