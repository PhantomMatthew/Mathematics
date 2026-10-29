package com.mathmistake.shared.export

import androidx.compose.runtime.Composable

/**
 * 平台 PDF 预览/分享/保存/打印对话框（expect/actual）：
 * - Android：PdfRenderer 页列表（可缩放）+ 分享（FileProvider）+ 另存为（SAF）+ 打印（PrintManager）
 * - Desktop：无离线可用的 PDF 渲染库，回退为系统查看器打开 + 系统打印 + 另存为
 */
@Composable
expect fun PdfPreviewDialog(title: String, bytes: ByteArray, onDismiss: () -> Unit)
