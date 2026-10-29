package com.mathmistake.shared.ui

import android.graphics.BitmapFactory
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp

@Composable
actual fun SheetImagePicker(enabled: Boolean, onPick: (ByteArray, String) -> Unit, onError: (String) -> Unit) {
    val resolver = LocalContext.current.contentResolver
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) try {
            val bytes = resolver.openInputStream(uri)?.use { it.readBytes() } ?: error("无法读取图片")
            val extension = when (resolver.getType(uri)) {
                "image/png" -> "png"; else -> "jpg"
            }
            onPick(bytes, extension)
        } catch (e: Exception) { onError("读取失败：${e.message}") }
    }
    OutlinedButton(onClick = { picker.launch(arrayOf("image/jpeg", "image/png")) }, enabled = enabled) { Text("选择整页 JPG / PNG 文件") }
}

@Composable
actual fun SheetImagePreview(bytes: ByteArray, rotation: Int) {
    val bitmap = remember(bytes) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap() }
    if (bitmap != null) Image(bitmap, "整页或裁切预览",
        Modifier.fillMaxWidth().height(250.dp).graphicsLayer { rotationZ = rotation.toFloat() }, contentScale = ContentScale.Fit)
}
