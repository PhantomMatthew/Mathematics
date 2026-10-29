package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Row
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import java.io.File
import javax.swing.JFileChooser
import javax.swing.filechooser.FileNameExtensionFilter

@Composable
actual fun NotebookFileControls(text: String, onImport: (String) -> Unit, onError: (String) -> Unit) {
    fun chooser() = JFileChooser().apply {
        fileFilter = FileNameExtensionFilter("JSON backup", "json")
    }
    Row {
        OutlinedButton(onClick = {
            try {
                val picker = chooser()
                if (picker.showOpenDialog(null) == JFileChooser.APPROVE_OPTION) onImport(picker.selectedFile.readText())
            } catch (e: Exception) { onError("导入失败，输入保留：${e.message}") }
        }) { Text("导入 JSON 文件") }
        OutlinedButton(onClick = {
            try {
                val picker = chooser().apply { selectedFile = File("notebook-backup.json") }
                if (picker.showSaveDialog(null) == JFileChooser.APPROVE_OPTION) picker.selectedFile.writeText(text)
            } catch (e: Exception) { onError("保存失败：${e.message}") }
        }) { Text("保存 JSON 文件") }
    }
}
