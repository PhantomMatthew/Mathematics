package com.mathmistake.shared.knowledge

import com.mathmistake.shared.model.Curriculum
import com.mathmistake.shared.model.CurriculumMetadata
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class CurriculumMetadataTest {
    @Test
    fun legacyGradeSpansNeverImplyReviewed() {
        for ((stage, span) in listOf("primary" to 1..6, "junior" to 7..9, "senior" to 10..12)) {
            val item = Json.decodeFromString<Curriculum>("""{"id":1,"name":"旧版本","stage":"$stage"}""")
            assertEquals(span, item.gradeSpan)
            assertEquals("未审核", item.reviewLabel)
            assertTrue(item.metadataLabel.contains("版本未注明"))
        }
        val unknown = Curriculum(1, stage = "future")
        assertNull(unknown.gradeSpan)
        assertTrue(unknown.includesGrade(12))
        assertEquals("未审核", unknown.reviewLabel)
    }

    @Test
    fun explicitMetadataLabelsAndSerializationKeepDraftsUnreviewed() {
        for ((scope, label) in listOf("core" to "课程框架", "required" to "必修", "elective" to "选修", "mixed" to "含选修")) {
            val metadata = CurriculumMetadata("2.0.0", 11, 12, scope, "reviewed", "课程标准", "教师组", "2026-10-29T00:00:00Z")
            val item = Curriculum(1, name = "课程", stage = "senior", metadata = metadata)
            val restored = Json.decodeFromString<Curriculum>(Json.encodeToString(item))
            assertEquals(metadata, restored.metadata)
            assertEquals(11..12, restored.gradeSpan)
            assertEquals(label, restored.courseScopeLabel)
            assertEquals("已审核", restored.reviewLabel)
            assertTrue(restored.metadataLabel.contains("版本 2.0.0"))
            assertTrue(restored.metadataLabel.contains("依据：课程标准"))
        }
        for (status in listOf("", "unreviewed", "future")) {
            assertEquals("未审核", Curriculum(1, metadata = CurriculumMetadata(reviewStatus = status)).reviewLabel)
        }
        for (item in listOf(
            Curriculum(1, metadata = CurriculumMetadata(reviewStatus = "draft")),
            Curriculum(1, metadata = CurriculumMetadata(version = "1.0.0-draft", reviewStatus = "reviewed")),
            Curriculum(1, code = "primary-framework", metadata = CurriculumMetadata(reviewStatus = "reviewed")),
            Curriculum(1, name = "高中课程框架（待审核）"),
        )) {
            assertEquals("草案（待审核）", item.reviewLabel)
            assertFalse(item.metadataLabel.contains("已审核"))
        }
    }

    @Test
    fun gradeFilterKeepsSavedSelectionAndAllGradesAllowCrossGradeBrowsing() {
        val items = listOf(
            Curriculum(1, 99, name = "旧初中", stage = "junior"),
            Curriculum(2, 99, name = "高中 A", stage = "senior", metadata = CurriculumMetadata(gradeMin = 10, gradeMax = 10)),
            Curriculum(3, 99, name = "高中 B", stage = "senior", metadata = CurriculumMetadata(gradeMin = 11, gradeMax = 12)),
            Curriculum(4, 99, name = "未知", stage = "future"),
        )
        val selections = mapOf(99 to 1)
        for ((grade, expected) in listOf(10 to listOf(1, 2), 11 to listOf(1, 3), 0 to listOf(1, 2, 3))) {
            assertEquals(expected, CurriculumStage.SENIOR.options(items, selections[99], grade).map { it.id })
        }
        assertEquals(listOf(1, 4), CurriculumStage.ALL.options(items, 1, 1).map { it.id })
        assertEquals(1..6, Curriculum(5, stage = "primary",
            metadata = CurriculumMetadata(gradeMin = 12, gradeMax = 1)).gradeSpan)
    }
}
