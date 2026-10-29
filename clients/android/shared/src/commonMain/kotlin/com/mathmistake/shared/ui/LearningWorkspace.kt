package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.currentEpochSec
import com.mathmistake.shared.time.UtcTime
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import kotlinx.serialization.json.*
import kotlin.io.encoding.Base64
import kotlin.io.encoding.ExperimentalEncodingApi
import io.ktor.http.encodeURLParameter

private fun JsonElement?.learningText() = (this as? JsonPrimitive)?.contentOrNull.orEmpty()
private fun JsonElement?.learningRows() = (this as? JsonArray)?.mapNotNull { it as? JsonObject }.orEmpty()
private fun learningSafe(value: JsonElement, hideAnswers: Boolean): JsonElement = when {
    !hideAnswers -> value
    value is JsonObject -> JsonObject(value.filterKeys { it != "practice_answer" }.mapValues { learningSafe(it.value, true) })
    value is JsonArray -> JsonArray(value.map { learningSafe(it, true) })
    else -> value
}

@Composable
@OptIn(ExperimentalEncodingApi::class)
fun LearningWorkspace(state: AppState, store: LearningStore, mistakeId: String?, onBack: () -> Unit) {
    val key = "learning:${mistakeId ?: "all"}"
    val fields = remember { mutableStateMapOf<String, String>().apply {
        store.drafts[key]?.fields?.forEach { (k, v) -> put(k, v.learningText()) }
        putIfAbsent("mistake_id", mistakeId.orEmpty())
    } }
    var tab by remember { mutableStateOf(fields["_tab"] ?: "papers") }
    var count by remember { mutableStateOf(fields["_count"]?.toIntOrNull() ?: 1) }
    var data by remember { mutableStateOf(JsonObject(emptyMap())) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var revealed by remember { mutableStateOf(false) }
    var revision by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    fun v(k: String, fallback: String = "") = fields[k] ?: fallback
    fun id(k: String) = fields.getOrPut(k) { randomUuidV4() }
    fun number(k: String, fallback: String = "0") = v(k, fallback).toDouble().also { require(it.isFinite()) }
    fun flag(k: String, fallback: Boolean = false) = v(k, "$fallback") == "true"
    fun save() {
        store.saveDraft(key, buildJsonObject {
            fields.forEach { (k, value) -> put(k, value) }; put("_tab", tab); put("_count", count.toString())
        })
    }
    suspend fun replay() {
        store.prepareAutomaticRetry()
        store.replay(limit = 3, sameAccount = { state.notebookScope() == store.scope },
            send = { p, m, b -> state.notebookRequest(p, m, b, store.scope) })
    }
    fun run(action: suspend () -> Unit) {
        if (busy) return
        busy = true; error = null
        scope.launch {
            try { action() } catch (e: Exception) { error = "输入与待发送保留：${e.message}" }
            finally { busy = false; revision++ }
        }
    }
    suspend fun load(path: String) {
        check(state.notebookScope() == store.scope) { "账号已改变，请重新打开" }
        data = state.notebookRequest(path, expectedScope = store.scope); revealed = false
    }
    suspend fun write(path: String, body: JsonObject, method: String = "POST") {
        save()
        val mutation = store.enqueue(key, path, method, body)
        val response = store.replay(limit = 20, sameAccount = { state.notebookScope() == store.scope },
            send = { p, m, b -> state.notebookRequest(p, m, b, store.scope) })
        check(store.pending.none { it.id == mutation }) { "请求已保留；请先处理前序失败/冲突" }
        data = response ?: JsonObject(emptyMap())
        when {
            path.startsWith("/learning/papers") -> {
                fields["paper_edit_id"] = data["id"].learningText().ifEmpty { v("paper_edit_id") }
                fields["paper_base"] = data["updated_at"].learningText().ifEmpty { v("paper_base") }
                fields.remove("paper_new_id")
            }
            path == "/learning/works" -> {
                fields["work_id"] = data["id"].learningText().ifEmpty { v("work_new_id") }
                fields.remove("work_new_id"); fields.keys.filter { it.startsWith("step_") }.forEach { fields.remove(it) }
            }
            path.endsWith("/feedback") -> fields.remove("feedback_id")
            path.endsWith("/review-requests") -> fields.remove("request_id")
            path == "/learning/checks" -> {
                fields["check_id"] = data["id"].learningText().ifEmpty { v("check_new_id") }; fields.remove("check_new_id")
            }
            path.startsWith("/learning/materials") -> {
                fields["material_edit_id"] = data["id"].learningText().ifEmpty { v("material_edit_id") }
                fields["material_base"] = data["updated_at"].learningText().ifEmpty { v("material_base") }
                fields.remove("material_new_id")
                if (data.containsKey("completed")) fields["material_completed"] = (data["completed"] == JsonPrimitive(true)).toString()
                else if (path.endsWith("/complete")) fields["material_completed"] = "true"
            }
        }
        save()
    }
    suspend fun openPaper(paper: String) {
        load("/learning/papers/$paper")
        fields["paper_edit_id"] = paper; fields["paper_base"] = data["updated_at"].learningText()
        fields["paper_images"] = data["images"]?.toString() ?: "[]"
        listOf("name", "subject_id", "kind", "occurred_on", "source_title", "materials").forEach {
            fields["paper_$it"] = data[it].learningText()
        }
        val questions = data["questions"].learningRows(); count = questions.size
        questions.forEachIndexed { i, q ->
            fields["q${i}_images"] = q["images"]?.toString() ?: "[]"
            listOf("id", "number", "stem_text", "material", "max_score", "earned_score", "answer",
                "analysis", "original_location", "omitted", "mistake_id").forEach { k ->
                fields["q${i}_$k"] = q[k].learningText()
            }
        }
        save()
    }
    suspend fun openMaterial(material: String) {
        load("/learning/materials/$material")
        fields["material_edit_id"] = material; fields["material_base"] = data["updated_at"].learningText()
        listOf("kp_id", "title", "explanation", "worked_example", "practice_prompt", "practice_answer", "source_title", "completed").forEach {
            fields["material_$it"] = data[it].learningText()
        }; save()
    }
    @Composable fun Input(k: String, label: String, fallback: String = "", lines: Int = 1) {
        OutlinedTextField(v(k, fallback), onValueChange = {
            fields[k] = it
            try { save() } catch (e: Exception) { error = "草稿保存失败：${e.message}" }
        }, label = { Text(label) }, modifier = Modifier.fillMaxWidth(), minLines = lines, enabled = !busy)
    }
    @Composable fun Action(label: String, action: suspend () -> Unit) {
        OutlinedButton(onClick = { run(action) }, enabled = !busy) { Text(label) }
    }
    @Composable fun Choice(k: String, label: String, options: List<String>, fallback: String) {
        Text(label)
        options.forEach { option ->
            Row { RadioButton(v(k, fallback) == option, {
                fields[k] = option; try { save() } catch (e: Exception) { error = e.message }
            }); Text(option) }
        }
    }
    @Composable fun Toggle(k: String, label: String, fallback: Boolean = false) {
        Row { Checkbox(flag(k, fallback), {
            fields[k] = "$it"; try { save() } catch (e: Exception) { error = e.message }
        }); Text(label) }
    }
    LaunchedEffect(Unit) { run { replay() } }
    LaunchedEffect(Unit) {
        while (true) {
            delay(30_000)
            if (!busy && store.pending.isNotEmpty()) run { replay() }
        }
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text("整卷 · 过程 · 检查 · 学习", style = MaterialTheme.typography.titleLarge)
        Text("持久本机草稿与独立 REST 待发送队列。仅当前账号与环境可发送；服务端备份不包含本机草稿。")
        Action("返回笔记工作区") { save(); onBack() }
        for ((keyTab, label) in listOf("papers" to "整卷/作业", "works" to "分步与反馈", "checks" to "迁移/延迟", "materials" to "补救与学习材料")) {
            Action(label) { tab = keyTab; data = JsonObject(emptyMap()); revealed = false; save() }
        }
        if (busy) { LinearProgressIndicator(Modifier.fillMaxWidth()); Text("sending / 正在处理；未确认请求保留在本机") }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        Action("明确保存草稿") { save() }
        Action("丢弃当前学习草稿（不删除待发送历史）") {
            store.discardDraft(key); fields.clear(); fields["mistake_id"] = mistakeId.orEmpty()
            count = 1; data = JsonObject(emptyMap())
        }
        Action("重试待发送（冲突请丢弃旧请求、读取后手动合并）") {
            store.pending.forEach { store.retry(it.id) }; replay()
        }
        key(revision) {
            store.pending.forEach { item ->
                Text("${item.state} · ${item.path}\n${item.error.orEmpty()}")
                Action("丢弃待发送 ${item.id}") { store.discard(item.id) }
            }
        }
        when (tab) {
            "papers" -> {
                Text("正确题与漏答题均保留，不自动生成错题")
                Action("读取整卷 / 作业列表") { load("/learning/papers") }
                data["items"].learningRows().forEach { item ->
                    Action("打开 ${item["name"].learningText()} · ${item["occurred_on"].learningText()}") { openPaper(item["id"].learningText()) }
                }
                Input("paper_name", "整卷 / 作业名称"); Input("paper_subject_id", "学科 ID", "1")
                Choice("paper_kind", "类型", listOf("homework", "exam"), "homework")
                Input("paper_occurred_on", "日期 YYYY-MM-DD", UtcTime.formatEpochSec(currentEpochSec()).take(10))
                Input("paper_source_title", "来源"); Input("paper_materials", "全卷共享材料", lines = 3)
                Text("共 $count 题 · 未录入题干 ${(0 until count).count { v("q${it}_stem_text").isEmpty() }} · 未登记得分 ${(0 until count).count { v("q${it}_earned_score").isEmpty() }}")
                repeat(count) { i ->
                    Text("第 ${i + 1} 题")
                    Input("q${i}_number", "题号", "${i + 1}")
                    Input("q${i}_stem_text", "题干", lines = 3); Input("q${i}_material", "本题材料", lines = 2)
                    Input("q${i}_max_score", "满分", "0"); Input("q${i}_earned_score", "得分（空白=尚未评分）")
                    Input("q${i}_answer", "原作答 / 正确题作答", lines = 2); Input("q${i}_analysis", "分析", lines = 2)
                    Input("q${i}_original_location", "原卷位置"); Input("q${i}_mistake_id", "关联本人错题 UUID（可空）")
                    Toggle("q${i}_omitted", "此题漏答")
                }
                Action("添加一题") { count++; save() }
                Action("保存整卷 / 更新当前版本（可离线待发送）") {
                    val edit = v("paper_edit_id")
                    val body = buildJsonObject {
                        put("id", if (edit.isEmpty()) id("paper_new_id") else edit)
                        put("name", v("paper_name")); put("subject_id", v("paper_subject_id", "1").toLong())
                        put("kind", v("paper_kind", "homework"))
                        put("occurred_on", v("paper_occurred_on", UtcTime.formatEpochSec(currentEpochSec()).take(10)))
                        put("source_title", v("paper_source_title")); put("materials", v("paper_materials"))
                        put("images", Json.parseToJsonElement(v("paper_images", "[]")))
                        put("questions", JsonArray((0 until count).map { i -> buildJsonObject {
                            val p = "q${i}_"
                            put("id", id(p + "id")); put("number", v(p + "number", "${i + 1}"))
                            listOf("stem_text", "material", "answer", "analysis", "original_location").forEach { put(it, v(p + it)) }
                            put("images", Json.parseToJsonElement(v(p + "images", "[]"))); put("max_score", number(p + "max_score"))
                            put("earned_score", if (v(p + "earned_score").isEmpty()) JsonNull else JsonPrimitive(number(p + "earned_score")))
                            put("omitted", flag(p + "omitted"))
                            if (v(p + "mistake_id").isNotEmpty()) put("mistake_id", v(p + "mistake_id"))
                        } }))
                        if (edit.isNotEmpty()) put("base_updated_at", v("paper_base"))
                    }
                    write("/learning/papers" + if (edit.isEmpty()) "" else "/$edit", body, if (edit.isEmpty()) "POST" else "PUT")
                }
                Action("新建另一份整卷（保留本页输入）") {
                    fields.remove("paper_edit_id"); fields.remove("paper_new_id")
                    repeat(count) { fields.remove("q${it}_id") }; save()
                }
            }
            "works" -> {
                Action("开始下一次作答（保留待发送历史）") {
                    fields.remove("work_new_id"); fields.keys.filter { it.startsWith("step_") }.forEach { fields.remove(it) }; save()
                }
                Input("mistake_id", "错题 UUID（详情自动填入）"); Input("work_paper", "或整卷 UUID"); Input("work_question", "整卷题目 UUID")
                Input("work_answer", "本次最终作答", lines = 3)
                Choice("work_status", "猜对也选 guessed；不会选 unable", listOf("answered", "guessed", "uncertain", "unable", "slow"), "uncertain")
                Input("work_confidence", "信心 0–100", "0"); Input("work_duration", "耗时秒 0–86400", "0")
                Toggle("work_independent", "独立作答", true); Toggle("work_hints", "使用提示")
                Input("work_steps", "过程（每行一步）", lines = 5)
                Input("work_images", "已上传图片对象引用（每行对应一步，可空；不是 OCR）", lines = 2)
                Input("work_upload_step", "为第几步添加图片", "1")
                Text("选择步骤图片（复制到本机草稿，≤5 MB；不是 OCR）")
                SheetImagePicker(!busy, { bytes, ext ->
                    try {
                        require(bytes.isNotEmpty() && bytes.size <= 5 * 1024 * 1024) { "图片不能超过 5 MB" }
                        fields["work_upload_base64"] = Base64.encode(bytes); fields["work_upload_ext"] = ext; save()
                    } catch (e: Exception) { error = e.message }
                }, { error = it })
                if (v("work_upload_base64").isNotEmpty()) {
                    Text("图片已复制到本机草稿；二进制不会自动进入待发送队列。")
                    Action("明确上传选择图片 / 在线重试") {
                        val step = v("work_upload_step", "1").toInt() - 1
                        require(step in 0..99) { "步骤范围 1–100" }
                        val objectKey = state.uploadLearningImage(Base64.decode(v("work_upload_base64")), v("work_upload_ext"), store.scope)
                        val images = v("work_images").lines().toMutableList()
                        while (images.size <= step) images.add("")
                        images[step] = objectKey; fields["work_images"] = images.joinToString("\n")
                        fields.remove("work_upload_base64"); save()
                    }
                }
                Action("追加不可变作答历史") {
                    write("/learning/works", buildJsonObject {
                        put("id", id("work_new_id")); put("answer", v("work_answer")); put("status", v("work_status", "uncertain"))
                        if (v("work_paper").isEmpty()) put("mistake_id", v("mistake_id"))
                        else { put("paper_id", v("work_paper")); put("question_id", v("work_question")) }
                        put("confidence", v("work_confidence", "0").toInt()); put("duration_seconds", v("work_duration", "0").toInt())
                        put("independent", flag("work_independent", true)); put("hints_used", flag("work_hints"))
                        val images = v("work_images").lines()
                        val lines = v("work_steps").lines()
                        put("steps", JsonArray((0 until maxOf(lines.size, images.size)).mapNotNull { i ->
                            val line = lines.getOrNull(i).orEmpty()
                            if (line.isBlank() && images.getOrNull(i).isNullOrBlank()) return@mapNotNull null
                            buildJsonObject {
                            put("id", id("step_$i")); put("text", line)
                            put("images", JsonArray(images.getOrNull(i)?.takeIf { it.isNotBlank() }?.let { listOf(JsonPrimitive(it)) }.orEmpty()))
                        } }))
                    })
                }
                Action("读取作答历史") { load("/learning/works" + if (v("mistake_id").isEmpty()) "" else "?mistake_id=${v("mistake_id")}") }
                data["items"].learningRows().forEach { item ->
                    Action("打开 ${item["status"].learningText()} · ${item["created_at"].learningText()}") {
                        fields["work_id"] = item["id"].learningText(); load("/learning/works/${v("work_id")}"); save()
                    }
                }
                Input("work_id", "作答 UUID"); Action("打开作答与逐步反馈") { load("/learning/works/${v("work_id")}") }
                data["steps"].learningRows().forEach { step ->
                    Text("步骤：${step["text"].learningText()}\n图片：${step["images"]}")
                    Action("为此步骤添加本人反馈") { fields["step_id"] = step["id"].learningText(); save() }
                }
                data["feedback"].learningRows().forEach { item ->
                    Text("反馈：${item["comment"].learningText()} · 来源 ${item["source"].learningText()} · 已认证 ${item["verified"].learningText()}")
                }
                data["review_requests"].learningRows().forEach { item ->
                    Text("复核记录：${item["reason"].learningText()} · ${item["action"].learningText()} · ${item["resolution"].learningText()}（本人记录）")
                    if (item["action"].learningText() == "request" && data["review_requests"].learningRows().none {
                        it["request_id"] == item["request_id"] && it["action"].learningText() == "resolve"
                    }) Action("准备记录此复核的解决说明") {
                        fields["review_request_id"] = item["request_id"].learningText(); fields["review_action"] = "resolve"; save()
                    }
                }
                Text("本人逐步自评不是教师确认。复核仅请求，不表示已答复或有外部教师接收。")
                Input("step_id", "步骤 UUID（从历史复制）"); Input("feedback_comment", "自评说明", lines = 2)
                Action("开始新的逐步反馈（保留待发送历史）") { fields.remove("feedback_id"); save() }
                Choice("feedback_correct", "本步是否正确", listOf("unknown", "true", "false"), "unknown")
                Input("feedback_earned", "得分（可空）"); Input("feedback_max", "满分（可空）")
                Action("追加本人逐步反馈") {
                    write("/learning/works/${v("work_id")}/feedback", buildJsonObject {
                        put("feedback_id", id("feedback_id")); put("step_id", v("step_id")); put("comment", v("feedback_comment"))
                        put("is_correct", if (v("feedback_correct", "unknown") == "unknown") JsonNull else JsonPrimitive(flag("feedback_correct")))
                        put("earned_score", if (v("feedback_earned").isEmpty()) JsonNull else JsonPrimitive(number("feedback_earned")))
                        put("max_score", if (v("feedback_max").isEmpty()) JsonNull else JsonPrimitive(number("feedback_max")))
                        put("source", "self_reported")
                    })
                }
                Input("review_reason", "复核原因", lines = 2); Input("review_feedback", "反馈 UUID（可空）")
                Action("开始新的复核请求（保留待发送历史）") {
                    fields.remove("request_id"); fields.remove("review_request_id"); fields["review_action"] = "request"; save()
                }
                Choice("review_action", "请求 / 本人解决记录", listOf("request", "resolve"), "request")
                Input("review_request_id", "解决已有请求 UUID（新请求留空）"); Input("review_resolution", "解决说明")
                Action("记录复核请求 / 解决") {
                    write("/learning/works/${v("work_id")}/review-requests", buildJsonObject {
                        put("request_id", v("review_request_id").ifEmpty { id("request_id") })
                        put("reason", v("review_reason")); put("action", v("review_action", "request"))
                        put("resolution", v("review_resolution"))
                        if (v("review_feedback").isNotEmpty()) put("feedback_id", v("review_feedback"))
                    })
                }
            }
            "checks" -> {
                Input("mistake_id", "原错题 UUID")
                Choice("check_kind", "迁移 / 延迟检查", listOf("transfer", "delayed"), "transfer")
                Input("check_delay", "延迟天数 1–30", "7")
                Text("仅使用未见过的已审核新变式。题池为空时服务端请求新题；generating 请稍后刷新，failed 会显示失败。延迟检查到期前不展示题目。")
                Text("混合自测：从不同原错题的检查中逐题打开；保留 transfer / delayed 区分。")
                Action("安排检查") { write("/learning/checks", buildJsonObject {
                    put("id", id("check_new_id")); put("mistake_id", v("mistake_id"))
                    put("kind", v("check_kind", "transfer")); put("delay_days", v("check_delay", "7").toInt())
                }) }
                Action("读取检查列表") { load("/learning/checks") }
                data["items"].learningRows().forEach { item ->
                    Action("${item["kind"].learningText()} · ${item["status"].learningText()} · 原题 ${item["mistake_id"].learningText()} · 到期 ${item["available_at"].learningText()}") {
                        fields["check_id"] = item["id"].learningText(); load("/learning/checks/${v("check_id")}"); save()
                    }
                }
                Input("check_id", "检查 UUID")
                Action("刷新当前检查的生成状态（同一 UUID，不新建）") { load("/learning/checks/${v("check_id")}") }
                if (data["status"].learningText() == "generating") Text("正在生成新检查题，请稍后点击下方刷新。")
                if (data["status"].learningText() == "generation_failed") Text("生成失败：${data["message"].learningText()}")
                (data["problem"] as? JsonObject)?.let { problem ->
                    Text(problem["stem_text"].learningText().ifEmpty { problem["stem_latex"].learningText() })
                    Text(problem["options"]?.toString().orEmpty())
                }
                Action("读取检查题目（不揭晓）") { load("/learning/checks/${v("check_id")}") }
                Input("check_answer", "本次作答", lines = 3); Toggle("check_independent", "独立完成", true); Toggle("check_hints", "使用提示")
                Choice("check_correct", "自由文本自评（非认证）", listOf("unknown", "true", "false"), "unknown")
                Action("提交检查") {
                    check(data["id"].learningText() == v("check_id") && data["status"].learningText() == "ready") {
                        "请先刷新并打开已就绪检查；生成中或未到期不可开始"
                    }
                    write("/learning/checks/${v("check_id")}/submit", buildJsonObject {
                    put("submission_id", id("submission_id:${v("check_id")}")); put("answer", v("check_answer"))
                    put("independent", flag("check_independent", true)); put("hints_used", flag("check_hints"))
                    put("self_correct", if (v("check_correct", "unknown") == "unknown") JsonNull else JsonPrimitive(flag("check_correct")))
                }) }
                Action("明确揭晓答案（失去独立证据资格）") {
                    check(state.notebookScope() == store.scope)
                    data = state.notebookRequest("/learning/checks/${v("check_id")}/reveal", "POST", JsonObject(emptyMap()), store.scope)
                }
                Action("读取原题学习证据") { load("/mistakes/${v("mistake_id")}/evidence") }
                Text("客观选项自动核对；自由文本为本人自评或待复核，不自动改变掌握度。")
            }
            "materials" -> {
                Input("mistake_id", "原错题 UUID")
                Action("读取已确认知识点与已审核前置知识") { load("/mistakes/${v("mistake_id")}/remediation") }
                Text("只显示实际可用解释，不编造缺失课程。个人材料不等于教师审核，完成不代表掌握。")
                data["knowledge_points"].learningRows().forEach { kp ->
                    Text("${kp["name"].learningText()}\n${kp["summary"].learningText()}\n${kp["detail"].learningText()}")
                    kp["prerequisites"].learningRows().forEach { pre ->
                        Text("先修：${pre["name"].learningText()}\n${pre["summary"].learningText()}\n${pre["detail"].learningText()}")
                    }
                    kp["materials"].learningRows().forEach { material ->
                        Action("学习材料：${material["title"].learningText()}") { openMaterial(material["id"].learningText()) }
                    }
                }
                Action("读取个人补充材料") { load("/learning/materials") }
                data["items"].learningRows().forEach { item ->
                    Action("${item["title"].learningText()} · 完成 ${item["completed"].learningText()}") { openMaterial(item["id"].learningText()) }
                }
                Input("material_kp_id", "知识点 ID"); Input("material_title", "个人材料标题")
                Input("material_explanation", "解释", lines = 3); Input("material_worked_example", "例题讲解", lines = 3)
                Input("material_practice_prompt", "短练习", lines = 3)
                if (revealed) Input("material_practice_answer", "练习答案", lines = 3)
                else Action("显示 / 编辑练习答案") { revealed = true }
                Input("material_source_title", "个人材料来源")
                Action("保存个人补充材料") {
                    val edit = v("material_edit_id")
                    write("/learning/materials" + if (edit.isEmpty()) "" else "/$edit", buildJsonObject {
                        put("id", if (edit.isEmpty()) id("material_new_id") else edit); put("kp_id", v("material_kp_id").toLong())
                        listOf("title", "explanation", "worked_example", "practice_prompt", "practice_answer", "source_title").forEach {
                            put(it, v("material_$it"))
                        }
                        put("provenance", "personal_note"); put("completed", flag("material_completed"))
                        if (edit.isNotEmpty()) put("base_updated_at", v("material_base"))
                    }, if (edit.isEmpty()) "POST" else "PUT")
                }
                Action("标记已完成（不改变掌握度）") { write("/learning/materials/${v("material_edit_id")}/complete", JsonObject(emptyMap())) }
                Action("新建另一份个人材料") { fields.remove("material_edit_id"); fields["material_completed"] = "false"; save() }
                Action("回到原错题检查") { tab = "checks"; save() }
            }
        }
        if (data.isNotEmpty()) {
            data["next_cursor"].learningText().takeIf { it.isNotEmpty() }?.let { cursor ->
                Action("读取列表下一页") {
                    load("/learning/$tab?cursor=${cursor.encodeURLParameter()}" +
                        if (tab == "works" && v("mistake_id").isNotEmpty()) "&mistake_id=${v("mistake_id").encodeURLParameter()}" else "")
                }
            }
            HorizontalDivider()
            Text("服务端记录 / 评分来源 / 缺题与证据明细（不推断认证）")
            SelectionContainer { Text(Json { prettyPrint = true }.encodeToString(JsonElement.serializer(), learningSafe(data, tab == "materials" && !revealed))) }
        }
    }
}
