package com.exercitare.shared.export

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.unit.dp
import java.awt.Desktop
import java.awt.FileDialog
import java.awt.Frame
import java.io.File

/**
 * Desktop：导出任务沿用 OS 查看器打开 / OS 打印 / 另存为；资料库教材的原生 PDF 阅读
 * 使用 shared/textbook 中的 PDFBox 实现，两条入口保持各自交互。
 */
@Composable
actual fun PdfPreviewDialog(title: String, bytes: ByteArray, onDismiss: () -> Unit) {
    val file = remember(bytes) { writeTempPdf(title, bytes) }
    var message by remember { mutableStateOf<String?>(null) }

    fun desktop(action: Desktop.Action, run: (Desktop) -> Unit) {
        message = runCatching {
            check(Desktop.isDesktopSupported() && Desktop.getDesktop().isSupported(action)) { "当前系统不支持该操作" }
            run(Desktop.getDesktop())
            null
        }.getOrElse { "操作失败：${it.message}" }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("PDF：$title") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("PDF 已下载（${bytes.size / 1024} KB）。桌面端使用系统查看器预览与打印。")
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    TextButton(onClick = { desktop(Desktop.Action.OPEN) { it.open(file) } }) { Text("用系统查看器打开") }
                    TextButton(onClick = { desktop(Desktop.Action.PRINT) { it.print(file) } }) { Text("打印") }
                    TextButton(onClick = {
                        val dialog = FileDialog(null as Frame?, "保存 PDF", FileDialog.SAVE).apply {
                            this.file = file.name
                            isVisible = true
                        }
                        val dir = dialog.directory
                        val name = dialog.file
                        message = if (dir != null && name != null) {
                            runCatching { File(dir, name).writeBytes(bytes); "已保存到 $dir$name" }
                                .getOrElse { "保存失败：${it.message}" }
                        } else null
                    }) { Text("保存") }
                }
                message?.let { Text(it) }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("关闭") } },
    )
}

private fun writeTempPdf(title: String, bytes: ByteArray): File {
    val name = title.replace(Regex("[^\\w\\u4e00-\\u9fa5.-]"), "_").ifBlank { "export" }.take(60)
    return File.createTempFile("$name-", ".pdf").apply {
        deleteOnExit()
        writeBytes(bytes)
    }
}
