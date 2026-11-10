package com.mathmistake.shared.ui

import com.mathmistake.shared.model.ContentCodeBlock
import com.mathmistake.shared.model.ContentDocument
import com.mathmistake.shared.model.ContentPaper
import com.mathmistake.shared.model.ContentPaperItem
import com.mathmistake.shared.model.ContentPaperSection
import com.mathmistake.shared.model.ContentProblem
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals

class CompetitionEditorTest {
    @Test
    fun unchangedEditorKeepsImagesAndEveryCodeBlock() {
        val problem = ContentProblem(
            codeBlocks = listOf(
                ContentCodeBlock(language = "cpp", source = "int main() {}", caption = "参考程序"),
                ContentCodeBlock(language = "text", source = "sample"),
            ),
            images = listOf("content/author/image.png"),
        )
        val source = "int main() {}\nsample"
        val blocks = editorCodeBlocks(problem, source, source)
        assertEquals(2, blocks.size)
        assertEquals("cpp", blocks[0].jsonObject["language"]!!.jsonPrimitive.content)
        assertEquals("参考程序", blocks[0].jsonObject["caption"]!!.jsonPrimitive.content)
        assertEquals(listOf("content/author/image.png"), problem.images)

        val edited = editorCodeBlocks(problem, source, "print(1)")
        assertEquals(1, edited.size)
        assertEquals("text", edited.single().jsonObject["language"]!!.jsonPrimitive.content)
    }

    @Test
    fun paperEditorPreservesSectionsAndOnlyMovesNewItems() {
        val paper = ContentPaper(
            sections = listOf(
                ContentPaperSection(title = "选择", items = listOf(ContentPaperItem(contentId = "p1", revision = 2))),
                ContentPaperSection(title = "证明", items = listOf(ContentPaperItem(contentId = "p2", revision = 3))),
            ),
        )
        val unchanged = editorPaperSections(paper, setOf("p1", "p2"), emptyList())
        assertEquals(listOf("选择", "证明"), unchanged.map { it.jsonObject["title"]!!.jsonPrimitive.content })
        assertEquals(3, unchanged[1].jsonObject["items"]!!.jsonArray.single().jsonObject["revision"]!!.jsonPrimitive.content.toInt())

        val changed = editorPaperSections(
            paper,
            setOf("p2", "p3"),
            listOf(ContentDocument(id = "p3", publishedRevision = 4)),
        )
        assertEquals(1, changed.size)
        assertEquals("证明", changed.single().jsonObject["title"]!!.jsonPrimitive.content)
        val items = changed.single().jsonObject["items"]!!.jsonArray
        assertEquals(listOf("p2", "p3"), items.map { it.jsonObject["content_id"]!!.jsonPrimitive.content })
        assertEquals(4, items[1].jsonObject["revision"]!!.jsonPrimitive.content.toInt())
    }
}
