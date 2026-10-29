package com.mathmistake.shared.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toComposeImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import javax.swing.JFileChooser
import javax.swing.filechooser.FileNameExtensionFilter
import java.io.ByteArrayInputStream
import javax.imageio.ImageIO

@Composable
actual fun SheetImagePicker(enabled: Boolean, onPick: (ByteArray, String) -> Unit, onError: (String) -> Unit) {
    OutlinedButton(onClick = {
        try {
            val picker = JFileChooser().apply { fileFilter = FileNameExtensionFilter("Images", "jpg", "jpeg", "png") }
            if (picker.showOpenDialog(null) == JFileChooser.APPROVE_OPTION) {
                onPick(picker.selectedFile.readBytes(), picker.selectedFile.extension.lowercase().let { if (it == "jpeg") "jpg" else it })
            }
        } catch (e: Exception) { onError("读取失败：${e.message}") }
    }, enabled = enabled) { Text("选择整页图片文件") }
}

@Composable
actual fun SheetImagePreview(bytes: ByteArray, rotation: Int) {
    val bitmap = remember(bytes) { runCatching { ImageIO.read(ByteArrayInputStream(bytes))?.toComposeImageBitmap() }.getOrNull() }
    if (bitmap != null) Image(bitmap, "整页或裁切预览",
        Modifier.fillMaxWidth().height(250.dp).graphicsLayer { rotationZ = rotation.toFloat() }, contentScale = ContentScale.Fit)
}
