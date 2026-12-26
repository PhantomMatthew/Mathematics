package com.exercitare.shared.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.exercitare.shared.currentEpochSec
import com.exercitare.shared.model.PracticeSource
import com.exercitare.shared.time.UtcTime
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

private data class MnemonicLineUi(val text: String, val meaning: String)

private data class MnemonicContentUi(
    val id: String,
    val title: String,
    val lines: List<MnemonicLineUi>,
    val cautions: List<String>,
    val cards: List<JsonObject>,
    val body: JsonObject,
    val sourceTitle: String,
    val sourceUrl: String,
    val license: String,
    val changeNote: String,
    val generated: Boolean,
)

private fun parseMnemonicContent(json: JsonObject): MnemonicContentUi? {
    val body = json["mnemonic"]?.jsonObject ?: return null
    val title = body["title"]?.jsonPrimitive?.contentOrNull ?: return null
    val lines = body["lines"]?.jsonArray?.mapNotNull { item ->
        val line = item.jsonObject
        val text = line["text"]?.jsonPrimitive?.contentOrNull ?: return@mapNotNull null
        val meaning = line["meaning"]?.jsonPrimitive?.contentOrNull ?: return@mapNotNull null
        MnemonicLineUi(text, meaning)
    }.orEmpty()
    return MnemonicContentUi(
        id = json["id"]?.jsonPrimitive?.contentOrNull.orEmpty(),
        title = title,
        lines = lines,
        cautions = body["cautions"]?.jsonArray?.mapNotNull { it.jsonPrimitive.contentOrNull }.orEmpty(),
        cards = body["recall_cards"]?.jsonArray?.map { it.jsonObject }.orEmpty(),
        body = body,
        sourceTitle = json["source_title"]?.jsonPrimitive?.contentOrNull ?: return null,
        sourceUrl = json["source_url"]?.jsonPrimitive?.contentOrNull.orEmpty(),
        license = json["license"]?.jsonPrimitive?.contentOrNull ?: return null,
        changeNote = json["change_note"]?.jsonPrimitive?.contentOrNull.orEmpty(),
        generated = body["ai_assistance"] != null,
    )
}

@Composable
fun MnemonicSection(state: AppState, pointId: Long) {
    var published by remember { mutableStateOf(listOf<MnemonicContentUi>()) }
    var current by remember { mutableStateOf<MnemonicContentUi?>(null) }
    var strategy by remember { mutableStateOf("rhyme") }
    var strategyExpanded by remember { mutableStateOf(false) }
    var stage by remember { mutableIntStateOf(0) }
    var answer by remember { mutableStateOf("") }
    var showAnswer by remember { mutableStateOf(false) }
    var delayBucket by remember { mutableStateOf("same_day") }
    var preview by remember { mutableStateOf<JsonObject?>(null) }
    var loading by remember { mutableStateOf(true) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }

    val recallScope = rememberCoroutineScope()

    fun select(value: MnemonicContentUi) {
        current = value
        stage = 0
        answer = ""
        showAnswer = false
    }

    suspend fun recordRecall(result: String) {
        val value = current
        if (value == null || value.id.isEmpty()) {
            notice = "先保存草稿，再记录回忆结果"
            return
        }
        try {
            val preferences = state.notebookRequest("/learning/analytics/preferences")
            if (preferences["mnemonic_recalls_enabled"]?.jsonPrimitive?.contentOrNull != "true") {
                notice = "已记录本页自评；未开启助记回忆分析，不上传"
                return
            }
            val response = state.notebookRequest(
                "/learning/mnemonics/recalls", "POST",
                buildJsonObject {
                    put("id", randomUuidV4())
                    put("device_id", state.installationDeviceId)
                    put("consent_revision", preferences["revision"] ?: JsonPrimitive(0))
                    put("content_id", value.id)
                    put("strategy", value.body["strategy"] ?: JsonPrimitive("rhyme"))
                    put("delay_bucket", delayBucket)
                    put("result", result)
                    put("hints_used", stage != 0)
                    put("occurred_at", UtcTime.formatEpochSec(currentEpochSec()))
                },
            )
            notice = if (response["accepted"]?.jsonPrimitive?.contentOrNull == "true") {
                "回忆结果已记录，不影响掌握度"
            } else {
                "本次回忆未重复上传"
            }
        } catch (_: Throwable) {
            notice = "回忆上传失败，学习记录不受影响"
        }
    }

    LaunchedEffect(pointId) {
        loading = true
        error = null
        try {
            val response = state.notebookRequest("/knowledge/content?kind=mnemonic&kp_id=$pointId&scope=published")
            published = response["items"]?.jsonArray?.mapNotNull { parseMnemonicContent(it.jsonObject) }.orEmpty()
            published.firstOrNull()?.let(::select)
        } catch (cause: Throwable) {
            error = cause.message ?: "助记加载失败"
        }
        loading = false
    }

    KnowledgeSection("助记") {
        if (loading) {
            CircularProgressIndicator()
        } else {
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            notice?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
            if (published.isEmpty()) {
                Text("暂无已审核助记，可生成个人草稿后提交独立审核", style = MaterialTheme.typography.bodySmall)
            } else {
                Text("已加载 ${published.size} 条已审核助记", style = MaterialTheme.typography.bodySmall)
                if (published.size > 1) {
                    Row {
                        published.forEach { item ->
                            TextButton(onClick = { select(item) }) { Text(item.title) }
                        }
                    }
                }
            }
            Row {
                TextButton(onClick = { strategyExpanded = true }, enabled = !busy) {
                    val label = mapOf(
                        "rhyme" to "口诀押韵", "chunking" to "分块记忆", "comparison" to "对比辨析",
                        "story" to "故事联想", "association" to "形象联想",
                    )
                    Text(label[strategy] ?: strategy)
                }
                DropdownMenu(expanded = strategyExpanded, onDismissRequest = { strategyExpanded = false }) {
                    listOf("rhyme", "chunking", "comparison", "story", "association").forEach { value ->
                        DropdownMenuItem(text = { Text(value) }, onClick = {
                            strategy = value
                            strategyExpanded = false
                        })
                    }
                }
                TextButton(onClick = {
                    busy = true
                    error = null
                    // Actual work is launched by LaunchedEffect below.
                    preview = buildJsonObject { put("requested", true) }
                    busy = false
                }, enabled = !busy) { Text("生成个人草稿") }
            }
            current?.let { value ->
                Spacer(Modifier.height(8.dp))
                Text(value.title, style = MaterialTheme.typography.titleLarge)
                if (value.generated) Text("AI 辅助生成 · 未经专业审核", style = MaterialTheme.typography.bodySmall)
                val cue = value.cards.firstOrNull()?.get("cue")?.jsonPrimitive?.contentOrNull ?: "先复述这个知识点"
                when (stage) {
                    0 -> {
                        Text("先独立回想：$cue")
                        TextButton(onClick = { stage = 1 }) { Text("需要一点提示") }
                    }
                    1 -> {
                        Text(value.lines.firstOrNull()?.text ?: "先回想定义和适用条件")
                        TextButton(onClick = { stage = 2 }) { Text("展开完整助记") }
                    }
                    2 -> {
                        value.lines.forEach { line ->
                            Text(line.text, style = MaterialTheme.typography.titleMedium)
                            Text(line.meaning)
                        }
                        value.cautions.forEach { Text("注意：$it", style = MaterialTheme.typography.bodySmall) }
                        TextButton(onClick = { stage = 3 }) { Text("遮住并重建") }
                    }
                    else -> {
                        Text(cue)
                        OutlinedTextField(
                            value = answer, onValueChange = { answer = it },
                            label = { Text("写下你的回忆") }, modifier = Modifier.fillMaxWidth(),
                        )
                        TextButton(onClick = { showAnswer = true }) { Text("核对参考答案") }
                        if (showAnswer) {
                            Text("参考答案：${value.cards.firstOrNull()?.get("answer")?.jsonPrimitive?.contentOrNull ?: "请对照原文"}")
                            Text("距离上次回忆")
                            Row {
                                listOf("same_day" to "当天", "1_3_days" to "1–3天", "4_7_days" to "4–7天", "8_plus" to "8天以上").forEach { item ->
                                    TextButton(onClick = { delayBucket = item.first }) {
                                        Text(if (delayBucket == item.first) "• ${item.second}" else item.second)
                                    }
                                }
                            }
                            Row {
                                TextButton(onClick = { recallScope.launch { recordRecall("remembered") } }) { Text("记住了") }
                                TextButton(onClick = { recallScope.launch { recordRecall("fuzzy") } }) { Text("模糊") }
                                TextButton(onClick = { recallScope.launch { recordRecall("forgot") } }) { Text("忘记了") }
                            }
                        }
                    }
                }
                if (value.id.isEmpty()) {
                    TextButton(onClick = {
                        // Save is handled by the same effect used for generation.
                        notice = "正在保存"
                        preview = buildJsonObject { put("save", true) }
                    }, enabled = !busy) { Text("保存为个人草稿") }
                }
                Button(onClick = {
                    state.createPracticeSet(PracticeSource.KP, emptyList(), pointId, 1, null)
                    state.navigate(Screen.Practice)
                }, enabled = !busy) { Text("做一道应用练习") }
            }
        }
    }

    if (preview != null) {
        val isSave = preview!!["save"] != null
        LaunchedEffect(preview) {
            try {
                if (isSave) {
                    val value = current ?: return@LaunchedEffect
                    val result = state.notebookRequest(
                        "/knowledge/content", "POST",
                        buildJsonObject {
                            put("id", randomUuidV4())
                            put("kp_id", pointId)
                            put("kind", "mnemonic")
                            put("mnemonic", value.body)
                            put("source_title", value.sourceTitle)
                            if (value.sourceUrl.isNotEmpty()) put("source_url", value.sourceUrl)
                            put("license", value.license)
                            if (value.changeNote.isNotEmpty()) put("change_note", value.changeNote)
                        },
                    )
                    parseMnemonicContent(result)?.let(::select)
                    notice = "已保存为个人草稿，可提交独立审核"
                    preview = null
                } else if (preview!!["requested"] != null) {
                    preview = state.notebookRequest(
                        "/learning/mnemonics/preview", "POST",
                        buildJsonObject {
                            put("kp_id", pointId)
                            put("strategy", strategy)
                        },
                    )
                }
            } catch (cause: Throwable) {
                error = cause.message ?: "操作失败"
                preview = null
            }
        }
    }

    if (preview != null && preview!!["requested"] == null && preview!!["save"] == null && preview!!["generate"] == null) {
        AlertDialog(
            onDismissRequest = { preview = null },
            title = { Text("确认发送给模型") },
            text = {
                Column {
                    Text("Provider：${preview!!["provider"]?.jsonPrimitive?.contentOrNull.orEmpty()}")
                    Text("模型：${preview!!["model"]?.jsonPrimitive?.contentOrNull.orEmpty()}")
                    Text("仅发送预览中的知识点上下文，请确认其中没有个人敏感信息。")
                    Text(preview!!["messages"].toString(), style = MaterialTheme.typography.bodySmall)
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    val token = preview!!["preview_token"]
                    preview = null
                    busy = true
                    // Generation is executed in a separate effect to keep consent explicit.
                    preview = buildJsonObject {
                        put("generate", true)
                        put("preview_token", token ?: JsonPrimitive(""))
                    }
                }) { Text("确认生成") }
            },
            dismissButton = { TextButton(onClick = { preview = null }) { Text("取消") } },
        )
    }

    if (preview?.get("generate") != null) {
        LaunchedEffect(preview) {
            try {
                val result = state.notebookRequest(
                    "/learning/mnemonics/generate", "POST",
                    buildJsonObject {
                        put("kp_id", pointId)
                        put("strategy", strategy)
                        put("request_id", randomUuidV4())
                        put("preview_token", preview!!["preview_token"] ?: JsonPrimitive(""))
                        put("external_consent", true)
                    },
                )
                result["contribution"]?.jsonObject?.let { parseMnemonicContent(it) }?.let(::select)
                preview = null
            } catch (cause: Throwable) {
                error = cause.message ?: "生成失败"
                preview = null
            }
            busy = false
        }
    }
}
