package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.model.ContentDocument
import com.mathmistake.shared.model.CompetitionTag
import com.mathmistake.shared.model.CompetitionTrack
import com.mathmistake.shared.model.CompetitionTree
import com.mathmistake.shared.model.SchoolClass
import com.mathmistake.shared.net.CompetitionClient
import kotlinx.coroutines.launch
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

@Composable
fun CompetitionWorkspace(state: AppState) {
    val client = remember(state) { CompetitionClient(state::notebookRequest, state::notebookScope) }
    var tab by remember { mutableIntStateOf(0) }
    var kind by remember { mutableStateOf("problem") }
    var scope by remember { mutableStateOf("published") }
    var subjectId by remember { mutableIntStateOf(0) }
    var trackId by remember { mutableIntStateOf(0) }
    var tracks by remember { mutableStateOf<List<CompetitionTrack>>(emptyList()) }
    var tags by remember { mutableStateOf<List<CompetitionTag>>(emptyList()) }
    var documents by remember { mutableStateOf<List<ContentDocument>>(emptyList()) }
    var trees by remember { mutableStateOf<Map<Int, CompetitionTree>>(emptyMap()) }
    var allowed by remember { mutableStateOf(false) }
    var disabledReason by remember { mutableStateOf("") }
    var canReview by remember { mutableStateOf(false) }
    var canManageReviewers by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var selected by remember { mutableStateOf<Set<String>>(emptySet()) }
    var detail by remember { mutableStateOf<ContentDocument?>(null) }
    var editor by remember { mutableStateOf<ContentDocument?>(null) }
    var editorKind by remember { mutableStateOf<String?>(null) }
    var showReviewers by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        runCatching { client.tracks() }.onSuccess { page ->
            tracks = page.tracks
            allowed = page.access.allowed
            disabledReason = page.access.reason
            if (allowed) tags = client.tags().tags
        }.onFailure { error = it.message }
    }
    LaunchedEffect(reload, kind, scope, subjectId, trackId, allowed) {
        if (!allowed) return@LaunchedEffect
        loading = true
        error = null
        runCatching { client.content(kind, scope, subjectId, trackId) }.onSuccess { page ->
            documents = page.items
            canReview = page.canReview
            canManageReviewers = page.canManageReviewers
            selected = emptySet()
        }.onFailure { error = it.message }
        loading = false
    }

    Column {
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            for ((index, label) in listOf("题库", "轨道", "投稿审核").withIndex()) {
                if (tab == index) Button(onClick = {}) { Text(label) }
                else OutlinedButton(onClick = { tab = index }) { Text(label) }
            }
            TextButton(onClick = { reload++ }) { Text("刷新") }
        }
        if (!allowed) Text(if (disabledReason == "COMPETITION_STAGE_DISABLED") "当前学段未开放竞赛功能" else "部署方尚未开放竞赛功能")
        if (loading) CircularProgressIndicator()
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        when (tab) {
            0 -> CompetitionBankList(
                documents, kind, scope, tracks, subjectId, trackId, selected,
                onKind = { kind = it },
                onSubject = { subjectId = it; trackId = 0 },
                onTrack = { trackId = it },
                onSelected = { selected = it },
                onOpen = { detail = it },
                onPractice = { items ->
                    state.launch("创建题库练习失败") {
                        val paper = items.singleOrNull { it.kind == "paper" }
                        val response = client.createPractice(
                            paper = paper,
                            problems = if (paper == null) items else emptyList(),
                            requestId = randomUuidV4(),
                        )
                        state.openPracticeSet(response.setId)
                        state.navigate(Screen.Practice)
                    }
                },
            )
            1 -> CompetitionTrackList(tracks, trees, onJoin = { track, joined ->
                state.launch("更新竞赛轨道失败") {
                    client.setEnrollment(track.id, joined)
                    reload++
                }
            }, onTree = { track ->
                state.launch("加载竞赛轨道失败") { trees = trees + (track.id to client.tree(track.id)) }
            })
            else -> Column {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    OutlinedButton(onClick = { scope = if (scope == "mine") "review" else "mine" }) {
                        Text(if (scope == "mine") "我的投稿" else "待我审核")
                    }
                    OutlinedButton(onClick = { editorKind = "problem" }) { Text("题目投稿") }
                    OutlinedButton(onClick = { editorKind = "paper" }) { Text("组卷投稿") }
                    if (canManageReviewers) OutlinedButton(onClick = { showReviewers = true }) { Text("审核资格") }
                }
                CompetitionDocumentList(documents, selected, onSelected = {}, onOpen = { detail = it }, selectable = false)
                if (!canReview && scope == "review") Text("审核队列仅显示当前账号授权范围内的内容", style = MaterialTheme.typography.bodySmall)
            }
        }
    }

    detail?.let { original ->
        CompetitionDocumentDialog(
            client, original, scope, tags,
            onDismiss = { detail = null },
            onChanged = { detail = it; reload++ },
            onEdit = { editor = it },
            onPractice = { items ->
                state.launch("创建题库练习失败") {
                    val paper = items.singleOrNull { it.kind == "paper" }
                    val response = client.createPractice(
                        paper = paper,
                        problems = if (paper == null) items else emptyList(),
                        requestId = randomUuidV4(),
                    )
                    detail = null
                    state.openPracticeSet(response.setId)
                    state.navigate(Screen.Practice)
                }
            },
            onAssign = { editorKind = null; editor = it },
        )
    }
    editorKind?.let { newKind ->
        CompetitionEditorDialog(client, newKind, null, tracks, tags, onDismiss = { editorKind = null }, onSaved = { editorKind = null; reload++ })
    }
    editor?.let { original ->
        if (original.kind == "paper" && scope == "published") {
            CompetitionAssignmentDialog(client, original, state, onDismiss = { editor = null }, onSaved = { editor = null })
        } else {
            CompetitionEditorDialog(client, original.kind, original, tracks, tags, onDismiss = { editor = null }, onSaved = { editor = null; reload++ })
        }
    }
    if (showReviewers) CompetitionReviewerAdminDialog(client, onDismiss = { showReviewers = false })
}

@Composable
private fun CompetitionBankList(
    documents: List<ContentDocument>,
    kind: String,
    scope: String,
    tracks: List<CompetitionTrack>,
    subjectId: Int,
    trackId: Int,
    selected: Set<String>,
    onKind: (String) -> Unit,
    onSubject: (Int) -> Unit,
    onTrack: (Int) -> Unit,
    onSelected: (Set<String>) -> Unit,
    onOpen: (ContentDocument) -> Unit,
    onPractice: (List<ContentDocument>) -> Unit,
) {
    Column {
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            OutlinedButton(onClick = { onKind(if (kind == "problem") "paper" else "problem") }) { Text(if (kind == "problem") "题目" else "试卷") }
            CompetitionDropdown("全部学科", subjectId, listOf(0 to "全部学科") + tracks.map { it.subjectId to it.name }.distinctBy { it.first }, onSubject)
            CompetitionDropdown("全部轨道", trackId, listOf(0 to "全部轨道") + tracks.filter { subjectId == 0 || it.subjectId == subjectId }.map { it.id to it.name }, onTrack)
        }
        CompetitionDocumentList(documents, selected, onSelected, onOpen, selectable = true)
        val chosen = documents.filter { it.id in selected }
        if (chosen.isNotEmpty()) {
            Button(onClick = { onPractice(chosen) }, enabled = chosen.size <= 30) {
                Text("选中 ${chosen.size} 题练习")
            }
        }
        val paper = documents.firstOrNull { it.kind == "paper" }
        if (paper != null) TextButton(onClick = { onPractice(listOf(paper)) }) { Text("开始第一份显示试卷") }
    }
}

@Composable
private fun CompetitionDocumentList(
    documents: List<ContentDocument>,
    selected: Set<String>,
    onSelected: (Set<String>) -> Unit,
    onOpen: (ContentDocument) -> Unit,
    selectable: Boolean,
) {
    if (documents.isEmpty()) Text("暂无内容", modifier = Modifier.padding(8.dp))
    LazyColumn(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        items(documents, key = { it.id }) { document ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (selectable && document.kind == "problem") {
                    Checkbox(checked = document.id in selected, onCheckedChange = { checked ->
                        onSelected(if (checked) selected + document.id else selected - document.id)
                    })
                }
                Column(Modifier.weight(1f)) {
                    Text(document.title, style = MaterialTheme.typography.titleSmall)
                    Text("修订 ${document.revision} · ${document.status}", style = MaterialTheme.typography.bodySmall)
                }
                TextButton(onClick = { onOpen(document) }) { Text("查看") }
            }
        }
    }
}

@Composable
private fun CompetitionTrackList(
    tracks: List<CompetitionTrack>,
    trees: Map<Int, CompetitionTree>,
    onJoin: (CompetitionTrack, Boolean) -> Unit,
    onTree: (CompetitionTrack) -> Unit,
) {
    LazyColumn(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        items(tracks, key = { it.id }) { track ->
            var expanded by remember(track.id) { mutableStateOf(false) }
            Column {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(track.name, style = MaterialTheme.typography.titleSmall)
                        Text(track.reviewStatus, style = MaterialTheme.typography.bodySmall)
                    }
                    Switch(checked = track.joined, onCheckedChange = { onJoin(track, it) })
                    TextButton(onClick = {
                        expanded = !expanded
                        if (expanded && track.id !in trees) onTree(track)
                    }) { Text(if (expanded) "收起" else "目录") }
                }
                if (expanded) {
                    trees[track.id]?.nodes?.forEach { node ->
                        Column(Modifier.padding(start = (node.level * 10).dp)) {
                            Text(node.name, style = MaterialTheme.typography.bodyMedium)
                            if (node.summary.isNotBlank()) Text(node.summary, style = MaterialTheme.typography.bodySmall)
                        }
                    } ?: CircularProgressIndicator()
                }
            }
        }
    }
}

@Composable
private fun CompetitionDocumentDialog(
    client: CompetitionClient,
    original: ContentDocument,
    scope: String,
    tags: List<CompetitionTag>,
    onDismiss: () -> Unit,
    onChanged: (ContentDocument) -> Unit,
    onEdit: (ContentDocument) -> Unit,
    onPractice: (List<ContentDocument>) -> Unit,
    onAssign: (ContentDocument) -> Unit,
) {
    val coroutineScope = rememberCoroutineScope()
    var document by remember(original.id) { mutableStateOf(original) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(original.id) {
        runCatching { client.document(original.id, original.kind) }.onSuccess { document = it }
    }
    fun action(name: String, extra: kotlinx.serialization.json.JsonObject = kotlinx.serialization.json.JsonObject(emptyMap())) {
        busy = true
        coroutineScope.launch(kotlinx.coroutines.Dispatchers.Main) {
            runCatching { client.action(name, document, extra) }.onSuccess {
                document = it
                onChanged(it)
            }.onFailure { error = it.message }
            busy = false
        }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(document.title) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text("修订 ${document.revision} · ${document.status} · ${document.origin}")
                if (document.reviewNote.isNotBlank()) Text("审核意见：${document.reviewNote}")
                document.problem?.let { problem ->
                    Text(problem.stem.text, style = MaterialTheme.typography.titleMedium)
                    problem.codeBlocks.forEach { Text(it.source, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace) }
                    problem.parts.forEach { part ->
                        Spacer(Modifier.height(8.dp))
                        Text("${part.label} · ${part.maxScore} 分 · ${part.answerType}")
                        Text(part.prompt.text)
                        if (part.options.isNotEmpty()) Text("选项：${part.options.joinToString(" / ")}")
                        if (part.answer.isNotBlank()) Text("参考答案：${part.answer}")
                        if (part.solution.isNotBlank()) Text("解析：${part.solution}")
                    }
                    Text("来源：${problem.provenance["source_title"]}")
                    Text("许可：${problem.rights["license"]}")
                    TextButton(onClick = {
                        busy = true
                        coroutineScope.launch(kotlinx.coroutines.Dispatchers.Main) {
                            runCatching { client.document(document.id, document.kind, reveal = true) }
                                .onSuccess { document = it }.onFailure { error = it.message }
                            busy = false
                        }
                    }) { Text("展开答案与解析") }
                }
                document.paper?.let { paper ->
                    Text("${paper.year} · ${paper.round} · ${paper.durationMinutes} 分钟")
                    Text(paper.instructions)
                    paper.sections.forEach { Text("${it.title}：${it.items.size} 道题") }
                    Text("许可：${paper.rights["license"]}")
                    if (scope == "published") {
                        TextButton(onClick = { onPractice(listOf(document)) }) { Text("开始整套练习") }
                        TextButton(onClick = { onAssign(document) }) { Text("布置为作业") }
                    }
                }
                if (document.status == "draft" || document.status == "changes_requested") {
                    TextButton(onClick = { onEdit(document) }) { Text("编辑新修订") }
                    if (scope == "mine") TextButton(onClick = { action("submit") }) { Text("提交独立审核") }
                }
                if (scope == "review" && document.status == "in_review") {
                    TextButton(onClick = {
                        val proposals = document.problem?.proposedTags.orEmpty()
                        action("review", buildJsonObject {
                            put("decision", "approve")
                            put("comment", "已核对内容、答案、来源与权利声明")
                            put("tag_resolutions", buildJsonArray {
                                proposals.forEach { tag -> add(buildJsonObject { put("key", tag.key); put("decision", "accept") }) }
                            })
                        })
                    }) { Text("批准") }
                    TextButton(onClick = {
                        action("review", buildJsonObject {
                            put("decision", "request_changes")
                            put("comment", "请根据审核意见修改后重新提交")
                        })
                    }) { Text("要求修改") }
                }
                if (scope == "review" && document.status == "approved") TextButton(onClick = { action("publish") }) { Text("发布") }
                if (busy) CircularProgressIndicator()
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("关闭") } },
    )
}

@Composable
private fun CompetitionAssignmentDialog(
    client: CompetitionClient,
    paper: ContentDocument,
    state: AppState,
    onDismiss: () -> Unit,
    onSaved: () -> Unit,
) {
    var classes by remember { mutableStateOf<List<SchoolClass>>(emptyList()) }
    var classId by remember { mutableStateOf("") }
    var title by remember(paper.id) { mutableStateOf(paper.title) }
    var review by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) {
        runCatching { state.listMyClasses() }.onSuccess { classes = it.filter { item -> item.myRole == "TEACHER" } }
            .onFailure { error = it.message }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("布置题库试卷作业") },
        text = {
            Column {
                OutlinedTextField(title, { title = it }, label = { Text("作业标题") })
                CompetitionDropdown("选择班级", classId, listOf("" to "请选择") + classes.map { it.id to it.name }, { classId = it })
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Switch(review, { review = it })
                    Text("允许教师人工评分（仍需学生分享作答）")
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                state.launch("布置题库作业失败") {
                    client.createAssignment(classId, title, paper, review)
                    onSaved()
                }
            }, enabled = classId.isNotBlank() && title.isNotBlank()) { Text("派发") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}


@Composable
private fun <T> CompetitionDropdown(
    label: String,
    value: T,
    options: List<Pair<T, String>>,
    onSelect: (T) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    val current = options.firstOrNull { it.first == value }?.second ?: label
    androidx.compose.foundation.layout.Box {
        OutlinedButton(onClick = { expanded = true }) { Text(current) }
        androidx.compose.material3.DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            options.forEach { option ->
                androidx.compose.material3.DropdownMenuItem(
                    text = { Text(option.second) },
                    onClick = {
                        onSelect(option.first)
                        expanded = false
                    },
                )
            }
        }
    }
}
