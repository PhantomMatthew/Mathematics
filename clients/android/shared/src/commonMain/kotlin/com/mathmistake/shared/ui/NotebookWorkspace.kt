package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import kotlinx.serialization.json.*

internal val dossierKeys = listOf("term", "chapter", "source_title", "question_number",
    "correct_answer", "correction_note", "personal_note")
internal fun notebookFilters(fields: Map<String, String>): JsonObject = buildJsonObject {
    for (key in listOf("subject_id")) {
        fields[key]?.trim()?.takeIf { it.isNotEmpty() }?.let { put(key, it.toLong()) }
    }
    fields["kp_id"]?.trim()?.takeIf { it.isNotEmpty() }?.let {
        put("kp_ids", JsonArray(it.split(",").map { id -> JsonPrimitive(id.trim().toLong()) }))
    }
    fields["mastery"]?.trim()?.takeIf { it.isNotEmpty() }?.let {
        require(it in listOf("UNMASTERED", "REVIEWING", "MASTERED")) { "掌握度请输入 UNMASTERED / REVIEWING / MASTERED" }
        put("mastery", it)
    }
    fields["q"]?.trim()?.takeIf { it.isNotEmpty() }?.let { put("q", it) }
    fields["tag_ids"]?.trim()?.takeIf { it.isNotEmpty() }?.let {
        put("tag_ids", JsonArray(it.split(",").map { id -> JsonPrimitive(id.trim()) }))
    }
    fields["archived"]?.trim()?.takeIf { it.isNotEmpty() }?.let {
        require(it in listOf("exclude", "include", "only")) { "归档筛选请输入 exclude / include / only" }
        put("archived", it)
    }
    fields["causes"]?.trim()?.takeIf { it.isNotEmpty() }?.let {
        put("causes", JsonArray(it.split(",").map { code -> JsonPrimitive(code.trim()) }))
    }
}
private fun JsonElement?.obj(): JsonObject = this as? JsonObject ?: JsonObject(emptyMap())
private fun JsonElement?.rows(): List<JsonObject> = (this as? JsonArray)?.mapNotNull { it as? JsonObject } ?: emptyList()
private fun JsonElement?.text(): String = (this as? JsonPrimitive)?.contentOrNull ?: ""
private fun JsonObject.items() = this["items"].rows()
private val notebookJson = Json { prettyPrint = true }
private fun JsonElement.pretty() = notebookJson.encodeToString(JsonElement.serializer(), this)

@Composable
expect fun NotebookFileControls(text: String, onImport: (String) -> Unit, onError: (String) -> Unit)

@Composable
fun NotebookWorkspace(state: AppState, initialPlanId: String? = null, initialMistakeId: String? = null, onBack: (() -> Unit)? = null, initialSection: String? = null) {
    var mistakeId by remember { mutableStateOf(initialMistakeId ?: state.notebookMistakeId) }
    var section by remember { mutableStateOf(initialSection ?: if (initialPlanId != null) "plans" else if (mistakeId == null) "notebooks" else "record") }
    var notebookId by remember { mutableStateOf<String?>(null) }
    var planId by remember { mutableStateOf(initialPlanId) }
    var data by remember { mutableStateOf(JsonObject(emptyMap())) }
    var attempts by remember { mutableStateOf(emptyList<JsonObject>()) }
    var duplicates by remember { mutableStateOf(emptyList<JsonObject>()) }
    var membershipBooks by remember { mutableStateOf(emptyList<JsonObject>()) }
    val fields = remember { mutableStateMapOf<String, String>() }
    val causes = remember { mutableStateListOf<JsonObject>() }
    var baseUpdatedAt by remember { mutableStateOf<JsonElement?>(null) }
    var attemptId by remember { mutableStateOf(randomUuidV4()) }
    var planSubmitId by remember { mutableStateOf(randomUuidV4()) }
    var kind by remember { mutableStateOf("redo") }
    var cause by remember { mutableStateOf("concept") }
    var correctness by remember { mutableStateOf("unknown") }
    var independent by remember { mutableStateOf(true) }
    var hintsUsed by remember { mutableStateOf(false) }
    var hint by remember { mutableStateOf("") }
    var backup by remember { mutableStateOf("") }
    var simple by remember { mutableStateOf(false) }
    var dirty by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }
    var confirmation by remember { mutableStateOf("") }
    var pendingAction by remember { mutableStateOf<(() -> Unit)?>(null) }
    val scope = rememberCoroutineScope()
    var learningStore by remember { mutableStateOf<LearningStore?>(null) }
    var showLearning by remember { mutableStateOf(false) }
    var outboxRevision by remember { mutableIntStateOf(0) }
    val draftKey = "workspace:${state.notebookMistakeId ?: "all"}"
    fun submissionId(current: String): String = learningStore?.let { store ->
        if (store.pending.any { it.body["id"].text() == current }) current else randomUuidV4()
    } ?: current
    fun persistDraft() {
        learningStore?.saveDraft(draftKey, buildJsonObject {
            put("fields", buildJsonObject { fields.forEach { (k, v) -> put(k, v) } })
            put("base", baseUpdatedAt ?: JsonNull); put("attempt", attemptId); put("plan", planSubmitId)
            put("kind", kind); put("cause", cause); put("correctness", correctness)
            put("independent", independent); put("hints", hintsUsed); put("causes", JsonArray(causes.toList()))
        })
    }
    suspend fun safeWrite(path: String, method: String, body: JsonObject): JsonObject {
        val store = learningStore ?: error("本机草稿存储尚未准备好，请重新打开")
        persistDraft()
        val mutation = store.enqueue(draftKey, path, method, body)
        val result = store.replay(limit = 20, sameAccount = { state.notebookScope() == store.scope },
            send = { p, m, b -> state.notebookRequest(p, m, b, store.scope) })
        outboxRevision++
        check(store.pending.none { it.id == mutation }) { "待发送保留；请先处理前序失败/冲突" }
        return result ?: JsonObject(emptyMap())
    }

    fun value(key: String) = fields[key].orEmpty().trim()
    fun run(action: suspend () -> Unit) {
        if (busy) return
        busy = true; error = null; notice = null
        scope.launch {
            try { action() } catch (e: Exception) {
                error = "在线操作失败，输入保留，请联网后重试：${e.message}"
            } finally { busy = false; persistDraft(); outboxRevision++ }
        }
    }
    suspend fun fetch() {
        if (section == "backup") return
        val path = when (section) {
            "record" -> "/mistakes/$mistakeId/learning-record"
            "recycle" -> "/recycle-bin/mistakes"
            "report" -> "/study/report?days=30"
            "plans" -> planId?.let { "/study/plans/$it" } ?: "/study/plans"
            else -> notebookId?.let { "/notebooks/$it/mistakes" } ?: "/notebooks"
        }
        val response = state.notebookRequest(path)
        if (section == "record") {
            val history = state.notebookRequest("/mistakes/$mistakeId/attempts")
            val matches = state.notebookRequest("/mistakes/$mistakeId/duplicates")
            attempts = history.items(); duplicates = matches.items()
            if (!dirty) {
                for (key in dossierKeys) fields[key] = response["dossier"].obj()[key].text()
                causes.clear(); causes.addAll(response["dossier"].obj()["causes"].rows())
                baseUpdatedAt = response["updated_at"]
            }
        }
        data = response
    }
    fun ask(message: String, action: () -> Unit) { confirmation = message; pendingAction = action }
    fun openRecord(id: String) {
        val change = {
            mistakeId = id; section = "record"; dirty = false; hint = ""
            data = JsonObject(emptyMap()); attempts = emptyList(); duplicates = emptyList()
            run { fetch() }
        }
        if (dirty) ask("放弃当前尚未保存输入，打开此题？", change) else change()
    }
    fun saveNotebook(notebookKind: String) = run {
        require(value("notebook_name").isNotEmpty()) { "请输入名称" }
        val id = value("edit_notebook_id")
        val body = buildJsonObject {
            if (id.isEmpty()) {
                val next = submissionId(fields.getOrPut("notebook_create_id") { randomUuidV4() })
                fields["notebook_create_id"] = next; put("id", next)
            }
            put("name", value("notebook_name")); put("kind", notebookKind)
            put("filters", if (notebookKind == "smart") notebookFilters(fields) else JsonObject(emptyMap()))
        }
        safeWrite(if (id.isEmpty()) "/notebooks" else "/notebooks/$id",
            if (id.isEmpty()) "POST" else "PUT", body)
        fields["edit_notebook_id"] = ""; fields["notebook_create_id"] = ""; dirty = false; fetch(); notice = "笔记本已保存"
    }
    fun title(item: JsonObject) = item["content"].obj()["stem_text"].text().ifEmpty { item["id"].text() }

    LaunchedEffect(Unit) {
        run {
            val identity = state.notebookScope() ?: error("请先登录")
            val store = LearningStore(identity)
            learningStore = store
            store.drafts[draftKey]?.fields?.let { saved ->
                saved["fields"].obj().forEach { (k, v) -> fields[k] = v.text() }
                baseUpdatedAt = saved["base"]?.takeUnless { it is JsonNull }
                attemptId = saved["attempt"].text().ifEmpty { attemptId }
                planSubmitId = saved["plan"].text().ifEmpty { planSubmitId }
                kind = saved["kind"].text().ifEmpty { kind }; cause = saved["cause"].text().ifEmpty { cause }
                correctness = saved["correctness"].text().ifEmpty { correctness }
                independent = saved["independent"] == JsonPrimitive(true); hintsUsed = saved["hints"] == JsonPrimitive(true)
                causes.clear(); causes.addAll(saved["causes"].rows()); dirty = true
            }
            store.prepareAutomaticRetry()
            try { store.replay(sameAccount = { state.notebookScope() == identity },
                send = { p, m, b -> state.notebookRequest(p, m, b, store.scope) }) }
            catch (e: Exception) { error = "待发送保留：${e.message}" }
            fetch()
        }
    }
    LaunchedEffect(learningStore) {
        if (learningStore != null) snapshotFlow {
            listOf(fields.toMap(), causes.toList(), independent, hintsUsed, correctness, kind, cause, baseUpdatedAt)
        }.collect { persistDraft() }
    }
    LaunchedEffect(learningStore, showLearning) {
        while (learningStore != null && !showLearning) {
            delay(30_000)
            val store = learningStore ?: break
            if (!busy && store.pending.isNotEmpty()) run {
                store.prepareAutomaticRetry()
                store.replay(sameAccount = { state.notebookScope() == store.scope },
                    send = { p, m, b -> state.notebookRequest(p, m, b, store.scope) })
            }
        }
    }

    if (showLearning && learningStore != null) {
        LearningWorkspace(state, learningStore!!, mistakeId) { showLearning = false; outboxRevision++ }
        return
    }

    @Composable fun Input(key: String, label: String, lines: Int = 1) {
        OutlinedTextField(
            value = fields[key].orEmpty(), onValueChange = {
                fields[key] = it; dirty = true
                try { persistDraft() } catch (e: Exception) { error = "本机草稿保存失败：${e.message}" }
            },
            enabled = !busy,
            label = { Text(label) }, modifier = Modifier.fillMaxWidth(),
            minLines = lines, textStyle = LocalTextStyle.current.copy(fontSize = if (simple) 22.sp else 16.sp),
        )
    }
    @Composable fun Action(label: String, action: () -> Unit) {
        OutlinedButton(onClick = action, enabled = !busy, modifier = Modifier.defaultMinSize(minHeight = if (simple) 56.dp else 48.dp)) {
            Text(label, fontSize = if (simple) 20.sp else 16.sp)
        }
    }
    @Composable fun Heading(text: String) { Text(text, style = MaterialTheme.typography.titleLarge) }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (onBack != null) OutlinedButton(onClick = onBack) { Text("返回今日收件箱") }
        Heading("笔记与学习工作区")
        Text("持久本机草稿与 REST 待发送队列；不是旧同步协议。服务端备份不包含本机草稿。")
        learningStore?.let { store ->
            Action("整卷 / 分步过程 / 逐步反馈 / 迁移与延迟 / 补救学习") { persistDraft(); showLearning = true }
            Action("明确保存本机草稿") { run { persistDraft() } }
            key(outboxRevision) {
                store.pending.forEach { item ->
                    Text("${item.state} · ${item.path}\n${item.error.orEmpty()}")
                    Action("重试待发送") { run {
                        store.retry(item.id)
                        store.replay(limit = 20, sameAccount = { state.notebookScope() == store.scope },
                            send = { p, m, b -> state.notebookRequest(p, m, b, store.scope) })
                    } }
                    Action("丢弃此待发送（冲突不覆盖）") { run { store.discard(item.id) } }
                }
            }
            Action("丢弃当前本机草稿") { run { store.discardDraft(draftKey); fields.clear(); dirty = false; fetch() } }
        }
        Row { Checkbox(simple, { simple = it }); Text("简明大字模式（不进行能力测评）") }
        if (dirty) Text("有未保存输入，离开工作区前请保存。", color = MaterialTheme.colorScheme.error)
        if (busy) { LinearProgressIndicator(Modifier.fillMaxWidth()); Text("sending / 正在处理；未确认请求保留在本机") }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        notice?.let { Text(it) }
        Action("重新加载 / 重试读取（保留输入）") { run { fetch() } }
        if (state.notebookMistakeId == null) {
            for ((key, label) in listOf("notebooks" to "笔记本", "plans" to "学习计划", "report" to "学习报告",
                "recycle" to "回收站", "backup" to "完整备份")) {
                Action(label) {
                    val change = {
                        section = key; notebookId = null; planId = null; mistakeId = null; dirty = false
                        data = JsonObject(emptyMap()); run { fetch() }
                    }
                    if (dirty) ask("放弃当前未保存输入并切换？", change) else change()
                }
            }
        }
        when (section) {
            "record" -> {
                if (data["dossier"] == null) {
                    Text("请先成功读取在线档案，再编辑或提交。读取失败可在上方重试。")
                } else {
                Heading("原始快照（只读，不会被重做覆盖）")
                SelectionContainer { Text("错题 ID：$mistakeId") }
                Text(data["original_content"]?.pretty().orEmpty())
                if (data["historical_original_unavailable"] == JsonPrimitive(true)) Text("历史原始快照不可用，现存内容不是最初作答证据。")
                val labels = listOf("学期", "章节", "来源", "题号", "正确答案", "订正说明", "个人笔记")
                dossierKeys.forEachIndexed { index, key -> Input(key, labels[index], if (index > 3) 3 else 1) }
                Heading("错因：本人确认，不自动猜测")
                for ((key, label) in listOf("concept" to "概念", "reading" to "审题", "method" to "方法",
                    "calculation" to "计算", "expression" to "表达", "memory" to "记忆", "other" to "其他")) {
                    Row { RadioButton(cause == key, { cause = key }); Text(label) }
                }
                Input("cause_step", "出错步骤"); Input("cause_note", "错因说明")
                Action("确认并添加此错因") {
                    causes.add(buildJsonObject {
                        put("code", cause); put("step", value("cause_step")); put("note", value("cause_note")); put("confirmed", true)
                    }); dirty = true
                }
                causes.toList().forEachIndexed { index, item ->
                    Text("${item["code"].text()} · ${item["step"].text()} · ${item["note"].text()}")
                    Action("移除此错因") { causes.removeAt(index); dirty = true }
                }
                Action("在线保存档案") {
                    run {
                        require(data["dossier"] != null) { "请先成功读取档案，再保存修改" }
                        val dossier = buildJsonObject {
                            for (key in dossierKeys) put(key, value(key))
                            put("causes", JsonArray(causes.toList()))
                        }
                        safeWrite("/mistakes/$mistakeId/learning-record", "PUT", buildJsonObject {
                            put("dossier", dossier); baseUpdatedAt?.let { put("base_updated_at", it) }
                        })
                        dirty = false; fetch(); notice = "档案已保存，原始快照未更改"
                    }
                }
                HorizontalDivider()
                Heading("分级提示")
                Text("先思考方向，再看方法；只有明确揭示才请求答案。")
                for (level in 1..3) Action(if (level == 3) "提示 3：明确揭示答案" else "提示 $level") {
                    val load = {
                        run {
                            val response = state.notebookRequest("/mistakes/$mistakeId/hints?level=$level")
                            hint = response["hint"].text(); hintsUsed = true; dirty = true
                        }
                    }
                    if (level == 3) ask("将揭示记录中的答案，确定查看？", load) else load()
                }
                Text(hint)
                Heading("重做 / 订正（自评，不代表掌握度）")
                Row { RadioButton(kind == "redo", { kind = "redo"; dirty = true }); Text("重新作答") }
                Row { RadioButton(kind == "correction", { kind = "correction"; dirty = true }); Text("订正") }
                Input("attempt_answer", "本次答案", 3); Input("attempt_note", "本次说明", 2)
                Input("duration", "耗时（秒，非负整数）")
                for ((key, label) in listOf("unknown" to "未自评", "true" to "自评正确", "false" to "自评错误")) {
                    Row { RadioButton(correctness == key, { correctness = key; dirty = true }); Text(label) }
                }
                Row { Checkbox(independent, { independent = it; dirty = true }); Text("独立完成") }
                Row { Checkbox(hintsUsed, { hintsUsed = it; dirty = true }); Text("本次使用过提示") }
                Action("提交本次记录 / 重试提交") {
                    run {
                        val duration = value("duration").ifEmpty { "0" }.toInt()
                        require(duration >= 0) { "耗时必须非负" }
                        safeWrite("/mistakes/$mistakeId/attempts", "POST", buildJsonObject {
                            attemptId = submissionId(attemptId)
                            put("id", attemptId); put("kind", kind); put("answer", value("attempt_answer"))
                            put("note", value("attempt_note")); put("duration_seconds", duration)
                            put("is_correct", if (correctness == "unknown") JsonNull else JsonPrimitive(correctness == "true"))
                            put("independent", independent); put("hints_used", hintsUsed)
                        })
                        attemptId = randomUuidV4(); fields["attempt_answer"] = ""; fields["attempt_note"] = ""; fields["duration"] = ""
                        attempts = state.notebookRequest("/mistakes/$mistakeId/attempts").items()
                        notice = "作答已保存（自评，不更改掌握度）"
                    }
                }
                Heading("作答历史（自评证据）")
                for (item in attempts) {
                    Text("${item["kind"].text()} · ${item["answer"].text()}")
                    Text("自评：${item["is_correct"].text().ifEmpty { "未评价" }} · 独立：${item["independent"].text()} · 提示：${item["hints_used"].text()}")
                    Text("${item["created_at"].text()} · ${item["note"].text()}")
                }
                Input("membership_id", "手动笔记本 ID（同题可加入多个本）")
                Action("选择我的手动笔记本") {
                    run {
                        membershipBooks = state.notebookRequest("/notebooks").items().filter { it["kind"].text() == "manual" }
                        if (membershipBooks.isEmpty()) notice = "尚无手动笔记本，请先在工作区创建"
                    }
                }
                for (book in membershipBooks) Action("选择：${book["name"].text()}") { fields["membership_id"] = book["id"].text() }
                for ((method, label) in listOf("PUT" to "加入此笔记本", "DELETE" to "从此笔记本移除（不删除题目）")) {
                    Action(label) {
                        run {
                            require(value("membership_id").isNotEmpty()) { "请输入笔记本 ID" }
                            state.notebookRequest("/notebooks/${value("membership_id")}/mistakes/$mistakeId", method)
                            notice = "操作成功，其他笔记本不受影响"
                        }
                    }
                }
                Heading("可能重复（请人工核对）")
                for (item in duplicates) {
                    Text(title(item)); Action("查看候选题") { openRecord(item["id"].text()) }
                    Action("合并到此题 ${item["id"].text()}") {
                        ask("当前题将归档，历史保留，合并到此候选题。请核对是否同题；此处不能撤销。") {
                            run {
                                state.notebookRequest("/mistakes/$mistakeId/merge", "POST",
                                    buildJsonObject { put("target_id", item["id"] ?: JsonNull) })
                                notice = "合并成功，源题已归档；请刷新原错题列表"
                            }
                        }
                        }
                    }
                }
            }
            "notebooks" -> {
                if (notebookId == null) {
                    Input("notebook_name", "笔记本名称")
                    Text("智能筛选（可选，归档默认排除，各条件同时满足）")
                    Input("subject_id", "学科 ID"); Input("q", "题干关键词")
                    Input("tag_ids", "标签 UUID，逗号分隔"); Input("kp_id", "知识点 ID，逗号分隔")
                    Input("mastery", "掌握度 UNMASTERED / REVIEWING / MASTERED")
                    Input("archived", "归档 exclude 排除 / include 包含 / only 仅归档")
                    Input("causes", "错因代码，逗号分隔：concept, reading, method, calculation, expression, memory, other")
                    Action("保存手动笔记本") { saveNotebook("manual") }
                    Action("保存智能笔记本") { saveNotebook("smart") }
                    for (item in data.items()) {
                        Action("${item["name"].text()} · ${item["kind"].text()}") { notebookId = item["id"].text(); run { fetch() } }
                        SelectionContainer { Text(item["id"].text()) }
                        Action("编辑此笔记本") {
                            fields["edit_notebook_id"] = item["id"].text(); fields["notebook_name"] = item["name"].text()
                            for (key in listOf("subject_id", "q", "tag_ids", "kp_id", "mastery", "archived", "causes")) {
                                val filter = item["filters"].obj()[if (key == "kp_id") "kp_ids" else key]
                                fields[key] = if (filter is JsonArray) filter.joinToString(",") { it.text() } else filter.text()
                            }
                            dirty = true
                        }
                        Action("删除此笔记本") {
                            ask("仅删除笔记分类，不删除题目。继续？") {
                                run { state.notebookRequest("/notebooks/${item["id"].text()}", "DELETE"); fetch() }
                            }
                        }
                    }
                } else {
                    Heading("笔记本 $notebookId")
                    Action("返回笔记本列表") { notebookId = null; run { fetch() } }
                    Input("member_mistake_id", "错题 ID")
                    Action("按 ID 加入（仅手动本）") {
                        run {
                            require(value("member_mistake_id").isNotEmpty()) { "请输入错题 ID" }
                            state.notebookRequest("/notebooks/$notebookId/mistakes/${value("member_mistake_id")}", "PUT")
                            fetch()
                        }
                    }
                    for (item in data.items()) {
                        Action(title(item)) { openRecord(item["id"].text()) }
                        Action("从本中移除（不删除题目）") {
                            run { state.notebookRequest("/notebooks/$notebookId/mistakes/${item["id"].text()}", "DELETE"); fetch() }
                        }
                    }
                }
                if (data.items().isEmpty() && !busy) Text("暂无条目")
                Input("open_mistake_id", "打开档案：错题 ID")
                Action("档案 / 重做 / 提示") { if (value("open_mistake_id").isNotEmpty()) openRecord(value("open_mistake_id")) }
                for ((target, label) in listOf(Screen.TodayReview to "继续原有复习", Screen.Practice to "继续原有练习", Screen.Export to "原有打印 / 导出")) {
                    Action(label) {
                        val change = { state.navigate(target) }
                        if (dirty) ask("离开前请保存。确定放弃当前未保存输入？", change) else change()
                    }
                }
            }
            "plans" -> {
                if (planId == null) {
                    Input("plan_name", "计划名称"); Input("exam_date", "考试日期 YYYY-MM-DD")
                    Input("minutes_per_day", "每天 5–240 分钟"); Input("estimated_minutes", "每题 1–60 分钟（默认 5）")
                    Input("plan_subject", "学科 ID（可选）"); Input("plan_notebook", "笔记本 ID（可选）")
                    Input("plan_kps", "知识点 ID，逗号分隔（可选）")
                    Action("创建学习计划 / 重试") {
                        run {
                            val minutes = value("minutes_per_day").toInt()
                            val estimate = value("estimated_minutes").ifEmpty { "5" }.toInt()
                            require(minutes in 5..240 && estimate in 1..60) { "请检查分钟数范围" }
                            require(value("plan_name").isNotEmpty() && Regex("""^\d{4}-\d{2}-\d{2}$""").matches(value("exam_date"))) { "请输入名称和 YYYY-MM-DD 日期" }
                            safeWrite("/study/plans", "POST", buildJsonObject {
                                planSubmitId = submissionId(planSubmitId)
                                put("id", planSubmitId); put("name", value("plan_name")); put("exam_date", value("exam_date"))
                                put("minutes_per_day", minutes); put("estimated_minutes_per_question", estimate)
                                put("time_zone", com.mathmistake.shared.deviceTimeZoneId())
                                if (value("plan_subject").isNotEmpty()) put("subject_id", value("plan_subject").toInt())
                                if (value("plan_notebook").isNotEmpty()) put("notebook_id", value("plan_notebook"))
                                if (value("plan_kps").isNotEmpty()) put("kp_ids", JsonArray(value("plan_kps").split(",").map { JsonPrimitive(it.trim().toLong()) }))
                            })
                            planSubmitId = randomUuidV4(); dirty = false; fetch(); notice = "计划已保存"
                        }
                    }
                    for (item in data.items()) Action("${item["name"].text()} · ${item["exam_date"].text()}") {
                        planId = item["id"].text(); run { fetch() }
                    }
                } else {
                    Heading(data["name"].text()); Action("返回计划列表") { planId = null; run { fetch() } }
                    for (warning in data["warnings"] as? JsonArray ?: JsonArray(emptyList())) Text("提醒：${warning.text()}")
                    Text("未安排：${(data["unscheduled"] as? JsonArray)?.size ?: 0} 题")
                    for (task in data["tasks"].rows()) {
                        Text("${task["date"].text()} · ${task["estimated_minutes"].text()} 分钟")
                        Action("打开题目") { openRecord(task["mistake_id"].text()) }
                        val done = task["status"].text() == "done"
                        Action(if (done) "标记未完成" else "标记已完成") {
                            run {
                                state.notebookRequest("/study/plans/$planId/tasks/${task["id"].text()}/complete", "POST",
                                    buildJsonObject { put("completed", !done) }); fetch()
                            }
                        }
                    }
                    Action("删除此计划（保留题目历史）") {
                        ask("删除此学习计划？") { run { state.notebookRequest("/study/plans/$planId", "DELETE"); planId = null; fetch() } }
                    }
                }
            }
            "report" -> {
                Heading("近 30 天学习报告")
                Text("仅 self_reported 自评作答证据，不是教师批改、自动评分或实际技能测评。")
                if ((data["attempts"] as? JsonPrimitive)?.intOrNull == null || data["attempts"].text() == "0") Text("数据不足：先记录几次重做，暂无可解释结论。")
                for ((key, label) in listOf("attempts" to "作答次数", "independent_attempts" to "独立作答",
                    "independent_correct" to "独立且自评正确", "repeat_wrong_mistakes" to "重复自评错误题", "correction_recurrence" to "订正后复发")) {
                    Text("$label：${data[key].text().ifEmpty { "—" }}")
                }
                for (item in data["recommendations"] as? JsonArray ?: JsonArray(emptyList())) Text("建议：${item.text()}")
            }
            "recycle" -> {
                Heading("回收站（只恢复，不永久删除）")
                if (data.items().isEmpty() && !busy) Text("回收站为空")
                for (item in data.items()) {
                    Text(title(item))
                    Action("恢复 ${item["id"].text()}") {
                        run { state.notebookRequest("/recycle-bin/mistakes/${item["id"].text()}/restore", "POST"); fetch(); notice = "已恢复，请刷新原错题列表" }
                    }
                }
            }
            "backup" -> {
                Heading("完整版本化 JSON 备份（不是 PDF）")
                Action("获取在线备份") {
                    run { backup = state.notebookRequest("/backups/notebook").pretty(); notice = "已获取备份，可保存文件或复制文本" }
                }
                OutlinedTextField(backup, { backup = it; dirty = true },
                    label = { Text("备份 JSON，可粘贴导入") }, minLines = 6, maxLines = 12, modifier = Modifier.fillMaxWidth())
                NotebookFileControls(backup, { backup = it; dirty = true }, { error = it })
                Action("预览并确认恢复") {
                    try {
                        val archive = notebookJson.parseToJsonElement(backup).jsonObject
                        val counts = archive.entries.filter { it.value is JsonArray }.joinToString("\n") { "${it.key}: ${(it.value as JsonArray).size}" }
                        ask("格式版本：${(archive["format_version"] ?: archive["version"]).text()}\n$counts\n恢复将写入当前账号。服务端校验所有者和资源；请先导出当前备份。确定恢复？") {
                            run { state.notebookRequest("/backups/notebook/restore", "POST", archive); dirty = false; notice = "恢复成功，请刷新原错题与笔记列表" }
                        }
                    } catch (e: Exception) { error = "JSON 无效，输入保留：${e.message}" }
                }
            }
        }
    }
    if (pendingAction != null) AlertDialog(
        onDismissRequest = { pendingAction = null }, title = { Text("请确认") }, text = { Text(confirmation) },
        confirmButton = { TextButton(onClick = { val action = pendingAction; pendingAction = null; action?.invoke() }) { Text("确认") } },
        dismissButton = { TextButton(onClick = { pendingAction = null }) { Text("取消") } },
    )
}
