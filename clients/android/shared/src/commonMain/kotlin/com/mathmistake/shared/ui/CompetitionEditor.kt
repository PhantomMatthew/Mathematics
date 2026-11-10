package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.model.CompetitionTag
import com.mathmistake.shared.model.CompetitionTrack
import com.mathmistake.shared.model.ContentDocument
import com.mathmistake.shared.model.ContentPaper
import com.mathmistake.shared.model.ContentProblem
import com.mathmistake.shared.model.ContentProblemPart
import com.mathmistake.shared.net.CompetitionClient
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

private data class PartInput(
    var label: String = "(1)",
    var prompt: String = "",
    var promptLatex: String = "",
    var answerType: String = "numeric",
    var options: String = "",
    var answer: String = "",
    var solution: String = "",
    var maxScore: String = "5",
    var rubric: String = "",
)

private fun PartInput(part: ContentProblemPart) = PartInput(
    label = part.label,
    prompt = part.prompt.text,
    promptLatex = part.prompt.latex,
    answerType = part.answerType.ifBlank { "numeric" },
    options = part.options.joinToString("\n"),
    answer = part.answer,
    solution = part.solution,
    maxScore = part.maxScore.toString(),
    rubric = part.rubric.joinToString("\n") { "${it.point}|${it.score}" },
)

@Composable
fun CompetitionEditorDialog(
    client: CompetitionClient,
    kind: String,
    original: ContentDocument?,
    tracks: List<CompetitionTrack>,
    tags: List<CompetitionTag>,
    onDismiss: () -> Unit,
    onSaved: () -> Unit,
) {
    val coroutineScope = rememberCoroutineScope()
    var title by remember(original?.id) { mutableStateOf(original?.title ?: "") }
    var subjectId by remember(original?.id) { mutableIntStateOf(original?.subjectId ?: tracks.firstOrNull()?.subjectId ?: 0) }
    var trackId by remember(original?.id) { mutableIntStateOf(original?.paper?.trackId ?: 0) }
    var level by remember(original?.id) { mutableStateOf(original?.problem?.competitionLevel ?: original?.paper?.competitionLevel ?: "") }
    var stage by remember(original?.id) { mutableStateOf(original?.problem?.stages?.firstOrNull() ?: original?.paper?.stages?.firstOrNull() ?: "junior") }
    var difficulty by remember(original?.id) { mutableIntStateOf(original?.problem?.difficulty ?: 3) }
    var stem by remember(original?.id) { mutableStateOf(original?.problem?.stem?.text ?: "") }
    var stemLatex by remember(original?.id) { mutableStateOf(original?.problem?.stem?.latex ?: "") }
    var code by remember(original?.id) { mutableStateOf(original?.problem?.codeBlocks?.joinToString("\n") { it.source } ?: "") }
    var kpIds by remember(original?.id) { mutableStateOf(original?.problem?.kpIds?.joinToString(",") ?: "") }
    var year by remember(original?.id) { mutableStateOf(original?.problem?.provenance?.get("year")?.toString()?.trim('"') ?: original?.paper?.year?.toString() ?: "") }
    var round by remember(original?.id) { mutableStateOf(original?.problem?.provenance?.get("round")?.toString()?.trim('"') ?: original?.paper?.round ?: "") }
    var number by remember(original?.id) { mutableStateOf(original?.problem?.provenance?.get("problem_number")?.toString()?.trim('"') ?: "") }
    var sourceTitle by remember(original?.id) { mutableStateOf(original?.problem?.provenance?.get("source_title")?.toString()?.trim('"') ?: "") }
    var sourceUrl by remember(original?.id) { mutableStateOf(original?.problem?.provenance?.get("source_url")?.toString()?.trim('"') ?: "") }
    var contestTagId by remember(original?.id) {
        mutableIntStateOf(original?.problem?.provenance?.get("contest_tag_id")?.toString()?.trim('"')?.toIntOrNull() ?: original?.paper?.contestTagId ?: 0)
    }
    var license by remember(original?.id) { mutableStateOf(original?.problem?.rights?.get("license")?.toString()?.trim('"') ?: original?.paper?.rights?.get("license")?.toString()?.trim('"') ?: "original") }
    var rightsHolder by remember(original?.id) { mutableStateOf(original?.problem?.rights?.get("rights_holder")?.toString()?.trim('"') ?: original?.paper?.rights?.get("rights_holder")?.toString()?.trim('"') ?: "") }
    var evidence by remember(original?.id) { mutableStateOf(original?.problem?.rights?.get("evidence_note")?.toString()?.trim('"') ?: original?.paper?.rights?.get("evidence_note")?.toString()?.trim('"') ?: "") }
    var proposals by remember(original?.id) { mutableStateOf(original?.problem?.proposedTags?.joinToString("\n") { "${it.facet}:${it.name}" } ?: "") }
    var changeNote by remember { mutableStateOf("") }
    var duration by remember(original?.id) { mutableStateOf(original?.paper?.durationMinutes?.toString() ?: "60") }
    var instructions by remember(original?.id) { mutableStateOf(original?.paper?.instructions ?: "") }
    val parts = remember(original?.id) {
        mutableStateListOf<PartInput>().apply {
            original?.problem?.parts?.map(::PartInput)?.let { addAll(it) }
            if (isEmpty()) add(PartInput())
        }
    }
    var selectedTagIds by remember(original?.id) { mutableStateOf(original?.problem?.tagIds?.toSet() ?: emptySet()) }
    var selectedProblemIds by remember(original?.id) {
        mutableStateOf(original?.paper?.sections?.flatMap { section -> section.items.map { it.contentId } }?.toSet() ?: emptySet())
    }
    var publishedProblems by remember { mutableStateOf<List<ContentDocument>>(emptyList()) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(kind, subjectId) {
        if (kind == "paper" && subjectId > 0) {
            runCatching { client.content("problem", subjectId = subjectId) }
                .onSuccess { publishedProblems = it.items }
                .onFailure { error = it.message }
        }
    }

    fun rightsBody() = buildJsonObject {
        put("license", license)
        put("rights_holder", rightsHolder)
        put("evidence_note", evidence)
    }

    fun save() {
        saving = true
        error = null
        coroutineScope.launch {
            runCatching {
                val base = if (kind == "problem") {
                    problemBody(
                        title, stem, stemLatex, code, kpIds, level, stage, difficulty, contestTagId,
                        year, round, number, sourceTitle, sourceUrl, selectedTagIds, proposals,
                        changeNote, parts, rightsBody(),
                    )
                } else {
                    paperBody(
                        title, contestTagId, year, round, duration, stage, level, trackId,
                        instructions, selectedProblemIds, publishedProblems, changeNote, rightsBody(),
                    )
                }
                val body = if (kind == "problem") {
                    val originalProblem = original?.problem
                    val originalCode = originalProblem?.codeBlocks?.joinToString("\n") { it.source }.orEmpty()
                    JsonObject(base.toMutableMap().apply {
                        put("code_blocks", editorCodeBlocks(originalProblem, originalCode, code))
                        put("images", buildJsonArray {
                            originalProblem?.images.orEmpty().forEach { add(JsonPrimitive(it)) }
                        })
                    })
                } else {
                    JsonObject(base.toMutableMap().apply {
                        put("sections", editorPaperSections(original?.paper, selectedProblemIds, publishedProblems))
                    })
                }
                client.save(original?.id ?: randomUuidV4(), kind, subjectId, original?.revision ?: 0, body)
            }.onSuccess { onSaved() }.onFailure { error = it.message }
            saving = false
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (kind == "problem") "题目投稿" else "组卷投稿") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("保存后仍是草稿，须由其他具备范围的审核人独立审核。仅录入原创或已获合法授权的内容。", style = MaterialTheme.typography.bodySmall)
                editorDropdown("学科", subjectId, tracks.map { it.subjectId to it.name }.distinctBy { it.first }, { subjectId = it }, enabled = original == null)
                OutlinedTextField(title, { title = it }, label = { Text("标题") }, modifier = Modifier.fillMaxWidth())
                editorDropdown("轨道", trackId, listOf(0 to "不指定") + tracks.filter { it.subjectId == subjectId }.map { it.id to it.name }, {
                    trackId = it
                    level = ""
                })
                editorDropdown("竞赛等级", level, listOf("" to "不指定") + tracks.firstOrNull { it.id == trackId }?.levels.orEmpty().map { it.code to it.name }, { level = it })
                editorDropdown("学段", stage, listOf("primary" to "小学", "junior" to "初中", "senior" to "高中"), { stage = it })
                editorDropdown("赛事标签", contestTagId, listOf(0 to "请选择") + tags.filter { it.subjectId == subjectId && it.facet == "contest" }.map { it.id to it.name }, { contestTagId = it })
                OutlinedTextField(year, { year = it.filter(Char::isDigit) }, label = { Text("年份") })
                OutlinedTextField(round, { round = it }, label = { Text("轮次") })
                if (kind == "problem") {
                    OutlinedTextField(stem, { stem = it }, label = { Text("题干文字") }, minLines = 3)
                    OutlinedTextField(stemLatex, { stemLatex = it }, label = { Text("题干 LaTeX（可选）") })
                    OutlinedTextField(code, { code = it }, label = { Text("代码文本（信息学笔试可选）") }, minLines = 3)
                    OutlinedTextField(kpIds, { kpIds = it }, label = { Text("知识点 ID（逗号分隔）") })
                    editorDropdown("难度", difficulty, (1..5).map { it to "$it" }, { difficulty = it })
                    OutlinedTextField(number, { number = it }, label = { Text("题号") })
                    OutlinedTextField(sourceTitle, { sourceTitle = it }, label = { Text("来源名称") })
                    OutlinedTextField(sourceUrl, { sourceUrl = it }, label = { Text("来源 URL（可选）") })
                    tags.filter { it.subjectId == subjectId && it.facet == "topic" }.forEach { tag ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(selectedTagIds.contains(tag.id), { checked ->
                                selectedTagIds = if (checked) selectedTagIds + tag.id else selectedTagIds - tag.id
                            })
                            Text(tag.name)
                        }
                    }
                    OutlinedTextField(proposals, { proposals = it }, label = { Text("新标签提议（每行 contest:名称 或 topic:名称）") })
                    Text("小问", style = MaterialTheme.typography.titleMedium)
                    parts.forEachIndexed { index, part -> PartEditor(part, parts, index) }
                    if (parts.size < 12) OutlinedButton(onClick = { parts.add(PartInput(label = "(${parts.size + 1})")) }) { Text("添加小问") }
                } else {
                    OutlinedTextField(duration, { duration = it.filter(Char::isDigit) }, label = { Text("时长（分钟）") })
                    OutlinedTextField(instructions, { instructions = it }, label = { Text("作答说明") }, minLines = 3)
                    Text("选择已发布题目（最多 60 道）", style = MaterialTheme.typography.titleMedium)
                    publishedProblems.forEach { problem ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(selectedProblemIds.contains(problem.id), { checked ->
                                selectedProblemIds = if (checked) selectedProblemIds + problem.id else selectedProblemIds - problem.id
                            })
                            Text(problem.title)
                        }
                    }
                }
                editorDropdown("许可", license, listOf(
                    "original" to "原创", "cc_by" to "CC BY", "cc_by_sa" to "CC BY-SA",
                    "public_domain" to "公有领域", "permission" to "已获授权", "official_authorized" to "官方授权题库",
                ), { license = it })
                OutlinedTextField(rightsHolder, { rightsHolder = it }, label = { Text("权利人（非原创必填）") })
                OutlinedTextField(evidence, { evidence = it }, label = { Text("授权证据说明") })
                OutlinedTextField(changeNote, { changeNote = it }, label = { Text("本次修改说明") })
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = { Button(onClick = ::save, enabled = !saving) { Text(if (saving) "保存中…" else "保存草稿") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

@Composable
private fun PartEditor(part: PartInput, parts: MutableList<PartInput>, index: Int) {
    Column {
        Row(verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(part.label, { part.label = it }, label = { Text("小问标号") }, modifier = Modifier.weight(1f))
            if (parts.size > 1) TextButton(onClick = { parts.removeAt(index) }) { Text("删除") }
        }
        OutlinedTextField(part.prompt, { part.prompt = it }, label = { Text("小问题干") }, minLines = 2)
        OutlinedTextField(part.promptLatex, { part.promptLatex = it }, label = { Text("小问 LaTeX（可选）") })
        editorDropdown("作答类型", part.answerType, listOf(
            "choice" to "选择", "numeric" to "数值", "expression" to "表达式",
            "short_text" to "简答", "proof" to "证明", "program_output" to "程序输出（不评测代码）",
        ), { part.answerType = it })
        if (part.answerType == "choice") OutlinedTextField(part.options, { part.options = it }, label = { Text("选项（每行一个）") })
        OutlinedTextField(part.answer, { part.answer = it }, label = { Text("参考答案（证明题可留空）") })
        OutlinedTextField(part.solution, { part.solution = it }, label = { Text("解析") })
        OutlinedTextField(part.maxScore, { part.maxScore = it }, label = { Text("满分") })
        OutlinedTextField(part.rubric, { part.rubric = it }, label = { Text("得分点（描述|分值，每行一个）") })
    }
}

private fun problemBody(
    title: String,
    stem: String,
    stemLatex: String,
    code: String,
    kpIds: String,
    level: String,
    stage: String,
    difficulty: Int,
    contestTagId: Int,
    year: String,
    round: String,
    number: String,
    sourceTitle: String,
    sourceUrl: String,
    tagIds: Set<Int>,
    proposals: String,
    changeNote: String,
    parts: List<PartInput>,
    rights: JsonObject,
): JsonObject {
    val ids = kpIds.split(Regex("[,，\\s]+")).filter { it.isNotBlank() }.map { it.toLong() }
    require(ids.isNotEmpty() && ids.size <= 10 && contestTagId > 0) { "请检查知识点和赛事标签" }
    val proposed = proposals.lines().filter { it.isNotBlank() }
    require(proposed.size <= 3) { "最多三个标签提议" }
    val proposedJson = proposed.mapIndexed { index, line ->
        val fields = line.split(':', limit = 2)
        require(fields.size == 2 && fields[0] in listOf("contest", "topic") && fields[1].isNotBlank()) { "标签提议格式错误" }
        buildJsonObject {
            put("key", "proposal-${index + 1}")
            put("facet", fields[0])
            put("name", fields[1])
        }
    }
    return buildJsonObject {
        put("title", title)
        put("stem", buildJsonObject { put("text", stem); put("latex", stemLatex) })
        if (code.isNotBlank()) put("code_blocks", buildJsonArray { add(buildJsonObject { put("language", "text"); put("source", code) }) })
        put("parts", buildJsonArray { parts.forEach { add(partBody(it)) } })
        put("kp_ids", buildJsonArray { ids.forEach { add(JsonPrimitive(it)) } })
        put("competition_level", level)
        put("stages", buildJsonArray { add(JsonPrimitive(stage)) })
        put("difficulty", difficulty)
        put("tag_ids", buildJsonArray { tagIds.sorted().forEach { add(JsonPrimitive(it)) } })
        put("proposed_tags", buildJsonArray { proposedJson.forEach { add(it) } })
        put("provenance", buildJsonObject {
            put("contest_tag_id", contestTagId)
            put("year", year.toInt())
            put("round", round)
            put("problem_number", number)
            put("source_title", sourceTitle)
            put("source_url", sourceUrl)
        })
        put("rights", rights)
        put("change_note", changeNote)
    }
}

private fun paperBody(
    title: String,
    contestTagId: Int,
    year: String,
    round: String,
    duration: String,
    stage: String,
    level: String,
    trackId: Int,
    instructions: String,
    selected: Set<String>,
    available: List<ContentDocument>,
    changeNote: String,
    rights: JsonObject,
): JsonObject {
    val chosen = available.filter { it.id in selected }
    require(selected.isNotEmpty() && selected.size <= 60 && contestTagId > 0) { "请选择 1–60 道题和赛事标签" }
    return buildJsonObject {
        put("title", title)
        put("contest_tag_id", contestTagId)
        put("year", year.toInt())
        put("round", round)
        put("duration_minutes", duration.toInt())
        put("stages", buildJsonArray { add(JsonPrimitive(stage)) })
        put("competition_level", level)
        put("track_id", trackId)
        put("sections", buildJsonArray {
            add(buildJsonObject {
                put("title", "试题")
                put("items", buildJsonArray {
                    chosen.forEach { problem ->
                        add(buildJsonObject {
                            put("content_id", problem.id)
                            put("revision", problem.publishedRevision ?: problem.revision)
                        })
                    }
                })
            })
        })
        put("instructions", instructions)
        put("rights", rights)
        put("change_note", changeNote)
    }
}

private fun partBody(part: PartInput): JsonObject {
    val score = part.maxScore.toDouble()
    require(score > 0 && score <= 100) { "小问分值须大于 0 且不超过 100" }
    val options = part.options.lines().filter { it.isNotBlank() }
    require(part.answerType != "choice" || options.size in 2..10) { "选择题需要 2–10 个选项" }
    val rubric = part.rubric.lines().filter { it.isNotBlank() }.map { line ->
        val fields = line.split('|', limit = 2)
        require(fields.size == 2 && fields[1].toDouble() > 0) { "得分点格式错误" }
        fields[0] to fields[1].toDouble()
    }
    require(part.answerType != "proof" || rubric.isNotEmpty()) { "证明题必须有得分点" }
    require(rubric.isEmpty() || rubric.sumOf { it.second } == score) { "得分点合计须等于小问满分" }
    return buildJsonObject {
        put("label", part.label)
        put("prompt", buildJsonObject { put("text", part.prompt); put("latex", part.promptLatex) })
        put("answer_type", part.answerType)
        put("options", buildJsonArray { options.forEach { add(JsonPrimitive(it)) } })
        put("answer", part.answer)
        put("solution", part.solution)
        put("max_score", score)
        put("rubric", buildJsonArray {
            rubric.forEach { (point, value) -> add(buildJsonObject { put("point", point); put("score", value) }) }
        })
    }
}

internal fun editorCodeBlocks(original: ContentProblem?, originalText: String, editedText: String) = buildJsonArray {
    if (original != null && editedText == originalText) {
        original.codeBlocks.forEach { block ->
            add(buildJsonObject {
                put("language", block.language)
                put("source", block.source)
                if (block.caption.isNotBlank()) put("caption", block.caption)
            })
        }
    } else if (editedText.isNotBlank()) {
        add(buildJsonObject {
            put("language", "text")
            put("source", editedText)
        })
    }
}

internal fun editorPaperSections(original: ContentPaper?, selectedIds: Set<String>, available: List<ContentDocument>) = buildJsonArray {
    val originalIds = original?.sections.orEmpty().flatMap { section -> section.items.map { it.contentId } }.toSet()
    if (original != null && originalIds.size == selectedIds.size && selectedIds.containsAll(originalIds)) {
        original.sections.forEach { section ->
            add(buildJsonObject {
                put("title", section.title)
                put("items", buildJsonArray {
                    section.items.forEach { item ->
                        add(buildJsonObject {
                            put("content_id", item.contentId)
                            put("revision", item.revision)
                        })
                    }
                })
            })
        }
        return@buildJsonArray
    }
    val sections = mutableListOf<Pair<String, MutableList<JsonObject>>>()
    original?.sections.orEmpty().forEach { section ->
        val items = section.items.filter { it.contentId in selectedIds }.map { item ->
            buildJsonObject {
                put("content_id", item.contentId)
                put("revision", item.revision)
            }
        }.toMutableList()
        if (items.isNotEmpty()) sections += section.title to items
    }
    val additions = available.filter { it.id in selectedIds && it.id !in originalIds }
    if (additions.isNotEmpty()) {
        if (sections.isEmpty()) sections += "试题" to mutableListOf()
        sections[0].second.addAll(additions.map { document ->
            buildJsonObject {
                put("content_id", document.id)
                put("revision", document.publishedRevision ?: document.revision)
            }
        })
    }
    sections.forEach { (title, items) ->
        add(buildJsonObject {
            put("title", title)
            put("items", buildJsonArray { items.forEach(::add) })
        })
    }
}

@Composable
private fun <T> editorDropdown(label: String, value: T, options: List<Pair<T, String>>, onSelect: (T) -> Unit, enabled: Boolean = true) {
    var expanded by remember { mutableStateOf(false) }
    androidx.compose.foundation.layout.Box {
        OutlinedButton(onClick = { expanded = true }, enabled = enabled) {
            Text(options.firstOrNull { it.first == value }?.second ?: label)
        }
        androidx.compose.material3.DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            options.forEach { option ->
                androidx.compose.material3.DropdownMenuItem(text = { Text(option.second) }, onClick = {
                    onSelect(option.first)
                    expanded = false
                })
            }
        }
    }
}

@Composable
fun CompetitionReviewerAdminDialog(client: CompetitionClient, onDismiss: () -> Unit) {
    val coroutineScope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<JsonObject>>(emptyList()) }
    var userId by remember { mutableStateOf("") }
    var kind by remember { mutableStateOf("problem") }
    var subjectId by remember { mutableStateOf("") }
    var trackId by remember { mutableStateOf("") }
    var stage by remember { mutableStateOf("") }
    var evidence by remember { mutableStateOf("") }
    var reason by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }

    suspend fun load() {
        runCatching { client.reviewers() }.onSuccess { items = it }.onFailure { error = it.message }
    }
    LaunchedEffect(Unit) { load() }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("内容审核资格") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                items.forEach { item ->
                    Text("${item["kind"]} · ${item["user_id"]}")
                    Text("${item["evidence_note"]}", style = MaterialTheme.typography.bodySmall)
                    if (item["revoked_at"].toString() == "null") {
                        OutlinedTextField(reason, { reason = it }, label = { Text("撤销原因") })
                        TextButton(onClick = {
                            coroutineScope.launch {
                                runCatching { client.revokeReviewer(item.getValue("id").toString().trim('"'), reason) }
                                load()
                            }
                        }) { Text("撤销") }
                    }
                }
                OutlinedTextField(userId, { userId = it }, label = { Text("审核人账号 UUID") })
                editorDropdown("内容类型", kind, listOf("" to "全部", "lesson" to "讲义", "problem" to "题目", "paper" to "试卷"), { kind = it })
                OutlinedTextField(subjectId, { subjectId = it.filter(Char::isDigit) }, label = { Text("学科 ID（空白不限）") })
                OutlinedTextField(trackId, { trackId = it.filter(Char::isDigit) }, label = { Text("轨道 ID（空白不限）") })
                editorDropdown("学段", stage, listOf("" to "全部", "primary" to "小学", "junior" to "初中", "senior" to "高中"), { stage = it })
                OutlinedTextField(evidence, { evidence = it }, label = { Text("资格证据说明") })
                Button(onClick = {
                    coroutineScope.launch {
                        runCatching {
                            client.grantReviewer(randomUuidV4(), userId, kind, subjectId.toIntOrNull() ?: 0, trackId.toIntOrNull() ?: 0, stage, evidence)
                        }.onFailure { error = it.message }
                        load()
                    }
                }) { Text("授予") }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("关闭") } },
    )
}
