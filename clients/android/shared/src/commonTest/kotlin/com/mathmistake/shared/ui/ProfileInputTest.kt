package com.mathmistake.shared.ui

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs

class ProfileInputTest {
    @Test
    fun validInputIsTrimmed() {
        val r = assertIs<ProfileValidation.Valid>(validateProfile("  小红 ", " 8 "))
        assertEquals(ProfileInput("小红", 8), r.input)
    }

    @Test
    fun rejectsBlankAndTooLongNickname() {
        assertIs<ProfileValidation.Invalid>(validateProfile("  ", "8"))
        assertIs<ProfileValidation.Valid>(validateProfile("a".repeat(50), "8"))
        assertIs<ProfileValidation.Invalid>(validateProfile("a".repeat(51), "8"))
    }

    @Test
    fun rejectsGradeOutOfRangeOrNonNumeric() {
        for (g in listOf("0", "13", "", "x")) assertIs<ProfileValidation.Invalid>(validateProfile("a", g))
        for (g in listOf("1", "12")) assertIs<ProfileValidation.Valid>(validateProfile("a", g))
    }
}
