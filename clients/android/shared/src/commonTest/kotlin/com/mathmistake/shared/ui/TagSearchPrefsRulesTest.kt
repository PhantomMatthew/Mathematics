package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Mistake
import com.mathmistake.shared.model.MistakeContent
import com.mathmistake.shared.model.NotificationPreferences
import com.mathmistake.shared.model.Tag
import com.mathmistake.shared.net.ApiHttpException
import kotlinx.serialization.json.Json
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class TagSearchPrefsRulesTest {
    private fun tag(id: String, name: String, system: Boolean = false) =
        Tag(id = id, userId = if (system) null else "u1", name = name)

    private fun m(
        id: String,
        tags: List<String> = emptyList(),
        archivedAt: String? = null,
        stem: String = "",
        myAnswer: String = "",
        kp: List<Long> = emptyList(),
        created: String = "2026-01-01T00:00:00Z",
    ) = Mistake(
        id = id, tagIds = tags, archivedAt = archivedAt, kpIds = kp, createdAt = created,
        content = MistakeContent(stemText = stem, myAnswer = myAnswer),
    )

    @Test
    fun tagNameRules() {
        assertEquals("期中", normalizeTagName("  期中  ", emptyList()))
        for (bad in listOf("", "   ", "a".repeat(21), "a\u0007b", "a\nb")) {
            assertEquals("TAG_NAME_INVALID", assertFailsWith<TagRuleException> { normalizeTagName(bad, emptyList()) }.code)
        }
        normalizeTagName("a".repeat(20), emptyList())
        val existing = listOf(tag("t1", "Algebra"))
        assertEquals("TAG_NAME_DUPLICATE", assertFailsWith<TagRuleException> { normalizeTagName(" algebra ", existing) }.code)
        // 改名为自身（仅大小写变化）不算重复
        assertEquals("ALGEBRA", normalizeTagName("ALGEBRA", existing, selfId = "t1"))
    }

    @Test
    fun tagLimits() {
        val own = (1..50).map { tag("t$it", "n$it") }
        val withSystem = own + tag("sys", "粗心", system = true)
        assertEquals("TAG_LIMIT_EXCEEDED", assertFailsWith<TagRuleException> { requireCanCreateTag(withSystem) }.code)
        requireCanCreateTag(own.take(49))
        requireTagCountPerMistake((1..10).map { "t$it" })
        assertEquals("TAG_LIMIT_PER_MISTAKE", assertFailsWith<TagRuleException> { requireTagCountPerMistake((1..11).map { "t$it" }) }.code)
    }

    @Test
    fun filterAndSemantics() {
        val list = listOf(m("a", listOf("x", "y")), m("b", listOf("x")), m("c", listOf("y")))
        assertEquals(listOf("a"), filterMistakes(list, MistakeFilter(tagIds = setOf("x", "y"))).map { it.id })
        assertEquals(listOf("a", "b"), filterMistakes(list, MistakeFilter(tagIds = setOf("x"))).map { it.id })
    }

    @Test
    fun archiveModesDefaultExclude() {
        val list = listOf(m("live"), m("old", archivedAt = "2026-02-01T00:00:00Z"))
        assertEquals(listOf("live"), filterMistakes(list, MistakeFilter()).map { it.id })
        assertEquals(listOf("old"), filterMistakes(list, MistakeFilter(archived = ArchiveMode.ONLY)).map { it.id })
        assertEquals(listOf("live", "old"), filterMistakes(list, MistakeFilter(archived = ArchiveMode.INCLUDE)).map { it.id })
    }

    @Test
    fun searchCoversAnswerKpNamesAndTreatsWildcardsLiterally() {
        val list = listOf(
            m("a", stem = "100% 正确", myAnswer = "二次函数"),
            m("b", stem = "abc", kp = listOf(7)),
        )
        assertEquals(listOf("a"), filterMistakes(list, MistakeFilter(query = "二次")).map { it.id })
        assertEquals(listOf("b"), filterMistakes(list, MistakeFilter(query = "导数", kpNames = mapOf(7L to "导数与微分"))).map { it.id })
        assertEquals(listOf("a"), filterMistakes(list, MistakeFilter(query = "%")).map { it.id })
        assertTrue(filterMistakes(list, MistakeFilter(query = "_")).isEmpty())
    }

    @Test
    fun createdRangeIsHalfOpen() {
        val list = listOf(
            m("a", created = "2026-01-01T00:00:00Z"),
            m("b", created = "2026-01-02T00:00:00Z"),
        )
        val f = MistakeFilter(createdFrom = "2026-01-01T00:00:00Z", createdTo = "2026-01-02T00:00:00Z")
        assertEquals(listOf("a"), filterMistakes(list, f).map { it.id })
    }

    @Test
    fun reminderOffsetParsing() {
        assertEquals(listOf(1, 24, 168), parseReminderOffsets("168, 24 ，1").value)
        assertEquals(emptyList(), parseReminderOffsets("").value)
        assertFalse(parseReminderOffsets("0").ok)
        assertFalse(parseReminderOffsets("169").ok)
        assertFalse(parseReminderOffsets("1,2,3,4").ok)
        assertFalse(parseReminderOffsets("x").ok)
        assertEquals("未设置截止时间时不能设置提醒", validateOffsetsWithDue(false, listOf(24)))
        assertNull(validateOffsetsWithDue(false, emptyList()))
        assertNull(parseDueHours("").value)
        assertFalse(parseDueHours("0").ok)
    }

    @Test
    fun quietHoursValidation() {
        val off = buildQuietHoursRequest(true, false, true, false, "bad", "bad", "")
        assertNull(off.value!!.quietHours)
        assertFalse(off.value!!.categories.assignment)
        assertFalse(buildQuietHoursRequest(true, true, true, true, "25:00", "07:00", "Asia/Shanghai").ok)
        assertFalse(buildQuietHoursRequest(true, true, true, true, "22:00", "22:00", "Asia/Shanghai").ok)
        assertFalse(buildQuietHoursRequest(true, true, true, true, "22:00", "07:00", " ").ok)
        val ok = buildQuietHoursRequest(true, true, true, true, "22:00", "07:00", "Asia/Shanghai")
        assertEquals("Asia/Shanghai", ok.value!!.quietHours!!.timezone)
        assertTrue(isOvernight("22:00", "07:00"))
        assertFalse(isOvernight("08:00", "12:00"))
    }

    @Test
    fun preferencesJsonRoundTrip() {
        val json = Json { ignoreUnknownKeys = true; explicitNulls = false; encodeDefaults = true }
        val p = json.decodeFromString<NotificationPreferences>(
            """{"categories":{"review":true,"assignment":false,"system":true},""" +
                """"quiet_hours":{"start":"22:00","end":"07:00","timezone":"Asia/Shanghai"},"updated_at":"t"}""",
        )
        assertFalse(p.categories.assignment)
        assertEquals("07:00", p.quietHours!!.end)
        assertNull(json.decodeFromString<NotificationPreferences>("""{"categories":{"review":true,"assignment":true,"system":true},"quiet_hours":null}""").quietHours)
    }

    @Test
    fun errorMessages() {
        assertEquals("2小时后可再次催交", friendlyApiError(ApiHttpException(429, "NUDGE_TOO_SOON", "x", 7_200)))
        assertEquals("1小时后可再次催交", nudgeTooSoonMessage(1))
        assertEquals("没有未完成的学生，无需催交", nudgeResultMessage(0))
        assertTrue(nudgeResultMessage(3).contains("3"))
        for (code in listOf("TAG_NAME_DUPLICATE", "TAG_LIMIT_EXCEEDED", "TAG_READONLY", "BATCH_TOO_LARGE", "INVALID_QUIET_HOURS", "INVALID_TIMEZONE", "ASSIGNMENT_WITHDRAWN")) {
            assertTrue(friendlyApiError(ApiHttpException(400, code, "raw", null)) != null, code)
        }
        assertEquals("标签 同步失败：" + friendlyTagErrorMessage("TAG_NAME_DUPLICATE"), deadMutationMessage("tag", "TAG_NAME_DUPLICATE"))
        assertTrue(batchSummary(2, 1, "TAG_LIMIT_PER_MISTAKE").startsWith("成功 2 项，失败 1 项"))
    }
}
