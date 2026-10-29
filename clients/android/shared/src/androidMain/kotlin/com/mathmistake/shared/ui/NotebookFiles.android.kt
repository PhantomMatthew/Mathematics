package com.mathmistake.shared.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext

@Composable
actual fun NotebookFileControls(text: String, onImport: (String) -> Unit, onError: (String) -> Unit) {
    val resolver = LocalContext.current.contentResolver
    val open = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) try {
            val value = resolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
                ?: error("无法读取文件")
            onImport(value)
        } catch (e: Exception) { onError("导入失败，输入保留：${e.message}") }
    }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
        if (uri != null) try {
            resolver.openOutputStream(uri)?.bufferedWriter()?.use { it.write(text) }
                ?: error("无法写入文件")
        } catch (e: Exception) { onError("保存失败：${e.message}") }
    }
    Row {
        OutlinedButton(onClick = { open.launch(arrayOf("application/json", "text/plain")) }) { Text("导入 JSON 文件") }
        OutlinedButton(onClick = { save.launch("notebook-backup.json") }) { Text("保存 JSON 文件") }
    }
}
