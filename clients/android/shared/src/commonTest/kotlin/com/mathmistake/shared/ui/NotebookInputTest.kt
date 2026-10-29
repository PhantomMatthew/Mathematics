package com.mathmistake.shared.ui

import kotlinx.serialization.json.*
import kotlin.test.*

class NotebookInputTest {
    @Test fun smartFiltersKeepStringTagsAndMasteryWithArchivePolicy() {
        val result = notebookFilters(mapOf("subject_id" to "2", "kp_id" to "12, 13",
            "tag_ids" to "tag-a,tag-b", "mastery" to "REVIEWING", "archived" to "only"))
        assertEquals(2, result["subject_id"]!!.jsonPrimitive.int)
        assertEquals(listOf(12,13), result["kp_ids"]!!.jsonArray.map { it.jsonPrimitive.int })
        assertEquals(listOf("tag-a", "tag-b"), result["tag_ids"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertEquals("REVIEWING", result["mastery"]!!.jsonPrimitive.content)
        assertEquals("only", result["archived"]!!.jsonPrimitive.content)
        assertFailsWith<IllegalArgumentException> { notebookFilters(mapOf("archived" to "true")) }
        assertFailsWith<IllegalArgumentException> { notebookFilters(mapOf("mastery" to "5")) }
    }
    @Test fun manualCropRequiresFiniteNormalizedCoordinates() {
        val crop = SheetCrop(x = "0.1", y = "0.2", width = "0.4", height = "0.5")
        assertEquals(0.1, crop.coordinates()["x"]!!.jsonPrimitive.double)
        assertFailsWith<IllegalArgumentException> { crop.copy(x = "-0.1").coordinates() }
        assertFailsWith<IllegalArgumentException> { crop.copy(width = "NaN").coordinates() }
    }
}
