package com.mathmistake.shared.ui

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** 宽屏阈值判断：840dp 为 Material 宽屏档分界（含边界），窄屏一律单栏。 */
class AdaptiveLayoutTest {
    @Test
    fun narrowWidthsAreNotWide() {
        assertFalse(isWideLayout(0f))
        assertFalse(isWideLayout(360f)) // 手机竖屏
        assertFalse(isWideLayout(600f)) // 平板竖屏（Material 中档）
        assertFalse(isWideLayout(WIDE_LAYOUT_MIN_WIDTH_DP - 0.1f)) // 阈值下沿
    }

    @Test
    fun wideWidthsAreWide() {
        assertTrue(isWideLayout(WIDE_LAYOUT_MIN_WIDTH_DP)) // 边界值含 840
        assertTrue(isWideLayout(1024f)) // 平板横屏
        assertTrue(isWideLayout(1440f)) // 桌面窗口
    }
}
