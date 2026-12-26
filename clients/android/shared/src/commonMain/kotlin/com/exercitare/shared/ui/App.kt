package com.exercitare.shared.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.exercitare.shared.model.Mistake
import com.exercitare.shared.model.BATCH_MAX_IDS
import com.exercitare.shared.model.BatchAction
import com.exercitare.shared.model.MistakeContent
import com.exercitare.shared.model.Tag
import com.exercitare.shared.review.Grade

/**
 * 双端共用界面骨架：登录 / 今日复习 / 错题列表 / 录入 / 练习 / 知识图谱 / 统计 / 导出。
 * @param onCapture 选图的平台能力入口（Android=Photo Picker，Desktop=文件选择）；
 *   平台拿到图片字节后回调 AppState.onCaptureImage 走录入链路（ARCHITECTURE.md §5）。
 * @param onOpenUrl 打开链接的平台能力入口（Android=Intent.ACTION_VIEW，Desktop=Desktop.browse）；
 *   导出 DONE 的 download_url 为预签名 GET（免 Bearer），交给系统浏览器/查看器。
 */
@Composable
fun App(state: AppState, onCapture: () -> Unit = {}, onOpenUrl: (String) -> Unit = {}, onCamera: (() -> Unit)? = null) {
    val screen by state.screen.collectAsState()
    val error by state.error.collectAsState()
    val busy by state.busy.collectAsState()
    val focusControls by state.focusControls.collectAsState()
    val focusSession by state.focusSession.collectAsState()

    ExercitareTheme {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val wide = isWideLayout(maxWidth.value)
            if (screen == Screen.Login) {
                LoginScreen(state)
                return@BoxWithConstraints
            }
            val shellDestination = when (screen) {
                Screen.Classes, Screen.Family -> Screen.Community
                else -> screen
            }
            ExercitareShell(
                current = shellDestination,
                wide = wide,
                onNavigate = { destination -> navigateExercitare(state, destination) },
            ) {
                Column(Modifier.fillMaxSize()) {
                    FocusHost(state)
                    error?.let {
                        Text(
                            it,
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                            color = MaterialTheme.colorScheme.error,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                    if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                    Box(Modifier.weight(1f)) {
                        if (focusControls && focusSession != null) {
                            ExercitarePage { FocusWorkspace(focusSession!!, state, onBack = { state.focusControls.value = false }) }
                        } else when (screen) {
                            Screen.Home -> ExercitareHomePage(state, wide)
                            Screen.Tutor -> ExercitareTutorPage(state)
                            Screen.More -> ExercitareMorePage { destination -> navigateExercitare(state, destination) }
                            Screen.Community -> ExercitareCommunityPage { destination -> navigateExercitare(state, destination) }
                            Screen.ModelPrivacy -> ExercitareModelPrivacyPage()
                            Screen.TodayReview -> ExercitarePage { ConstrainedWidth(wide) { TodayReviewScreen(state) } }
                            Screen.Mistakes -> ExercitarePage { MistakeListScreen(state, wide) }
                            Screen.Capture -> ExercitarePage { ConstrainedWidth(wide) { CaptureScreen(state, onCapture, onCamera = onCamera ?: onCapture) } }
                            Screen.Practice -> ExercitarePage { PracticeScreen(state, wide) }
                            Screen.Competition -> ExercitarePage { ConstrainedWidth(wide) { CompetitionWorkspace(state) } }
                            Screen.Knowledge -> ExercitarePage { ConstrainedWidth(wide) { KnowledgeScreen(state) } }
                            Screen.Library -> TextbookLibraryWorkspace(state, onAskTutor = { question -> state.openTutor(question) })
                            Screen.LearningPlan -> NotebookWorkspace(state, initialSection = "plans")
                            Screen.Stats -> ExercitarePage { ConstrainedWidth(wide) { StatsScreen(state) } }
                            Screen.Export -> ExercitarePage { ConstrainedWidth(wide) { ExportScreen(state, onOpenUrl) } }
                            Screen.Settings -> ExercitarePage { ConstrainedWidth(wide) { SettingsScreen(state) } }
                            Screen.Family -> ExercitarePage { ConstrainedWidth(wide) { FamilyWorkspace(state, onCapture) } }
                            Screen.Profile -> ExercitarePage { ConstrainedWidth(wide) { ProfileScreen(state) } }
                            Screen.Curricula -> ExercitarePage { ConstrainedWidth(wide) { CurriculaScreen(state) } }
                            Screen.Notifications -> ExercitarePage { ConstrainedWidth(wide) { NotificationSettingsScreen(state) } }
                            Screen.Classes -> ExercitarePage { ConstrainedWidth(wide) { ClassesScreen(state) } }
                            Screen.Notebook -> ExercitarePage { NotebookWorkspace(state) }
                            Screen.SheetImport -> ExercitarePage { ConstrainedWidth(wide) { SheetImportScreen(state) } }
                            Screen.Login -> Unit
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ExercitarePage(content: @Composable () -> Unit) {
    Box(Modifier.fillMaxSize().padding(16.dp), content = { content() })
}

private fun navigateExercitare(state: AppState, destination: Screen) {
    state.focusControls.value = false
    if (destination == Screen.Tutor) state.openTutor() else state.navigate(destination)
    when (destination) {
        Screen.TodayReview -> state.refreshToday()
        Screen.Mistakes -> { state.refreshMistakes(); state.refreshTags() }
        Screen.Practice -> state.refreshPracticeSets()
        Screen.Capture -> state.refreshSubjects()
        Screen.Knowledge -> state.refreshKnowledge()
        Screen.Export -> state.refreshExports()
        Screen.Classes -> state.refreshClasses()
        else -> Unit
    }
}

@Composable
private fun SettingsScreen(state: AppState) {
    val busy by state.busy.collectAsState()
    var confirmDeletion by remember { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("设置", style = MaterialTheme.typography.titleLarge)
        OutlinedButton(onClick = { state.navigate(Screen.Family) }, enabled = !busy) { Text("家庭与家长") }
        OutlinedButton(onClick = { state.openNotebook() }, enabled = !busy) { Text("笔记与学习工作区") }
        OutlinedButton(onClick = { state.openProfile() }, enabled = !busy) { Text("个人资料") }
        OutlinedButton(onClick = { state.openCurricula() }, enabled = !busy) { Text("教材版本") }
        OutlinedButton(onClick = { state.openNotificationSettings() }, enabled = !busy) { Text("通知与免打扰") }
        OutlinedButton(onClick = { state.logout() }, enabled = !busy) { Text("退出登录") }
        OutlinedButton(onClick = { confirmDeletion = true }, enabled = !busy) {
            Text("注销账号", color = MaterialTheme.colorScheme.error)
        }
    }
    if (confirmDeletion) {
        AlertDialog(
            onDismissRequest = { confirmDeletion = false },
            title = { Text("确定注销账号？") },
            text = { Text("账号将停用，成功后清空本机登录凭据、错题和同步缓存。恢复账号须遵循服务端冷静期规则。") },
            confirmButton = {
                TextButton(onClick = {
                    confirmDeletion = false
                    state.deleteAccount()
                }) { Text("确认注销", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(onClick = { confirmDeletion = false }) { Text("取消") }
            },
        )
    }
}

@Composable
private fun LoginScreen(state: AppState) {
    var learner by remember { mutableStateOf(false) }
    if (learner) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp)) {
            OutlinedButton(onClick = { learner = false }) { Text("返回手机号登录") }
            LearnerLogin(state)
        }
        return
    }
    var phone by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    val coolingRestore by state.coolingRestore.collectAsState()
    Column(
        Modifier.fillMaxSize(),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text("Exercitare", style = MaterialTheme.typography.headlineMedium)
        Spacer(Modifier.height(24.dp))
        OutlinedTextField(value = phone, onValueChange = { phone = it }, label = { Text("手机号") })
        Spacer(Modifier.height(8.dp))
        OutlinedTextField(
            value = code,
            onValueChange = { code = it },
            label = { Text("短信验证码") },
            visualTransformation = PasswordVisualTransformation(),
        )
        Spacer(Modifier.height(16.dp))
        Button(onClick = { state.login(phone, code) }, enabled = phone.isNotBlank() && code.length in 4..6) {
            Text("登录 / 注册")
        }
        OutlinedButton(onClick = { learner = true }) { Text("独立学习账号登录 / 接收托管档案") }
        Text("未注册自动注册（POST /auth/sms-code → /auth/login）", style = MaterialTheme.typography.bodySmall)
    }
    // 注销冷静期恢复确认：message 为服务端原文（含剩余天数）；取消仅关弹窗，验证码输入保留
    coolingRestore?.let { prompt ->
        AlertDialog(
            onDismissRequest = { state.dismissRestorePrompt() },
            title = { Text("恢复账号") },
            text = { Text(prompt.message) },
            confirmButton = {
                Button(onClick = { state.confirmRestoreLogin() }) { Text("恢复账号并登录") }
            },
            dismissButton = {
                TextButton(onClick = { state.dismissRestorePrompt() }) { Text("取消") }
            },
        )
    }
}

@Composable
private fun TodayReviewScreen(state: AppState) {
    val today by state.today.collectAsState()
    val items = today?.items.orEmpty()
    if (items.isEmpty()) {
        PlaceholderScreen("今日复习", "暂无到期复习项（本地到期队列，§9.3 离线可用）")
        return
    }
    LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        items(items, key = { it.plan.id }) { item ->
            Column(Modifier.fillMaxWidth()) {
                Text(
                    item.mistake?.content?.stemText?.ifBlank { "（OCR 识别中）" } ?: item.plan.mistakeId,
                    style = MaterialTheme.typography.titleMedium,
                )
                item.mistake?.content?.stemLatex?.takeIf { it.isNotBlank() }?.let {
                    MathFormula(it, fontSize = MaterialTheme.typography.titleMedium.fontSize)
                }
                Text(
                    "间隔 ${item.plan.intervalDays} 天 · 已复习 ${item.plan.reviewCount} 次 · 遗忘 ${item.plan.lapseCount} 次",
                    style = MaterialTheme.typography.bodySmall,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton(onClick = { state.grade(item.plan.id, item.plan.mistakeId, Grade.REMEMBERED) }) { Text("记住") }
                    TextButton(onClick = { state.grade(item.plan.id, item.plan.mistakeId, Grade.FUZZY) }) { Text("模糊") }
                    TextButton(onClick = { state.grade(item.plan.id, item.plan.mistakeId, Grade.FORGOT) }) { Text("遗忘") }
                }
            }
        }
    }
}

@Composable
private fun MistakeListScreen(state: AppState, wide: Boolean) {
    val mistakes by state.mistakes.collectAsState()
    val tags by state.tags.collectAsState()
    val tagFilter by state.tagFilter.collectAsState()
    val archiveMode by state.archiveMode.collectAsState()
    val batchNotice by state.batchNotice.collectAsState()
    val deadDetails by state.deadDetails.collectAsState()
    var selectMode by remember { mutableStateOf(false) }
    var selectedIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var batchTagAction by remember { mutableStateOf<BatchAction?>(null) }
    var confirmBatchDelete by remember { mutableStateOf(false) }
    // 死信可见性（§9.2）：DEAD 计数非空时顶部横幅提示，并展示服务端错误码对应原因
    val deadMutations by state.deadMutations.collectAsState()
    // 详情展示用：学科名 + kp_id→名称映射（本地 catalog，断网可用，§9.3）
    val subjects by state.subjects.collectAsState()
    val forest by state.knowledgeForest.collectAsState()
    var showTagManager by remember { mutableStateOf(false) }
    var taggingMistakeId by remember { mutableStateOf<String?>(null) }
    // 宽屏双栏：右栏当前选中错题（详情 + 编辑 + 内联打标面板）；窄屏恒为 null 不受影响
    var selectedMistakeId by remember { mutableStateOf<String?>(null) }
    // 窄屏详情对话框 / 宽窄共用的内容编辑对话框（按 id 引用，保存后随 mistakes 流即时刷新）
    var detailMistakeId by remember { mutableStateOf<String?>(null) }
    var editingMistakeId by remember { mutableStateOf<String?>(null) }
    var deletingMistakeId by remember { mutableStateOf<String?>(null) }
    var showCreate by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var subjectFilter by remember { mutableStateOf<Int?>(null) }
    var kpFilter by remember { mutableStateOf<Long?>(null) }
    var masteryFilter by remember { mutableStateOf<String?>(null) }
    var createdFrom by remember { mutableStateOf<String?>(null) }
    var createdTo by remember { mutableStateOf<String?>(null) }
    var pickingRange by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        state.refreshSubjects()
        state.refreshKnowledgeForest()
    }

    val tagNames = remember(tags) { tags.associate { it.id to it.name } }
    val subjectNames = remember(subjects) { subjects.associate { it.id to it.name } }
    val kpNames by state.kpNames.collectAsState()
    val kpOptions = remember(forest, subjectFilter) {
        flattenKnowledgePoints(forest.filter { subjectFilter == null || it.subject.id == subjectFilter })
    }
    val filter = MistakeFilter(
        query = query,
        subjectId = subjectFilter,
        knowledgePointId = kpFilter,
        mastery = masteryFilter,
        tagIds = tagFilter,
        archived = archiveMode,
        createdFrom = createdFrom,
        createdTo = createdTo,
        kpNames = kpNames,
    )
    val filtered = remember(mistakes, filter) { filterMistakes(mistakes, filter) }
    // 多选模式：selectedIds 仅保留仍在当前过滤结果中的项
    val visibleSelected = selectedIds.filter { id -> filtered.any { it.id == id } }.toSet()

    Column(Modifier.fillMaxSize()) {
        // 顶部：标签管理入口 + 筛选 chips（多选 AND，本地按 tag_ids 过滤）
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text("错题本", style = MaterialTheme.typography.headlineSmall)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { showCreate = true }) { Text("新建") }
                OutlinedButton(onClick = { showTagManager = true }) { Text("管理标签") }
                OutlinedButton(onClick = {
                    selectMode = !selectMode
                    selectedIds = emptySet()
                }) { Text(if (selectMode) "退出多选" else "多选") }
            }
        }
        OutlinedTextField(
            value = query,
            onValueChange = { query = it.take(SEARCH_QUERY_MAX) },
            label = { Text("搜索题干、解析、我的答案或知识点（本地离线，≤$SEARCH_QUERY_MAX 字）") },
            modifier = Modifier.fillMaxWidth(),
        )
        Row(
            Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            MistakeFilterDropdown("全部学科", subjectFilter, subjects.map { it.id to it.name }, onSelect = {
                subjectFilter = it
                kpFilter = null
            })
            MistakeFilterDropdown("全部知识点", kpFilter, kpOptions.map { it.id to it.name }, onSelect = { kpFilter = it })
            MistakeFilterDropdown(
                "全部掌握度",
                masteryFilter,
                listOf("UNMASTERED" to "未掌握", "REVIEWING" to "复习中", "MASTERED" to "已掌握"),
                onSelect = { masteryFilter = it },
            )
            OutlinedButton(
                onClick = { pickingRange = true },
                modifier = Modifier.semantics { contentDescription = "按创建时间筛选，当前 ${createdRangeLabel(createdFrom, createdTo)}" },
            ) { Text(createdRangeLabel(createdFrom, createdTo)) }
            if (createdFrom != null || createdTo != null) {
                TextButton(onClick = { createdFrom = null; createdTo = null }) { Text("清除时间") }
            }
            for ((mode, label) in listOf(
                ArchiveMode.EXCLUDE to "未归档",
                ArchiveMode.ONLY to "仅已归档",
                ArchiveMode.INCLUDE to "含归档",
            )) {
                if (archiveMode == mode) {
                    Button(onClick = {}) { Text(label) }
                } else {
                    OutlinedButton(onClick = { state.setArchiveMode(mode) }) { Text(label) }
                }
            }
        }
        val deadTotal = deadMutations.values.sum()
        if (pickingRange) DateRangePickDialog(onDismiss = { pickingRange = false }) { f, t -> createdFrom = f; createdTo = t; pickingRange = false }
        if (deadTotal > 0) {
            Text(
                "有 $deadTotal 条本地变更同步失败（已隔离为死信，不影响其他数据；可切换页面刷新重试同步）",
                color = MaterialTheme.colorScheme.error,
                style = MaterialTheme.typography.bodySmall,
            )
            for (d in deadDetails.take(3)) {
                if (d.code.isNotEmpty()) {
                    Text(
                        deadMutationMessage(d.entityType, d.code),
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            }
        }
        batchNotice?.let {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(it, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                TextButton(onClick = { state.clearBatchNotice() }) { Text("知道了") }
            }
        }
        if (selectMode) {
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("已选 ${visibleSelected.size}/${filtered.size}", style = MaterialTheme.typography.bodySmall)
                TextButton(onClick = { selectedIds = filtered.map { it.id }.take(BATCH_MAX_IDS).toSet() }) { Text("全选") }
                val none = visibleSelected.isEmpty()
                OutlinedButton(enabled = !none, onClick = { batchTagAction = BatchAction.ADD_TAG }) { Text("打标签") }
                OutlinedButton(enabled = !none, onClick = { batchTagAction = BatchAction.REMOVE_TAG }) { Text("去标签") }
                if (archiveMode == ArchiveMode.ONLY) {
                    OutlinedButton(enabled = !none, onClick = {
                        state.batchMistakes(visibleSelected, BatchAction.UNARCHIVE) { selectedIds = emptySet() }
                    }) { Text("取消归档") }
                } else {
                    OutlinedButton(enabled = !none, onClick = {
                        state.batchMistakes(visibleSelected, BatchAction.ARCHIVE) { selectedIds = emptySet() }
                    }) { Text("归档") }
                }
                OutlinedButton(enabled = !none, onClick = { confirmBatchDelete = true }) { Text("删除") }
            }
        }
        Spacer(Modifier.height(4.dp))
        Row(
            Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            if (tagFilter.isEmpty()) {
                Button(onClick = {}) { Text("全部") }
            } else {
                OutlinedButton(onClick = { state.selectTagFilter(null) }) { Text("全部") }
            }
            for (t in tags) {
                if (t.id in tagFilter) {
                    Button(onClick = { state.selectTagFilter(t.id) }) { Text(t.name) }
                } else {
                    OutlinedButton(onClick = { state.selectTagFilter(t.id) }) { Text(t.name) }
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        if (filtered.isEmpty()) {
            Text(
                if (mistakes.isEmpty()) "暂无错题，可拍照录入或手动新建" else "当前筛选无匹配错题",
                style = MaterialTheme.typography.bodySmall,
            )
        } else if (wide) {
            // 宽屏双栏：左列表（点击选中），右详情 + 编辑 + 打标面板
            Row(Modifier.fillMaxSize()) {
                LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(filtered, key = { it.id }) { m ->
                        MistakeRow(
                            m,
                            tagNames,
                            selected = m.id == selectedMistakeId,
                            onSelect = {
                                if (selectMode) selectedIds = toggleSelection(selectedIds, m.id) else selectedMistakeId = m.id
                            },
                            onTag = null, // 宽屏打标走右栏面板，不再弹对话框
                            selectMode = selectMode,
                            checked = m.id in selectedIds,
                        )
                    }
                }
                val selected = filtered.firstOrNull { it.id == selectedMistakeId }
                Column(Modifier.weight(1f).padding(start = 16.dp)) {
                    if (selected == null) {
                        Text("点击左侧错题查看详情并打标", style = MaterialTheme.typography.bodySmall)
                    } else {
                        MistakeDetailPane(
                            state = state,
                            mistake = selected,
                            tags = tags,
                            kpNames = kpNames,
                            subjectName = subjectNames[selected.subjectId],
                            onEdit = { editingMistakeId = selected.id },
                            onDelete = { deletingMistakeId = selected.id },
                        )
                    }
                }
            }
        } else {
            // 窄屏：单栏列表，整行点击进详情对话框；打标仍走行内按钮对话框
            LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                items(filtered, key = { it.id }) { m ->
                    MistakeRow(
                        m,
                        tagNames,
                        selected = false,
                        onSelect = {
                            if (selectMode) selectedIds = toggleSelection(selectedIds, m.id) else detailMistakeId = m.id
                        },
                        onTag = { taggingMistakeId = m.id },
                        selectMode = selectMode,
                        checked = m.id in selectedIds,
                    )
                }
            }
        }
    }

    if (showTagManager) {
        TagManagerDialog(state = state, tags = tags, mistakes = mistakes, onDismiss = { showTagManager = false })
    }
    batchTagAction?.let { action ->
        BatchTagDialog(
            title = if (action == BatchAction.ADD_TAG) "给所选错题打标签" else "从所选错题去标签",
            tags = tags,
            onDismiss = { batchTagAction = null },
            onPick = { tagId ->
                state.batchMistakes(visibleSelected, action, tagId) { selectedIds = emptySet() }
                batchTagAction = null
            },
        )
    }
    if (confirmBatchDelete) {
        AlertDialog(
            onDismissRequest = { confirmBatchDelete = false },
            title = { Text("删除所选 ${visibleSelected.size} 道错题？") },
            text = { Text("删除会进入同步队列，此操作不可撤销。") },
            confirmButton = {
                TextButton(onClick = {
                    state.batchMistakes(visibleSelected, BatchAction.DELETE) { selectedIds = emptySet() }
                    confirmBatchDelete = false
                }) { Text("删除") }
            },
            dismissButton = { TextButton(onClick = { confirmBatchDelete = false }) { Text("取消") } },
        )
    }
    taggingMistakeId?.let { id ->
        filtered.firstOrNull { it.id == id }?.let { m ->
            TagAssignDialog(
                mistake = m,
                tags = tags,
                onDismiss = { taggingMistakeId = null },
                onSave = { selected -> state.saveMistakeTags(m.id, selected.toList()) },
            )
        }
    }
    // 窄屏详情对话框（按 id 从 mistakes 流取最新值，保存编辑后即时反映本地修改）
    detailMistakeId?.let { id ->
        mistakes.firstOrNull { it.id == id }?.let { m ->
            MistakeDetailDialog(
                mistake = m,
                tagNames = tagNames,
                kpNames = kpNames,
                subjectName = subjectNames[m.subjectId],
                onEdit = { editingMistakeId = m.id },
                onDelete = { deletingMistakeId = m.id },
                onDismiss = { detailMistakeId = null },
                onNotebook = { detailMistakeId = null; state.openNotebook(m.id) },
            )
        }
    }
    // 内容编辑对话框（宽窄共用；离线优先：本地回写 + update mutation 入队上行）
    editingMistakeId?.let { id ->
        mistakes.firstOrNull { it.id == id }?.let { m ->
            MistakeEditDialog(
                mistake = m,
                onDismiss = { editingMistakeId = null },
                onSave = { content, difficulty ->
                    state.updateMistakeContent(m.id, content, difficulty)
                    editingMistakeId = null
                },
            )
        }
    }
    if (showCreate) {
        MistakeCreateDialog(state = state, onDismiss = { showCreate = false })
    }
    deletingMistakeId?.let { id ->
        AlertDialog(
            onDismissRequest = { deletingMistakeId = null },
            title = { Text("删除这道错题？") },
            text = { Text("删除会进入同步队列，此操作不可撤销。") },
            confirmButton = {
                TextButton(onClick = {
                    state.deleteMistake(id)
                    deletingMistakeId = null
                    detailMistakeId = null
                    editingMistakeId = null
                    selectedMistakeId = null
                }) { Text("删除") }
            },
            dismissButton = { TextButton(onClick = { deletingMistakeId = null }) { Text("取消") } },
        )
    }
}

@Composable
private fun <T> MistakeFilterDropdown(
    allLabel: String,
    value: T?,
    options: List<Pair<T, String>>,
    onSelect: (T?) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        OutlinedButton(onClick = { expanded = true }) {
            Text(options.firstOrNull { it.first == value }?.second ?: allLabel)
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            DropdownMenuItem(text = { Text(allLabel) }, onClick = { expanded = false; onSelect(null) })
            for ((option, label) in options) {
                DropdownMenuItem(text = { Text(label) }, onClick = { expanded = false; onSelect(option) })
            }
        }
    }
}

/**
 * 错题列表行（宽窄共用）：整行可点击（onSelect 非空）——宽屏选中进右栏面板，
 * 窄屏打开详情对话框；窄屏另提供「打标」按钮弹对话框（onTag 非空），选中行标题高亮。
 */
@Composable
private fun MistakeRow(
    m: Mistake,
    tagNames: Map<String, String>,
    selected: Boolean,
    onSelect: (() -> Unit)?,
    onTag: (() -> Unit)?,
    selectMode: Boolean = false,
    checked: Boolean = false,
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        if (selectMode) Checkbox(checked = checked, onCheckedChange = { onSelect?.invoke() })
    Column(
        Modifier.fillMaxWidth().then(if (onSelect != null) Modifier.clickable(onClick = onSelect) else Modifier),
    ) {
        Text(
            m.content.stemText.ifBlank { m.id },
            style = MaterialTheme.typography.titleMedium,
            color = if (selected) MaterialTheme.colorScheme.primary else Color.Unspecified,
        )
        if (m.isArchived) Text("已归档", style = MaterialTheme.typography.labelSmall)
        Text(
            "掌握度 ${m.mastery} · OCR ${m.ocrStatus} · 来源 ${m.source.ifBlank { "—" }}",
            style = MaterialTheme.typography.bodySmall,
        )
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            val names = m.tagIds.mapNotNull { tagNames[it] }
            Text(
                if (names.isEmpty()) "未打标签" else "标签：${names.joinToString("、")}",
                style = MaterialTheme.typography.bodySmall,
            )
            if (onTag != null) {
                TextButton(onClick = onTag) { Text("打标") }
            }
        }
    }
    }
}

private fun toggleSelection(current: Set<String>, id: String): Set<String> =
    if (id in current) current - id else if (current.size >= BATCH_MAX_IDS) current else current + id

@Composable
private fun BatchTagDialog(title: String, tags: List<Tag>, onDismiss: () -> Unit, onPick: (String) -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                if (tags.isEmpty()) Text("暂无标签，请先在“管理标签”中新建", style = MaterialTheme.typography.bodySmall)
                for (t in tags) TextButton(onClick = { onPick(t.id) }) { Text(t.name) }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

/**
 * 宽屏右栏详情 + 编辑入口 + 打标面板：完整内容展示（MistakeDetailContent），
 * 内联标签多选与保存（保存语义与打标对话框一致：tag_ids 全量替换 + 只上行仍存在的标签 id）。
 */
@Composable
private fun MistakeDetailPane(
    state: AppState,
    mistake: Mistake,
    tags: List<Tag>,
    kpNames: Map<Long, String>,
    subjectName: String?,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
) {
    var selected by remember(mistake.id) { mutableStateOf(mistake.tagIds.toSet()) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        MistakeDetailContent(mistake, kpNames, subjectName)
        OutlinedButton(onClick = { state.openNotebook(mistake.id) }) { Text("档案 / 重做 / 错因 / 提示（在线）") }
        Text(
            mistake.tagIds.mapNotNull { tags.firstOrNull { t -> t.id == it }?.name }
                .let { if (it.isEmpty()) "未打标签" else "已打标签：${it.joinToString("、")}" },
            style = MaterialTheme.typography.bodySmall,
        )
        Spacer(Modifier.height(8.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = onEdit) { Text("编辑内容") }
            OutlinedButton(onClick = onDelete) { Text("删除") }
        }
        Spacer(Modifier.height(12.dp))
        Text("标签", style = MaterialTheme.typography.titleSmall)
        TagCheckboxList(tags = tags, selected = selected, onChange = { selected = it })
        Spacer(Modifier.height(8.dp))
        Button(onClick = {
            state.saveMistakeTags(mistake.id, selected.filter { id -> tags.any { it.id == id } }.toList())
        }) { Text("保存标签") }
    }
}

/**
 * 错题详情内容（宽窄共用，只读展示）：题干与公式/选项/参考答案/解析/
 * 我的答案 + 掌握度/难度（★）/来源/学科元信息 + 知识点与已打标签名称
 * （kp/tag id → 名称映射失败时回退原始 id，宽松兜底，§10）。
 */
@Composable
private fun MistakeDetailContent(mistake: Mistake, kpNames: Map<Long, String>, subjectName: String?) {
    Text(mistake.content.stemText.ifBlank { "（图片题干）" }, style = MaterialTheme.typography.titleMedium)
    if (mistake.content.stemLatex.isNotBlank()) {
        MathFormula(mistake.content.stemLatex, fontSize = MaterialTheme.typography.titleMedium.fontSize)
    }
    for (opt in mistake.content.options) {
        Text("${opt.key}. ${opt.text}", style = MaterialTheme.typography.bodySmall)
    }
    if (mistake.content.images.isNotEmpty()) {
        Text("题干图片 ${mistake.content.images.size} 张", style = MaterialTheme.typography.bodySmall)
    }
    Spacer(Modifier.height(4.dp))
    Text(
        "掌握度 ${masteryLabel(mistake.mastery)} · 难度 ${difficultyLabel(mistake.difficulty)} · OCR ${mistake.ocrStatus}",
        style = MaterialTheme.typography.bodySmall,
    )
    Text(
        "来源 ${mistake.source.ifBlank { "—" }} · 学科 ${subjectName ?: mistake.subjectId.toString()}",
        style = MaterialTheme.typography.bodySmall,
    )
    if (mistake.provenance.isNotEmpty()) {
        Text("题库出处", style = MaterialTheme.typography.titleSmall)
        mistake.provenance.toSortedMap().forEach { (key, value) ->
            Text("${provenanceLabel(key)}：$value", style = MaterialTheme.typography.bodySmall)
        }
    }
    if (mistake.content.answer.isNotBlank()) {
        Text("参考答案：${mistake.content.answer}", style = MaterialTheme.typography.bodySmall)
    }
    if (mistake.content.myAnswer.isNotBlank()) {
        Text("我的答案：${mistake.content.myAnswer}", style = MaterialTheme.typography.bodySmall)
    }
    if (mistake.content.analysis.isNotBlank()) {
        Text("解析：${mistake.content.analysis}", style = MaterialTheme.typography.bodySmall)
    }
    if (mistake.kpIds.isNotEmpty()) {
        Text(
            "知识点：" + mistake.kpIds.joinToString("、") { kpNames[it] ?: "知识点 $it" },
            style = MaterialTheme.typography.bodySmall,
        )
    }
}

private fun provenanceLabel(key: String): String = when (key) {
    "bank_content_id" -> "题库内容 ID"
    "bank_revision" -> "题库修订"
    "part_label" -> "小问"
    "contest_code" -> "赛事代码"
    "year" -> "年份"
    "round" -> "轮次"
    "problem_number" -> "题号"
    "source_title" -> "来源"
    else -> key
}

/** 窄屏错题详情对话框：完整内容 + 已打标签 + 编辑入口（编辑对话框叠加其上）。 */
@Composable
private fun MistakeDetailDialog(
    mistake: Mistake,
    tagNames: Map<String, String>,
    kpNames: Map<Long, String>,
    subjectName: String?,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
    onDismiss: () -> Unit,
    onNotebook: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("错题详情") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                OutlinedButton(onClick = onNotebook) { Text("档案 / 重做 / 错因 / 提示（在线）") }
                MistakeDetailContent(mistake, kpNames, subjectName)
                Text(
                    mistake.tagIds.mapNotNull { tagNames[it] }
                        .let { if (it.isEmpty()) "未打标签" else "已打标签：${it.joinToString("、")}" },
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        },
        confirmButton = { TextButton(onClick = onEdit) { Text("编辑") } },
        dismissButton = {
            Row {
                TextButton(onClick = onDelete) { Text("删除") }
                TextButton(onClick = onDismiss) { Text("关闭") }
            }
        },
    )
}

/**
 * 错题内容编辑对话框（宽窄共用；对齐 iOS MistakeEditorView 语义）：
 * 题干/参考答案/解析/我的答案文本编辑 + 难度 1-5（可清除为未设置）。
 * 保存 = 本地全量回写 PENDING + op=update mutation 入队（tag_ids/kp_ids 保持原值，§4.1），
 * 30s 防抖上行（§9.1）；本地库 SSOT，保存后列表/详情即时反映。
 */
@Composable
private fun MistakeEditDialog(
    mistake: Mistake,
    onDismiss: () -> Unit,
    onSave: (MistakeContent, Int) -> Unit,
) {
    var stem by remember(mistake.id) { mutableStateOf(mistake.content.stemText) }
    var answer by remember(mistake.id) { mutableStateOf(mistake.content.answer) }
    var analysis by remember(mistake.id) { mutableStateOf(mistake.content.analysis) }
    var myAnswer by remember(mistake.id) { mutableStateOf(mistake.content.myAnswer) }
    var difficulty by remember(mistake.id) { mutableStateOf(mistake.difficulty) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("编辑错题") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                OutlinedTextField(
                    value = stem,
                    onValueChange = { stem = it },
                    label = { Text("题干") },
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = answer,
                    onValueChange = { answer = it },
                    label = { Text("参考答案") },
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = analysis,
                    onValueChange = { analysis = it },
                    label = { Text("解析") },
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = myAnswer,
                    onValueChange = { myAnswer = it },
                    label = { Text("我的答案") },
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(Modifier.height(8.dp))
                // 难度 1-5；已设置时可清除为未设置（0）
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text("难度", style = MaterialTheme.typography.bodySmall)
                    for (d in 1..5) {
                        if (d == difficulty) {
                            Button(onClick = {}) { Text("$d") }
                        } else {
                            OutlinedButton(onClick = { difficulty = d }) { Text("$d") }
                        }
                    }
                    if (difficulty != 0) {
                        TextButton(onClick = { difficulty = 0 }) { Text("清除") }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                onSave(
                    mistake.content.copy(
                        stemText = stem,
                        answer = answer,
                        analysis = analysis,
                        myAnswer = myAnswer,
                    ),
                    difficulty,
                )
            }) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

/** 标签多选列表（打标对话框与宽屏打标面板共用；系统预置可选中引用，仅不可改/删）。 */
@Composable
private fun TagCheckboxList(tags: List<Tag>, selected: Set<String>, onChange: (Set<String>) -> Unit) {
    Column {
        if (tags.isEmpty()) {
            Text("暂无标签，可先在「管理标签」中新建", style = MaterialTheme.typography.bodySmall)
        }
        for (t in tags) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Checkbox(
                    checked = t.id in selected,
                    onCheckedChange = { checked ->
                        onChange(if (checked) selected + t.id else selected - t.id)
                    },
                )
                Text(t.name + if (t.isSystem) "（系统）" else "", style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
}

/**
 * 打标对话框：全部标签多选（系统预置可选中引用，仅不可改/删），
 * 保存 = 本地 update mistake（tag_ids 全量替换，§4.1）+ update mutation 入队上行。
 */
@Composable
private fun TagAssignDialog(mistake: Mistake, tags: List<Tag>, onDismiss: () -> Unit, onSave: (Set<String>) -> Unit) {
    var selected by remember(mistake.id) { mutableStateOf(mistake.tagIds.toSet()) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("打标签") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                TagCheckboxList(tags = tags, selected = selected, onChange = { selected = it })
            }
        },
        confirmButton = {
            TextButton(onClick = {
                // 只上行当前仍存在的标签 id：已删标签的残留引用（服务端 FK CASCADE 前的窗口期）随之清理
                onSave(selected.filter { id -> tags.any { it.id == id } }.toSet())
                onDismiss()
            }) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

/**
 * 标签管理对话框：列表（系统预置标注、禁改删）+ 新建（名称 ≤30，对齐服务端 VARCHAR(30)）
 * + 重命名（行内编辑）+ 删除；全部走本地 + mutation 上行（create/update/delete op）。
 */
@Composable
private fun TagManagerDialog(state: AppState, tags: List<Tag>, mistakes: List<Mistake>, onDismiss: () -> Unit) {
    val counts = remember(mistakes) { tagMistakeCounts(mistakes) }
    var newName by remember { mutableStateOf("") }
    var editingTagId by remember { mutableStateOf<String?>(null) }
    var editingName by remember { mutableStateOf("") }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("标签管理") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                if (tags.isEmpty()) {
                    Text("暂无标签（含系统预置，随同步下行）", style = MaterialTheme.typography.bodySmall)
                }
                for (t in tags) {
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        if (editingTagId == t.id) {
                            OutlinedTextField(
                                value = editingName,
                                onValueChange = { editingName = it },
                                modifier = Modifier.weight(1f),
                                singleLine = true,
                            )
                            TextButton(
                                onClick = {
                                    state.renameTag(t, editingName)
                                    editingTagId = null
                                },
                                enabled = editingName.isNotBlank() && editingName.trim().length <= TagLimits.NAME_MAX,
                            ) { Text("确定") }
                        } else {
                            Text(
                                t.name + (if (t.isSystem) "（系统预置·只读）" else "") + "  ${counts[t.id] ?: 0} 题（仅未归档）",
                                Modifier.weight(1f),
                                style = MaterialTheme.typography.bodyMedium,
                            )
                            // 系统预置（user_id NULL）仅可引用打标，客户端不可改/删（服务端按 user_id 拦截）
                            if (!t.isSystem) {
                                TextButton(onClick = {
                                    editingTagId = t.id
                                    editingName = t.name
                                }) { Text("重命名") }
                                TextButton(onClick = { state.deleteTag(t) }) { Text("删除") }
                            }
                        }
                    }
                }
                Spacer(Modifier.height(8.dp))
                val ownCount = tags.count { !it.isSystem }
                val atLimit = ownCount >= TagLimits.PER_USER
                Text(
                    if (atLimit) "已达标签上限（${TagLimits.PER_USER} 个），请先删除不用的标签"
                    else "自有标签 $ownCount/${TagLimits.PER_USER}",
                    style = MaterialTheme.typography.bodySmall,
                    color = if (atLimit) MaterialTheme.colorScheme.error else Color.Unspecified,
                )
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    OutlinedTextField(
                        value = newName,
                        onValueChange = { newName = it },
                        label = { Text("新标签名（≤${TagLimits.NAME_MAX} 字）") },
                        modifier = Modifier.weight(1f),
                        singleLine = true,
                    )
                    TextButton(
                        onClick = {
                            state.createTag(newName)
                            newName = ""
                        },
                        enabled = !atLimit && newName.isNotBlank() && newName.trim().length <= TagLimits.NAME_MAX,
                    ) { Text("添加") }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("关闭") } },
    )
}

/**
 * 录入屏（ARCHITECTURE.md §5 链路：选图 → STS 直传 → 本地 PENDING 入队 → OCR 回写 → 确认）。
 * 选图前可选学科（本地 catalog subjects，未同步显示提示）与难度（1-5），随录入链路落库/上行。
 * @param onCapture 平台选图入口（Android=Photo Picker，Desktop=文件选择）；
 *   平台拿到字节后回调 AppState.onCaptureImage。
 */
@Composable
internal fun CaptureScreen(state: AppState, onCapture: () -> Unit, onSheetImport: () -> Unit = { state.navigate(Screen.SheetImport) }, onCamera: () -> Unit = onCapture) {
    val capture by state.captureMistake.collectAsState()
    val busy by state.busy.collectAsState()
    val subjects by state.subjects.collectAsState()
    val subjectId by state.captureSubjectId.collectAsState()
    val difficulty by state.captureDifficulty.collectAsState()
    // 端侧 OCR 预览（仅 Android 由 ML Kit 注入；Desktop 恒为 null 不展示）
    val ocrPreview by state.ocrPreview.collectAsState()

    LaunchedEffect(Unit) { state.refreshSubjects() }

    Column(
        Modifier.fillMaxSize(),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text("录入错题", style = MaterialTheme.typography.headlineSmall)
        OutlinedButton(onClick = onSheetImport, enabled = !busy) {
            Text("整页试卷导入 / 人工多题裁切（在线）")
        }
        Spacer(Modifier.height(16.dp))
        when {
            // 上传中（全局 busy：STS 申请 + 对象存储直传）
            capture == null && busy -> Text("上传中…", style = MaterialTheme.typography.bodyMedium)
            // 已入队：OCR 识别中，可手动刷新触发 syncNow 拉下行回写
            capture != null && capture!!.ocrStatus != "DONE" -> {
                Text("已入队，识别中（OCR ${capture!!.ocrStatus}）", style = MaterialTheme.typography.bodyMedium)
                // 端侧识别预览（ML Kit，只进 UI 状态；公式 LaTeX 等权威结果以服务端识别为准）
                if (!ocrPreview.isNullOrBlank()) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "端侧识别预览（公式以服务端识别为准）",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.secondary,
                    )
                    Spacer(Modifier.height(4.dp))
                    Text(
                        ocrPreview!!,
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.fillMaxWidth()
                            .heightIn(max = 160.dp)
                            .verticalScroll(rememberScrollState()),
                    )
                }
                Spacer(Modifier.height(8.dp))
                OutlinedButton(onClick = { state.refreshCapture() }, enabled = !busy) { Text("手动刷新识别状态") }
            }
            // ocr_status=DONE：可编辑题干，确认（服务端创建复习计划）或放弃
            capture != null -> {
                var stem by remember(capture!!.id) { mutableStateOf(capture!!.content.stemText) }
                Text("确认识别结果", style = MaterialTheme.typography.titleMedium)
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = stem,
                    onValueChange = { stem = it },
                    label = { Text("题干（可修正）") },
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(Modifier.height(8.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = { state.confirmCapture(stem, accepted = true) }, enabled = !busy) { Text("确认") }
                    OutlinedButton(onClick = { state.confirmCapture(stem, accepted = false) }, enabled = !busy) { Text("放弃") }
                }
            }
            else -> {
                // 学科选择（本地 catalog subjects 表；未同步时提示，仍可按默认学科录入）
                if (subjects.isEmpty()) {
                    Text("学科目录未同步，将按默认学科录入", style = MaterialTheme.typography.bodySmall)
                } else {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text("学科", style = MaterialTheme.typography.bodySmall)
                        for (s in subjects) {
                            if (subjectId == s.id) {
                                Button(onClick = {}) { Text(s.name) }
                            } else {
                                OutlinedButton(onClick = { state.selectCaptureSubject(s.id) }) { Text(s.name) }
                            }
                        }
                    }
                }
                Spacer(Modifier.height(8.dp))
                // 难度 1-5
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text("难度", style = MaterialTheme.typography.bodySmall)
                    for (d in 1..5) {
                        if (d == difficulty) {
                            Button(onClick = {}) { Text("$d") }
                        } else {
                            OutlinedButton(onClick = { state.selectCaptureDifficulty(d) }) { Text("$d") }
                        }
                    }
                }
                Spacer(Modifier.height(16.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = onCamera, enabled = !busy && subjects.any { it.id == subjectId }) {
                        Text("拍照录入")
                    }
                    OutlinedButton(onClick = onCapture, enabled = !busy && subjects.any { it.id == subjectId }) {
                        Text("相册 / 文件")
                    }
                }
                Spacer(Modifier.height(8.dp))
                Text(
                    "拍照 → STS 直传对象存储 → 本地入队上行（OCR 异步识别，DONE 后可确认）",
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        }
    }
}

@Composable
private fun PlaceholderScreen(title: String, hint: String) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(title, style = MaterialTheme.typography.headlineSmall)
            Spacer(Modifier.height(8.dp))
            Text(hint, style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
private fun ProfileScreen(state: AppState) {
    val busy by state.busy.collectAsState()
    val profile by state.profile.collectAsState()
    val error by state.error.collectAsState()
    var nickname by remember(profile) { mutableStateOf(profile?.nickname.orEmpty()) }
    var grade by remember(profile) { mutableStateOf(profile?.grade?.takeIf { it > 0 }?.toString().orEmpty()) }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("个人资料", style = MaterialTheme.typography.titleLarge)
        OutlinedTextField(nickname, { nickname = it }, label = { Text("昵称") }, singleLine = true, modifier = Modifier.fillMaxWidth())
        OutlinedTextField(grade, { grade = it }, label = { Text("年级（1–12）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        Button(onClick = { state.saveProfile(nickname, grade) }, enabled = !busy) { Text("保存") }
        OutlinedButton(onClick = { state.navigate(Screen.Settings) }) { Text("返回设置") }
    }
}
