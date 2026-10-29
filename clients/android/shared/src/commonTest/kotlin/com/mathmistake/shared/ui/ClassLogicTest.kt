package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Assignment
import com.mathmistake.shared.model.AssignmentStudent
import com.mathmistake.shared.model.InvitePreview
import com.mathmistake.shared.model.Org
import com.mathmistake.shared.model.SchoolClass
import com.mathmistake.shared.net.ApiHttpException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ClassLogicTest {
    @Test
    fun inviteCodeNormalizedOrRejected() {
        assertEquals("ABCD2345", normalizeInviteCode(" abcd 2345 "))
        assertNull(normalizeInviteCode("abc"))
        assertNull(normalizeInviteCode("../../xyz1"))
    }

    @Test
    fun joinRequiresConsentWhenPreviewDemandsIt() {
        val p = InvitePreview(status = "ACTIVE", requiresConsent = true)
        assertFalse(canJoin(p, consent = false))
        assertTrue(canJoin(p, consent = true))
        assertFalse(canJoin(null, consent = true))
        assertFalse(canJoin(p.copy(status = "EXPIRED"), consent = true))
        assertFalse(canJoin(p.copy(alreadyMember = true), consent = true))
    }

    @Test
    fun errorCodesMapToFriendlyChinese() {
        assertEquals("加入班级需先勾选同意向老师共享学习统计", friendlyApiError(ApiHttpException(400, "CONSENT_REQUIRED", "x")))
        assertTrue(friendlyApiError(ApiHttpException(410, "INVITE_EXPIRED", "x"))!!.contains("过期"))
        assertNull(friendlyApiError(ApiHttpException(500, "WEIRD", "x")))
        assertNull(friendlyApiError(IllegalStateException("x")))
        assertEquals("该教材版本已弃用，无法选择", curriculumErrorMessage(ApiHttpException(409, "", "x")))
    }

    @Test
    fun teacherScopeFollowsRoles() {
        val orgs = listOf(Org(id = "o1", myRole = "ORG_ADMIN"), Org(id = "o2", myRole = "STUDENT"))
        val classes = listOf(
            SchoolClass(id = "c1", orgId = "o1", myRole = ""),
            SchoolClass(id = "c2", orgId = "o2", myRole = "STUDENT"),
            SchoolClass(id = "c3", orgId = "o2", myRole = "TEACHER"),
        )
        assertEquals(listOf("c1", "c3"), manageableClasses(orgs, classes).map { it.id })
        assertEquals(listOf("o1"), orgsForClassCreation(orgs).map { it.id })
        assertFalse(isTeacherView(listOf(Org(id = "o", myRole = "STUDENT")), listOf(SchoolClass(id = "c", myRole = "STUDENT"))))
    }

    @Test
    fun assignmentLabelsAndOpenability() {
        val failed = AssignmentStudent(status = "FAILED", failCode = "NO_SOURCE_MISTAKES")
        assertTrue(assignmentStudentLabel(failed).contains("暂无错题"))
        val done = AssignmentStudent(status = "ASSIGNED", practiceSetId = "p1", hasScore = true, score = 85.0)
        assertEquals("已完成 · 85 分", assignmentStudentLabel(done))
        assertTrue(canOpenAssignment(Assignment(id = "a", students = listOf(done))))
        assertFalse(canOpenAssignment(Assignment(id = "a", students = listOf(failed))))
        assertEquals(null, parseOptionalPositive("0"))
        assertEquals(null, parseOptionalPositive("  ")!!.value)
        assertEquals(12, parseOptionalPositive("12")!!.value)
    }

    @Test
    fun archivedSuppressedAndOwnConsent() {
        assertTrue(friendlyApiError(ApiHttpException(409, "ORG_ARCHIVED", "x"))!!.contains("归档"))
        val stats = com.mathmistake.shared.model.ClassStats(suppressed = true, minCohort = 5)
        assertEquals("班级参与同学不足 5 人，为保护隐私仅显示总量", statsSuppressedNotice(stats))
        assertNull(statsSuppressedNotice(stats.copy(suppressed = false)))
    }

    @Test
    fun decodesArchivedAndSuppressed() {
        val j = kotlinx.serialization.json.Json { ignoreUnknownKeys = true }
        assertTrue(j.decodeFromString<Org>("""{"id":"o","archived":true}""").archived)
        val s = j.decodeFromString<com.mathmistake.shared.model.ClassStats>("""{"suppressed":true,"min_cohort":5}""")
        assertTrue(s.suppressed); assertEquals(5, s.minCohort)
        val c = j.decodeFromString<SchoolClass>("""{"id":"c","my_role":"STUDENT","my_share_mistake_detail":true,"my_stats_consent_at":"2026-10-28T00:00:00Z"}""")
        assertTrue(c.myShareMistakeDetail)
        assertEquals("2026-10-28T00:00:00Z", c.myStatsConsentAt)
    }
}
