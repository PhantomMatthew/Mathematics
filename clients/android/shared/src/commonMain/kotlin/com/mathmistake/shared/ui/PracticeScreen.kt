package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.knowledge.KnowledgeNode
import com.mathmistake.shared.model.PracticeItemView
import com.mathmistake.shared.model.PracticeResultItem
import com.mathmistake.shared.model.PracticeSet
import com.mathmistake.shared.model.PracticeSetDetail
import com.mathmistake.shared.model.PracticeSetResult
import com.mathmistake.shared.model.PracticeSetStatus
import com.mathmistake.shared.model.PracticeSource
import com.mathmistake.shared.model.SubmitAnswersResponse
import kotlinx.coroutines.delay
import kotlin.time.TimeSource

/**
 * 练习屏（在线 REST，协议 §7；openapi.yaml practice 域）：
 * 列表（GENERATING 轮询 + 游标分页）→ 创建（MANUAL 手选错题 / KP 按知识点 / SMART 智能组卷）
 * → 答题（一题一页，可选倒计时）→ 交卷 → 成绩单（LLM 判分中可手动刷新）。
 * @param wide 宽屏（maxWidth ≥ 840dp，见 AdaptiveLayout.kt）：答题页双栏（左题目导航/右当前题）。
 */
@Composable
fun PracticeScreen(state: AppState, wide: Boolean = false) {
    val detail by state.practiceDetail.collectAsState()
    val current = detail
    if (current == null) PracticeListScreen(state) else PracticeSetScreen(state, current, wide)
}

// ========== 列表 / 创建 ==========

@Composable
private fun PracticeListScreen(state: AppState) {
    val sets by state.practiceSets.collectAsState()
    val nextCursor by state.practiceNextCursor.collectAsState()
    val busy by state.busy.collectAsState()
    var createMode by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(Unit) { state.refreshPracticeSets() }

    Column(Modifier.fillMaxSize()) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onClick = { createMode = PracticeSource.MANUAL; state.refreshMistakes() }, enabled = !busy) {
                Text("从错题组卷")
            }
            OutlinedButton(
                onClick = { createMode = PracticeSource.KP; state.refreshKnowledgeForest() },
                enabled = !busy,
            ) { Text("按知识点") }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = { createMode = PracticeSource.SMART }, enabled = !busy) { Text("智能组卷") }
            OutlinedButton(onClick = { state.navigate(Screen.Competition) }, enabled = !busy) { Text("竞赛题库") }
            TextButton(onClick = { state.refreshPracticeSets() }, enabled = !busy) { Text("刷新") }
        }
        Spacer(Modifier.height(8.dp))
        createMode?.let { mode ->
            CreateSetForm(state, mode, onDone = { createMode = null })
            Spacer(Modifier.height(8.dp))
        }
        if (sets.isEmpty()) {
            Text("暂无练习套卷", style = MaterialTheme.typography.bodySmall)
        } else {
            LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                items(sets, key = { it.id }) { set -> PracticeSetRow(state, set) }
                if (nextCursor != null) {
                    item(key = "load-more") {
                        OutlinedButton(onClick = { state.loadMorePracticeSets() }, enabled = !busy) {
                            Text(if (busy) "加载中…" else "加载更多")
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PracticeSetRow(state: AppState, set: PracticeSet) {
    Column(Modifier.fillMaxWidth()) {
        Text(set.title.ifBlank { "练习套卷" }, style = MaterialTheme.typography.titleMedium)
        Text(
            "状态 ${practiceStatusLabel(set.status)} · ${set.totalCount} 题 · 来源 ${set.source}" +
                (set.timeLimitS?.let { " · 限时 ${it / 60} 分钟" } ?: "") +
                (set.score?.let { " · 得分 $it" } ?: ""),
            style = MaterialTheme.typography.bodySmall,
        )
        when (set.status) {
            PracticeSetStatus.GENERATING ->
                Text("生成中…", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.secondary)
            PracticeSetStatus.FAILED ->
                Text("生成失败，请重新创建套卷", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
            else -> TextButton(onClick = { state.openPracticeSet(set.id) }) {
                Text(if (set.status == PracticeSetStatus.FINISHED) "查看成绩单" else "开始 / 继续作答")
            }
        }
    }
}

@Composable
private fun CreateSetForm(state: AppState, mode: String, onDone: () -> Unit) {
    val mistakes by state.mistakes.collectAsState()
    val forest by state.knowledgeForest.collectAsState()
    val busy by state.busy.collectAsState()
    var selected by remember(mode) { mutableStateOf(setOf<String>()) }
    var selectedKpId by remember(mode) { mutableStateOf<Long?>(null) }
    var pointMenu by remember(mode) { mutableStateOf(false) }
    var perMistake by remember(mode) { mutableIntStateOf(2) }
    var timeLimitText by remember(mode) { mutableStateOf("") }
    var showArchived by remember(mode) { mutableStateOf(false) }
    val points = forest.flatMap { practiceKnowledgePoints(it.roots) }
    val sourceValid = when (mode) {
        PracticeSource.MANUAL -> selected.isNotEmpty()
        PracticeSource.KP -> points.any { it.id == selectedKpId }
        else -> true
    }

    Column(Modifier.fillMaxWidth().padding(8.dp)) {
        Text(
            when (mode) {
                PracticeSource.MANUAL -> "从错题选择（每道错题生成变式）"
                PracticeSource.KP -> "按知识点生成专项练习"
                else -> "智能组卷（服务端按掌握度选题）"
            },
            style = MaterialTheme.typography.titleMedium,
        )
        Text("体育、艺术、劳动、技术等实践类学科的文字练习仅用于知识理解与反思，不自动评定体能、艺术表现或操作技能。", style = MaterialTheme.typography.bodySmall)
        Spacer(Modifier.height(8.dp))
        if (mode == PracticeSource.MANUAL) {
            if (mistakes.isEmpty()) {
                Text("本地暂无错题可组卷", style = MaterialTheme.typography.bodySmall)
            } else {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    androidx.compose.material3.Switch(checked = showArchived, onCheckedChange = { showArchived = it })
                    Text("显示已归档", style = MaterialTheme.typography.bodySmall)
                }
                val candidates = manualPickCandidates(mistakes, showArchived, selected)
                LazyColumn(Modifier.height(200.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    items(candidates, key = { it.id }) { m ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(
                                checked = m.id in selected,
                                onCheckedChange = { selected = if (it) selected + m.id else selected - m.id },
                            )
                            Text(
                                (if (m.isArchived) "[已归档] " else "") + m.content.stemText.ifBlank { m.id }.take(40),
                                style = MaterialTheme.typography.bodySmall,
                            )
                        }
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
        } else if (mode == PracticeSource.KP) {
            Box {
                OutlinedButton(onClick = { pointMenu = true }, enabled = points.isNotEmpty() && !busy) {
                    Text(points.firstOrNull { it.id == selectedKpId }?.name ?: "选择知识点")
                }
                DropdownMenu(expanded = pointMenu, onDismissRequest = { pointMenu = false }) {
                    for (point in points) {
                        DropdownMenuItem(
                            text = { Text(point.name) },
                            onClick = { selectedKpId = point.id; pointMenu = false },
                        )
                    }
                }
            }
            if (points.isEmpty()) Text("本地知识目录为空，请先同步知识目录", style = MaterialTheme.typography.bodySmall)
            Spacer(Modifier.height(8.dp))
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("每题变式数", style = MaterialTheme.typography.bodySmall)
            for (n in 1..5) {
                if (n == perMistake) {
                    Button(onClick = {}) { Text("$n") }
                } else {
                    OutlinedButton(onClick = { perMistake = n }) { Text("$n") }
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        OutlinedTextField(
            value = timeLimitText,
            onValueChange = { timeLimitText = it.filter(Char::isDigit) },
            label = { Text("计时秒数（留空不限时）") },
        )
        Spacer(Modifier.height(8.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(
                onClick = {
                    state.createPracticeSet(
                        source = mode,
                        mistakeIds = selected.toList(),
                        kpId = selectedKpId,
                        perMistake = perMistake,
                        timeLimitS = timeLimitText.toIntOrNull(),
                    )
                    onDone()
                },
                enabled = !busy && sourceValid,
            ) { Text("创建套卷") }
            TextButton(onClick = onDone) { Text("取消") }
        }
    }
}

private fun practiceKnowledgePoints(roots: List<KnowledgeNode>): List<com.mathmistake.shared.model.KnowledgePoint> =
    roots.flatMap { listOf(it.point) + practiceKnowledgePoints(it.children) }

// ========== 套卷详情（答题 / 交卷 / 成绩）==========

@Composable
private fun PracticeSetScreen(state: AppState, detail: PracticeSetDetail, wide: Boolean) {
    val submission by state.practiceSubmission.collectAsState()
    val result by state.practiceResult.collectAsState()
    Column(Modifier.fillMaxSize()) {
        TextButton(onClick = { state.closePracticeSet() }) { Text("← 返回列表") }
        when {
            result != null -> PracticeResultScreen(state, result!!)
            submission != null -> SubmissionScreen(state, detail.set.id, submission!!)
            detail.set.status == PracticeSetStatus.GENERATING ->
                Text("套卷生成中…（自动刷新）", style = MaterialTheme.typography.bodyMedium)
            detail.set.status == PracticeSetStatus.FAILED ->
                Text("套卷生成失败，请重新创建", color = MaterialTheme.colorScheme.error)
            else -> AnsweringScreen(state, detail, wide)
        }
    }
}

@Composable
private fun SubmissionScreen(state: AppState, setId: String, submission: SubmitAnswersResponse) {
    val busy by state.busy.collectAsState()
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Text("交卷成功", style = MaterialTheme.typography.headlineSmall)
        Spacer(Modifier.height(8.dp))
        Text("初步得分 ${submission.preliminaryScore}（客观题已判 ${submission.gradedAuto} 题）")
        if (submission.pendingLlm > 0) {
            Text(
                "${submission.pendingLlm} 道主观题 LLM 判分中，稍后可在成绩单刷新",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.secondary,
            )
        }
        Spacer(Modifier.height(16.dp))
        Button(onClick = { state.loadPracticeResult(setId) }, enabled = !busy) { Text("查看成绩单") }
    }
}

// ========== 答题 ==========

@Composable
private fun AnsweringScreen(state: AppState, detail: PracticeSetDetail, wide: Boolean) {
    val items = remember(detail.set.id) { detail.items.sortedBy { it.seq } }
    val draft = remember(detail.set.id) { PracticeDraft() }
    var index by remember(detail.set.id) { mutableIntStateOf(0) }
    val item = items.getOrNull(index) ?: return

    // 一题一页：切题结算上一题作答时长
    LaunchedEffect(index) { draft.focus(item.itemId) }

    if (wide) {
        // 宽屏双栏：左题目导航（序号 + 已作答标记，点击跳题），右当前题
        Row(Modifier.fillMaxSize()) {
            LazyColumn(Modifier.width(160.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                itemsIndexed(items, key = { _, navItem -> navItem.itemId }) { i, navItem ->
                    val answered = draft.answerOf(navItem.itemId).isNotBlank()
                    if (i == index) {
                        Button(onClick = {}, modifier = Modifier.fillMaxWidth()) { Text("第 ${i + 1} 题") }
                    } else {
                        OutlinedButton(onClick = { index = i }, modifier = Modifier.fillMaxWidth()) {
                            Text("第 ${i + 1} 题" + if (answered) " ✓" else "")
                        }
                    }
                }
            }
            Column(Modifier.weight(1f).padding(start = 16.dp)) {
                QuestionPane(state, detail, items, item, index, draft, onIndexChange = { index = it })
            }
        }
    } else {
        // 窄屏：维持原单栏一题一页
        Column(Modifier.fillMaxSize()) {
            QuestionPane(state, detail, items, item, index, draft, onIndexChange = { index = it })
        }
    }
}

/**
 * 当前题作答区（宽窄共用）：倒计时（可选）→ 进度 → 题干 → 作答输入 → 翻页/交卷。
 * 计时归零自动交卷；交卷后本区不再渲染（submission 状态由上层切换子屏）。
 */
@Composable
private fun QuestionPane(
    state: AppState,
    detail: PracticeSetDetail,
    items: List<PracticeItemView>,
    item: PracticeItemView,
    index: Int,
    draft: PracticeDraft,
    onIndexChange: (Int) -> Unit,
) {
    val busy by state.busy.collectAsState()
    var submitted by remember(detail.set.id) { mutableStateOf(false) }

    // 计时模式：本地倒计时，归零自动交卷
    val timeLimitS = detail.set.timeLimitS
    if (timeLimitS != null) {
        val startMark = remember(detail.set.id) { TimeSource.Monotonic.markNow() }
        var elapsedS by remember(detail.set.id) { mutableLongStateOf(0) }
        LaunchedEffect(detail.set.id) {
            while (true) {
                delay(1_000)
                elapsedS = startMark.elapsedNow().inWholeSeconds
            }
        }
        val remaining = timeLimitS - elapsedS
        // 计时归零自动交卷：副作用移入 LaunchedEffect（组合体内直接发起会随重组重复触发）
        val timeUp = remaining <= 0
        LaunchedEffect(timeUp) {
            if (timeUp && !submitted) {
                submitted = true
                state.submitPractice(detail.set.id, draft.export(items))
            }
        }
        Text(
            "剩余 ${remaining / 60}:${(remaining % 60).toString().padStart(2, '0')}",
            style = MaterialTheme.typography.titleMedium,
            color = if (remaining <= 60) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface,
        )
        Spacer(Modifier.height(8.dp))
    }

    Text("第 ${index + 1} / ${items.size} 题 ${item.partLabel} · ${item.maxScore} 分 · 已作答 ${draft.answeredCount}", style = MaterialTheme.typography.bodySmall)
    Spacer(Modifier.height(8.dp))
    Text(item.problem.stemText, style = MaterialTheme.typography.titleMedium)
    if (item.problem.stemLatex.isNotBlank()) {
        MathFormula(item.problem.stemLatex, fontSize = MaterialTheme.typography.titleMedium.fontSize)
    }
    if (item.problem.partPromptText.isNotBlank()) Text(item.problem.partPromptText, style = MaterialTheme.typography.titleSmall)
    if (item.problem.partPromptLatex.isNotBlank()) {
        MathFormula(item.problem.partPromptLatex, fontSize = MaterialTheme.typography.titleMedium.fontSize)
    }
    item.problem.codeBlocks.forEach { block ->
        Text(block.source, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace)
    }
    var imageBytes by remember(item.itemId) { mutableStateOf<Map<String, ByteArray>>(emptyMap()) }
    LaunchedEffect(item.itemId) {
        val identity = state.notebookScope() ?: return@LaunchedEffect
        item.problem.images.forEach { reference ->
            runCatching { state.notebookImage(reference, identity) }.onSuccess { bytes ->
                imageBytes = imageBytes + (reference to bytes)
            }
        }
    }
    item.problem.images.forEach { reference ->
        imageBytes[reference]?.let { SheetImagePreview(it, 0) }
    }
    Spacer(Modifier.height(8.dp))

    var textAnswer by remember(item.itemId) { mutableStateOf(draft.answerOf(item.itemId)) }
    if (item.problem.options.isEmpty()) {
        // 主观题：文本输入
        OutlinedTextField(
            value = textAnswer,
            onValueChange = {
                textAnswer = it
                draft.answer(item.itemId, it)
            },
            label = { Text("作答") },
            modifier = Modifier.fillMaxWidth(),
        )
    } else {
        // 客观题：选项单选（提交 key）
        for (opt in item.problem.options) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                RadioButton(
                    selected = textAnswer == opt.key,
                    onClick = {
                        textAnswer = opt.key
                        draft.answer(item.itemId, opt.key)
                    },
                )
                Text("${opt.key}. ${opt.text}", style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
    Spacer(Modifier.height(16.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedButton(onClick = { onIndexChange(index - 1) }, enabled = index > 0) { Text("上一题") }
        OutlinedButton(onClick = { onIndexChange(index + 1) }, enabled = index < items.lastIndex) { Text("下一题") }
        Spacer(Modifier.weight(1f))
        Button(
            onClick = {
                if (!submitted) {
                    submitted = true
                    state.submitPractice(detail.set.id, draft.export(items))
                }
            },
            enabled = !busy,
        ) { Text("交卷") }
    }
}

// ========== 成绩单 ==========

@Composable
private fun PracticeResultScreen(state: AppState, result: PracticeSetResult) {
    val busy by state.busy.collectAsState()
    var addedItems by remember(result.set.id) { mutableStateOf(setOf<String>()) }
    var reportedProblems by remember(result.set.id) { mutableStateOf(setOf<String>()) }
    var reportingProblem by remember(result.set.id) { mutableStateOf<PracticeResultItem?>(null) }
    val pendingLlm = result.items.count { resultVerdict(it) == ResultVerdict.PENDING }

    Column(Modifier.fillMaxSize()) {
        Text(
            resultSummary(result),
            style = MaterialTheme.typography.titleMedium,
        )
        if (pendingLlm > 0) {
            OutlinedButton(onClick = { state.loadPracticeResult(result.set.id) }, enabled = !busy) {
                Text("刷新判分结果")
            }
        }
        Spacer(Modifier.height(8.dp))
        LazyColumn(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            items(result.items.sortedBy { it.seq }, key = { it.itemId }) { item ->
                PracticeResultRow(
                    item = item,
                    finished = result.set.status == PracticeSetStatus.FINISHED,
                    added = item.itemId in addedItems,
                    reported = item.problem.id in reportedProblems,
                    onAdded = {
                        addedItems = addedItems + item.itemId
                        state.practiceItemToMistake(item.itemId)
                    },
                    onReport = { reportingProblem = item },
                )
            }
        }
    }
    reportingProblem?.let { item ->
        PracticeProblemReportDialog(
            busy = busy,
            onDismiss = { if (!busy) reportingProblem = null },
            onSubmit = { reason, categories ->
                state.reportPracticeProblem(item.problem.id, reason, categories) {
                    reportedProblems = reportedProblems + item.problem.id
                    reportingProblem = null
                }
            },
        )
    }
}

@Composable
private fun PracticeResultRow(
    item: PracticeResultItem,
    finished: Boolean,
    added: Boolean,
    reported: Boolean,
    onAdded: () -> Unit,
    onReport: () -> Unit,
) {
    val verdict = resultVerdict(item)
    Column(Modifier.fillMaxWidth()) {
        Text(
            "第 ${item.seq} 题 ${item.partLabel} · ${verdictLabel(item)} · ${if (item.gradedBy == "LLM") "LLM 判分" else "自动判分"} · ${item.maxScore} 分",
            style = MaterialTheme.typography.titleSmall,
            modifier = Modifier.semantics { contentDescription = verdictAccessibility(item) },
            color = when (verdict) {
                ResultVerdict.CORRECT -> MaterialTheme.colorScheme.primary
                ResultVerdict.PARTIAL -> MaterialTheme.colorScheme.tertiary
                ResultVerdict.WRONG -> MaterialTheme.colorScheme.error
                ResultVerdict.PENDING -> MaterialTheme.colorScheme.secondary
            },
        )
        if (verdict == ResultVerdict.PARTIAL && item.rubric.isNotEmpty()) {
            Column(Modifier.padding(start = 8.dp)) {
                item.rubric.forEach { p ->
                    Text(
                        rubricLine(p),
                        style = MaterialTheme.typography.bodySmall,
                        color = if (p.awarded) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error,
                        modifier = Modifier.semantics { contentDescription = rubricAccessibility(p) },
                    )
                }
            }
        }
        Text(item.problem.content.stemText, style = MaterialTheme.typography.bodyMedium)
        if (item.problem.content.stemLatex.isNotBlank()) {
            MathFormula(item.problem.content.stemLatex)
        }
        if (item.problem.content.partPromptText.isNotBlank()) Text("小问：${item.problem.content.partPromptText}")
        item.problem.content.codeBlocks.forEach { Text(it.source, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace) }
        if (item.provisional) Text("暂定得分，可能仍需人工复核", style = MaterialTheme.typography.bodySmall)
        item.review?.let { Text("教师评分：${(it.scoreRatio * 100).toInt()}% · ${it.comment}", style = MaterialTheme.typography.bodySmall) }
        Text("我的作答：${item.userAnswer.ifBlank { "（未作答）" }}", style = MaterialTheme.typography.bodySmall)
        item.visibleGradingComment(finished)?.let { feedback ->
            Text("判分反馈：$feedback", style = MaterialTheme.typography.bodySmall)
        }
        if (finished && item.problem.content.answer.isNotBlank()) {
            Text("参考答案：${item.problem.content.answer}", style = MaterialTheme.typography.bodySmall)
        }
        if (finished && item.problem.content.analysis.isNotBlank()) {
            Text("解析：${item.problem.content.analysis}", style = MaterialTheme.typography.bodySmall)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (verdict == ResultVerdict.WRONG || verdict == ResultVerdict.PARTIAL) {
                TextButton(onClick = onAdded, enabled = !added) {
                    Text(if (added) "已加入错题本" else "加入错题本")
                }
            }
            if (item.problem.id.isNotBlank()) {
                TextButton(onClick = onReport, enabled = !reported) {
                    Text(if (reported) "已举报" else "举报题目")
                }
            }
        }
    }
}

@Composable
private fun PracticeProblemReportDialog(
    busy: Boolean,
    onDismiss: () -> Unit,
    onSubmit: (String, List<String>) -> Unit,
) {
    var reason by remember { mutableStateOf("") }
    var categories by remember { mutableStateOf(setOf("OTHER")) }
    val labels = mapOf(
        "WRONG_ANSWER" to "答案错误",
        "BAD_STEM" to "题干问题",
        "DUPLICATE" to "重复题目",
        "OTHER" to "其他",
    )
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("举报题目") },
        text = {
            Column {
                for ((category, label) in labels) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(
                            checked = category in categories,
                            onCheckedChange = { checked ->
                                categories = if (checked) categories + category else categories - category
                            },
                            enabled = !busy,
                        )
                        Text(label)
                    }
                }
                OutlinedTextField(
                    value = reason,
                    onValueChange = { reason = it },
                    label = { Text("补充说明（可选）") },
                    supportingText = { Text("${reason.length} / 500") },
                    isError = reason.length > 500,
                    enabled = !busy,
                )
            }
        },
        confirmButton = {
            Button(
                onClick = { onSubmit(reason, labels.keys.filter { it in categories }) },
                enabled = !busy && categories.isNotEmpty() && reason.length <= 500,
            ) { Text(if (busy) "提交中…" else "提交举报") }
        },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !busy) { Text("取消") } },
    )
}

private fun practiceStatusLabel(status: String): String = when (status) {
    PracticeSetStatus.GENERATING -> "生成中"
    PracticeSetStatus.READY -> "待开始"
    PracticeSetStatus.IN_PROGRESS -> "作答中"
    PracticeSetStatus.FINISHED -> "已完成"
    PracticeSetStatus.FAILED -> "生成失败"
    else -> status
}
