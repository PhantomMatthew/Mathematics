package com.exercitare.shared.ui

import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class TutorPreviewTest {
    private val preview = buildJsonObject {
        put("preview_token", "token")
        put("route_id", "glm")
    }

    @Test
    fun acceptsOnlyExactRouteAndRevealChoice() {
        assertTrue(tutorPreviewMatches(preview, "glm", "glm", reveal = false, previewReveal = false))
        assertFalse(tutorPreviewMatches(preview, "", "glm", reveal = false, previewReveal = false))
        assertFalse(tutorPreviewMatches(preview, "glm", null, reveal = false, previewReveal = false))
        assertFalse(tutorPreviewMatches(preview, "glm", "glm", reveal = true, previewReveal = false))
        assertFalse(tutorPreviewMatches(preview, "", "", reveal = false, previewReveal = false))
    }

    @Test
    fun removedRouteIsReportedInsteadOfShownAsSystemDefault() {
        val options = listOf(buildJsonObject { put("route_id", "glm"); put("label", "GLM") })
        requireTutorRoute(options, "glm")
        requireTutorRoute(options, "")
        assertFailsWith<TutorRouteUnavailable> { requireTutorRoute(options, "removed") }
        assertEquals("GLM", tutorRouteLabel(options, "glm"))
        assertEquals("跟随系统设置", tutorRouteLabel(options, ""))
        assertEquals("所选模型已下线，请重新选择", tutorRouteLabel(options, "removed"))
    }
}
