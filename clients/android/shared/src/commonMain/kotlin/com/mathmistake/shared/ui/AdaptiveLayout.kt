package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

/**
 * 宽屏自适应布局（MPP 安全）：calculateWindowSizeClass 为 Android 专用，
 * commonMain 改用 BoxWithConstraints 的 maxWidth 判断，阈值对齐 Material 宽屏档。
 * maxWidth ≥ 840dp 视为平板/桌面宽屏（双栏）；以下为手机窄屏（保持单栏）。
 */
const val WIDE_LAYOUT_MIN_WIDTH_DP = 840f

/** 宽屏判断（纯函数便于单测）；调用方传 BoxWithConstraints 的 maxWidth.value。 */
fun isWideLayout(maxWidthDp: Float): Boolean = maxWidthDp >= WIDE_LAYOUT_MIN_WIDTH_DP

/** 宽屏下单栏内容的最大宽度（居中展示，避免全宽拉伸）。 */
private val CONTENT_MAX_WIDTH = 720.dp

/**
 * 宽屏时把单栏内容限制在 CONTENT_MAX_WIDTH 内并水平居中；窄屏原样透出（行为零变化）。
 */
@Composable
fun ConstrainedWidth(wide: Boolean, content: @Composable () -> Unit) {
    if (!wide) {
        content()
        return
    }
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
        Box(Modifier.widthIn(max = CONTENT_MAX_WIDTH).fillMaxWidth()) {
            content()
        }
    }
}
