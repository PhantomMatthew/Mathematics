package com.exercitare.shared.textbook

import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.ImageBitmap

expect fun textbookPdfPageCount(path: String): Int
expect fun renderTextbookPdfPage(path: String, pageNumber: Int): ImageBitmap?

@Composable
expect fun rememberTextbookFilePicker(
    onFiles: (List<TextbookSourceFile>) -> Unit,
    onError: (String) -> Unit,
): () -> Unit
