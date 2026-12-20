package com.exercitare.shared.textbook

import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext

@Composable
actual fun rememberTextbookFilePicker(
    onFiles: (List<TextbookSourceFile>) -> Unit,
    onError: (String) -> Unit,
): () -> Unit {
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        try {
            onFiles(uris.map { uri ->
                val name = context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0 && cursor.moveToFirst()) cursor.getString(index) else null
                } ?: uri.lastPathSegment ?: "教材"
                val bytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    ?: error("无法读取 $name")
                TextbookSourceFile(name, bytes)
            })
        } catch (error: Exception) {
            onError(error.message ?: "教材读取失败")
        }
    }
    return {
        launcher.launch(arrayOf(
            "application/pdf", "text/plain", "text/markdown",
            "image/jpeg", "image/png", "image/heic", "image/heif", "image/webp", "image/gif", "image/bmp", "image/tiff",
        ))
    }
}
