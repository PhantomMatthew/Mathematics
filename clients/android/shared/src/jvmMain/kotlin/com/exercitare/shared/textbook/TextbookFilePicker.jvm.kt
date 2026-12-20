package com.exercitare.shared.textbook

import androidx.compose.runtime.Composable
import javax.swing.JFileChooser
import javax.swing.filechooser.FileNameExtensionFilter

@Composable
actual fun rememberTextbookFilePicker(
    onFiles: (List<TextbookSourceFile>) -> Unit,
    onError: (String) -> Unit,
): () -> Unit = {
    try {
        val picker = JFileChooser().apply {
            isMultiSelectionEnabled = true
            fileFilter = FileNameExtensionFilter(
                "教材（PDF、Markdown、文本、图片）",
                "pdf", "md", "markdown", "txt", "text",
                "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tif", "tiff",
            )
        }
        if (picker.showOpenDialog(null) == JFileChooser.APPROVE_OPTION) {
            onFiles(picker.selectedFiles.map { TextbookSourceFile(it.name, it.readBytes()) })
        }
    } catch (error: Exception) {
        onError(error.message ?: "教材读取失败")
    }
}
