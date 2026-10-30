package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.model.Mistake
import kotlinx.coroutines.launch
import kotlinx.serialization.json.*
import kotlin.io.encoding.Base64
import kotlin.io.encoding.ExperimentalEncodingApi

@Composable
expect fun SheetImagePicker(enabled: Boolean, onPick: (ByteArray, String) -> Unit, onError: (String) -> Unit)

@Composable
expect fun SheetImagePreview(bytes: ByteArray, rotation: Int)

internal data class SheetCrop(
    val id: String = randomUuidV4(),
    val x: String = "0", val y: String = "0", val width: String = "1", val height: String = "1",
    val image: ByteArray? = null, val confidence: Double = 0.0, val selected: Boolean = true,
    val imported: Mistake? = null,
) {
    fun coordinates(): JsonObject = buildJsonObject {
        for ((key, text) in listOf("x" to x, "y" to y, "width" to width, "height" to height)) {
            val number = text.toDouble()
            require(number.isFinite() && number in 0.0..1.0) { "坐标比例必须为 0–1" }
            put(key, number)
        }
    }
}

@OptIn(ExperimentalEncodingApi::class)
@Composable
fun SheetImportScreen(state: AppState, onReview: (com.mathmistake.shared.model.Mistake) -> Unit = { state.resumeSheetMistake(it) }) {
    var original by remember { mutableStateOf<ByteArray?>(null) }
    var extension by remember { mutableStateOf("jpg") }
    val regions = remember { mutableStateListOf<SheetCrop>() }
    var rotation by remember { mutableStateOf(0) }
    var deskew by remember { mutableStateOf(0f) }
    var subject by remember { mutableStateOf("") }
    var current by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var warnings by remember { mutableStateOf(emptyList<String>()) }
    var confirming by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val hasImported = regions.any { it.imported != null }
    fun run(action: suspend () -> Unit) {
        if (busy) return
        busy = true; error = null
        scope.launch {
            try { action() } catch (e: Exception) { error = "在线操作失败，原图与输入保留，请联网后重试：${e.message}" }
            finally { busy = false }
        }
    }
    fun segment(auto: Boolean) = run {
        val image = original ?: kotlin.error("请选择原图")
        val response = state.notebookRequest("/captures/segment", "POST", buildJsonObject {
            put("image_base64", Base64.encode(image)); put("rotation", rotation)
            put("deskew_degrees", deskew); put("auto_split", auto)
            put("regions", JsonArray(if (auto) emptyList() else regions.map { it.coordinates() }))
        })
        val updated = (response["regions"] as? JsonArray).orEmpty().map { row ->
            val item = row.jsonObject
            SheetCrop(x = item["x"].toString(), y = item["y"].toString(),
                width = item["width"].toString(), height = item["height"].toString(),
                image = (item["image_base64"] as? JsonPrimitive)?.content?.let { Base64.decode(it) },
                confidence = (item["confidence"] as? JsonPrimitive)?.doubleOrNull ?: 0.0)
        }
        regions.clear(); regions.addAll(updated); current = true
        warnings = (response["warnings"] as? JsonArray).orEmpty().map { it.jsonPrimitive.content }
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("整页试卷导入", style = MaterialTheme.typography.titleLarge)
        Text("在线几何裁切，不加入离线上传队列。空白建议不理解题意，请人工核对所有选区，保留页面直到完成。")
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        SheetImagePicker(!busy && !hasImported, { bytes, ext ->
            original = bytes; extension = ext; regions.clear(); current = false
            rotation = 0; deskew = 0f; warnings = emptyList(); error = null
        }, { error = it })
        original?.let { bytes ->
            SheetImagePreview(bytes, rotation)
            OutlinedButton(onClick = { rotation = (rotation + 90) % 360; current = false }, enabled = !busy && !hasImported) {
                Text("顺时针旋转 90°（当前 $rotation°）")
            }
            Text("纠斜 $deskew°（−15 到 15）")
            Slider(value = deskew, onValueChange = { deskew = it; current = false },
                valueRange = -15f..15f, steps = 59, enabled = !busy && !hasImported)
            OutlinedButton(onClick = { segment(true) }, enabled = !busy && !hasImported) { Text("按空白建议选区 / 重试") }
            OutlinedButton(onClick = { regions.add(SheetCrop()); current = false }, enabled = !busy && !hasImported) { Text("添加人工选区") }
            Text("坐标是旋转 / 纠斜后整页比例 0–1，x/y 是左上角。修改后请重新生成预览。")
        }
        for (index in regions.indices) {
            val region = regions[index]
            Card {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row {
                        Checkbox(region.selected, { regions[index] = region.copy(selected = it) }, enabled = !busy && region.imported == null)
                        Text("选区 ${index + 1}")
                    }
                    region.image?.let { SheetImagePreview(it, 0) }
                    if (region.confidence < 0.8) Text("低置信度几何建议，可能裁断题目，请人工调整。不是识别准确率。")
                    for ((key, value) in listOf("x" to region.x, "y" to region.y, "width" to region.width, "height" to region.height)) {
                        OutlinedTextField(value, { text ->
                            regions[index] = when (key) {
                                "x" -> regions[index].copy(x = text)
                                "y" -> regions[index].copy(y = text)
                                "width" -> regions[index].copy(width = text)
                                else -> regions[index].copy(height = text)
                            }; current = false
                        }, label = { Text("$key（0–1）") }, enabled = !busy && !hasImported)
                    }
                    region.imported?.let { mistake ->
                        OutlinedButton(onClick = { onReview(mistake) }) { Text("已导入：原有 OCR 编辑与确认") }
                    }
                }
            }
        }
        for (warning in warnings) Text("提醒：$warning")
        OutlinedButton(onClick = { segment(false) }, enabled = !busy && !hasImported && regions.isNotEmpty()) { Text("按人工选区重新生成裁切预览") }
        OutlinedTextField(subject, { subject = it }, label = { Text("学科 ID（与原有目录一致）") })
        Button(onClick = { confirming = true }, enabled = !busy && current && regions.any { it.selected }) {
            Text("确认选择并导入 / 重试（完成 ${regions.count { it.imported != null }}）")
        }
        Text("每题图片顺序：裁切图、整页原图。请在原有 OCR 编辑页核对后确认。")
    }
    if (confirming) AlertDialog(
        onDismissRequest = { confirming = false }, title = { Text("确认裁切选择") },
        text = { Text("将导入 ${regions.count { it.selected }} 个选区，每题保留原图。这是几何裁切，不是语义分题或识别准确率。请确认题目完整。") },
        confirmButton = {
            TextButton(onClick = {
                confirming = false
                run {
                    val image = original ?: kotlin.error("请选择原图")
                    val subjectId = subject.trim().toInt()
                    for (index in regions.indices) {
                        val region = regions[index]
                        if (!region.selected || region.imported != null) continue
                        val crop = region.image ?: kotlin.error("请重新生成预览")
                        val mistake = state.captureSheetMistake(region.id, crop, image, extension, subjectId)
                        regions[index] = region.copy(imported = mistake)
                    }
                }
            }) { Text("确认导入") }
        },
        dismissButton = { TextButton(onClick = { confirming = false }) { Text("取消") } },
    )
}
