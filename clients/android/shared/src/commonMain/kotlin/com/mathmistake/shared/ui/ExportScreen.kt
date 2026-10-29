package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.export.PdfPreviewDialog
import com.mathmistake.shared.export.PdfPreviewError
import com.mathmistake.shared.export.PdfPreviewState
import com.mathmistake.shared.export.pdfErrorMessage
import com.mathmistake.shared.model.ExportJob
import com.mathmistake.shared.model.ExportStatus
import com.mathmistake.shared.model.ExportType

/**
 * 导出屏（在线 REST，openapi.yaml export 域）：
 * 创建表单（类型二选一 + 学科/知识点/掌握度/日期范围筛选全可选 + include_answers/shuffle 开关）
 * + 历史列表（PENDING/RENDERING 由 AppState 轮询推进）+ DONE 行「打开」。
 *
 * @param onOpenUrl 平台打开链接能力（Android=Intent.ACTION_VIEW，Desktop=Desktop.browse）；
 *   download_url 为对象存储预签名 GET（免 Bearer），local dev 模式可能是服务器本地路径
 *   （非 http），此时仅显示文本提示。
 */
@Composable
fun ExportScreen(state: AppState, onOpenUrl: (String) -> Unit) {
    val exports by state.exports.collectAsState()
    val preview by state.pdfPreview.collectAsState()

    LaunchedEffect(Unit) {
        state.refreshSubjects()
        state.refreshKnowledgeForest() // 知识点筛选用（本地 catalog，离线可用）
        state.refreshExports()
    }

    PdfPreviewHost(state, preview)
    LazyColumn(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item { CreateExportForm(state) }
        if (exports.isEmpty()) {
            item { Text("暂无导出记录", style = MaterialTheme.typography.bodySmall) }
        } else {
            items(exports, key = { it.id }) { job -> ExportJobRow(job, onOpenUrl, onPreview = { state.openExportPreview(job) }) }
        }
    }
}

// ========== 创建表单 ==========

@Composable
private fun CreateExportForm(state: AppState) {
    val subjects by state.subjects.collectAsState()
    val forest by state.knowledgeForest.collectAsState()
    val busy by state.busy.collectAsState()
    var type by remember { mutableStateOf(ExportType.WORKBOOK) }
    var subjectId by remember { mutableStateOf<Int?>(null) } // null = 全部学科
    var selectedKpIds by remember { mutableStateOf(setOf<Long>()) } // 空 = 不限知识点
    var selectedMastery by remember { mutableStateOf(setOf<String>()) } // 空 = 不限掌握度
    var dateFrom by remember { mutableStateOf("") } // yyyy-MM-dd，空 = 不限
    var dateTo by remember { mutableStateOf("") }
    var showKpPicker by remember { mutableStateOf(false) }
    var includeAnswers by remember { mutableStateOf(false) }
    var shuffle by remember { mutableStateOf(true) }

    val kpOptions = remember(forest, subjectId) {
        flattenKnowledgePoints(forest.filter { subjectId == null || it.subject.id == subjectId })
    }
    LaunchedEffect(kpOptions) {
        selectedKpIds = selectedKpIds.intersect(kpOptions.map { it.id }.toSet())
    }
    // 日期留空 = 不限；非空须为合法 yyyy-MM-dd（非法时禁用创建按钮）
    val datesValid = (dateFrom.isBlank() || isValidExportDate(dateFrom)) &&
        (dateTo.isBlank() || isValidExportDate(dateTo))

    Column(Modifier.fillMaxWidth()) {
        Text("创建导出", style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(4.dp))
        // 类型二选一：WORKBOOK 错题本（含解答）/ RETEST_PAPER 再测试卷（无答案，附答题区）
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (t in listOf(ExportType.WORKBOOK, ExportType.RETEST_PAPER)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(selected = type == t, onClick = { type = t })
                    Text(if (t == ExportType.WORKBOOK) "错题本" else "再测试卷", style = MaterialTheme.typography.bodyMedium)
                }
            }
        }
        // 学科筛选（可选；本地 catalog subjects 表，未同步时提示）
        if (subjects.isEmpty()) {
            Text("学科目录未同步，暂不筛选学科", style = MaterialTheme.typography.bodySmall)
        } else {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("学科", style = MaterialTheme.typography.bodySmall)
                if (subjectId == null) {
                    Button(onClick = {}) { Text("全部") }
                } else {
                    OutlinedButton(onClick = { subjectId = null }) { Text("全部") }
                }
                for (s in subjects) {
                    if (subjectId == s.id) {
                        Button(onClick = {}) { Text(s.name) }
                    } else {
                        OutlinedButton(onClick = { subjectId = s.id }) { Text(s.name) }
                    }
                }
            }
        }
        // 知识点筛选（可选，多选；本地 catalog 树平铺 + 搜索，未同步时提示）
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("知识点", style = MaterialTheme.typography.bodySmall)
            if (kpOptions.isEmpty()) {
                Text("知识点目录未同步，暂不筛选", style = MaterialTheme.typography.bodySmall)
            } else {
                OutlinedButton(onClick = { showKpPicker = true }) {
                    Text(if (selectedKpIds.isEmpty()) "全部" else "已选 ${selectedKpIds.size} 个")
                }
                if (selectedKpIds.isNotEmpty()) {
                    TextButton(onClick = { selectedKpIds = emptySet() }) { Text("清除") }
                }
            }
        }
        // 掌握度筛选（可选，多选 chips；全不选 = 不限）
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("掌握度", style = MaterialTheme.typography.bodySmall)
            for ((value, label) in EXPORT_MASTERY_OPTIONS) {
                if (value in selectedMastery) {
                    // 多选语义：再次点击取消选中
                    Button(onClick = { selectedMastery = selectedMastery - value }) { Text(label) }
                } else {
                    OutlinedButton(onClick = { selectedMastery = selectedMastery + value }) { Text(label) }
                }
            }
            if (selectedMastery.isNotEmpty()) {
                TextButton(onClick = { selectedMastery = emptySet() }) { Text("清除") }
            }
        }
        // 日期范围（可选，yyyy-MM-dd 文本输入；commonMain 无跨端 date picker，文本输入简单可靠）
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("日期", style = MaterialTheme.typography.bodySmall)
            OutlinedTextField(
                value = dateFrom,
                onValueChange = { dateFrom = it.trim() },
                label = { Text("起始（yyyy-MM-dd）") },
                modifier = Modifier.weight(1f),
                singleLine = true,
                isError = dateFrom.isNotBlank() && !isValidExportDate(dateFrom),
            )
            OutlinedTextField(
                value = dateTo,
                onValueChange = { dateTo = it.trim() },
                label = { Text("结束（yyyy-MM-dd）") },
                modifier = Modifier.weight(1f),
                singleLine = true,
                isError = dateTo.isNotBlank() && !isValidExportDate(dateTo),
            )
        }
        if (!datesValid) {
            Text(
                "日期格式须为 yyyy-MM-dd（如 2026-10-11），留空表示不限制",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.error,
            )
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Checkbox(checked = includeAnswers, onCheckedChange = { includeAnswers = it })
                Text("附答案", style = MaterialTheme.typography.bodyMedium)
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Checkbox(checked = shuffle, onCheckedChange = { shuffle = it })
                Text("乱序", style = MaterialTheme.typography.bodyMedium)
            }
        }
        Button(
            onClick = {
                state.createExport(
                    type = type,
                    subjectId = subjectId,
                    kpIds = kpOptions.map { it.id }.filter { it in selectedKpIds },
                    mastery = EXPORT_MASTERY_OPTIONS.map { it.first }.filter { it in selectedMastery },
                    dateFrom = dateFrom,
                    dateTo = dateTo,
                    includeAnswers = includeAnswers,
                    shuffle = shuffle,
                )
            },
            enabled = !busy && datesValid,
        ) { Text("创建导出任务") }
    }

    if (showKpPicker) {
        KpPickerDialog(
            options = kpOptions,
            selected = selectedKpIds,
            onDismiss = { showKpPicker = false },
            onConfirm = {
                selectedKpIds = it
                showKpPicker = false
            },
        )
    }
}

/**
 * 知识点多选对话框：搜索框（名称忽略大小写包含匹配，见 filterKpOptions）+
 * 勾选列表（按学科/树序平铺，层级缩进展示）；确定后全量替换选中集合。
 */
@Composable
private fun KpPickerDialog(
    options: List<KpOption>,
    selected: Set<Long>,
    onDismiss: () -> Unit,
    onConfirm: (Set<Long>) -> Unit,
) {
    var query by remember { mutableStateOf("") }
    var picked by remember { mutableStateOf(selected) }
    val filtered = remember(options, query) { filterKpOptions(options, query) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("选择知识点（多选）") },
        text = {
            Column {
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it },
                    label = { Text("搜索知识点") },
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = true,
                )
                Spacer(Modifier.height(8.dp))
                if (filtered.isEmpty()) {
                    Text("无匹配知识点", style = MaterialTheme.typography.bodySmall)
                }
                Column(Modifier.heightIn(max = 320.dp).verticalScroll(rememberScrollState())) {
                    for (opt in filtered) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(
                                checked = opt.id in picked,
                                onCheckedChange = { checked ->
                                    picked = if (checked) picked + opt.id else picked - opt.id
                                },
                            )
                            // 层级缩进（level 1章/2节/3知识点），附学科名消歧
                            Text(
                                "　".repeat((opt.level - 1).coerceAtLeast(0)) +
                                    opt.name + "（${opt.subjectName}）",
                                style = MaterialTheme.typography.bodyMedium,
                            )
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { onConfirm(picked) }) { Text("确定（${picked.size}）") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

// ========== 历史列表 ==========

@Composable
private fun ExportJobRow(job: ExportJob, onOpenUrl: (String) -> Unit, onPreview: () -> Unit) {
    Column(Modifier.fillMaxWidth()) {
        Text(
            if (job.type == ExportType.WORKBOOK) "错题本" else "再测试卷",
            style = MaterialTheme.typography.titleMedium,
        )
        Text(
            "状态 ${exportStatusLabel(job.status)}" +
                (job.pageCount?.let { " · $it 页" } ?: "") +
                if (job.createdAt.isNotBlank()) " · ${job.createdAt}" else "",
            style = MaterialTheme.typography.bodySmall,
        )
        when (job.status) {
            // PENDING/RENDERING：列表轮询推进状态
            ExportStatus.PENDING, ExportStatus.RENDERING ->
                Text("渲染中…", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.secondary)
            ExportStatus.DONE -> {
                val url = job.downloadUrl
                if (url.isNullOrBlank()) {
                    Text("下载地址缺失", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                } else if (url.startsWith("http://") || url.startsWith("https://")) {
                    // 预签名 GET（1 小时有效，免 Bearer）：交给系统浏览器/查看器打开
                    Row {
                        TextButton(onClick = onPreview) { Text("预览/打印") }
                        TextButton(onClick = { onOpenUrl(url) }) { Text("浏览器打开") }
                    }
                } else {
                    // local dev 模式：服务器本地路径，不可直接打开
                    Text("文件在服务端本地路径：$url", style = MaterialTheme.typography.bodySmall)
                }
            }
            ExportStatus.FAILED ->
                Text("导出失败，请重新创建", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
        }
    }
}

private fun exportStatusLabel(status: String): String = when (status) {
    ExportStatus.PENDING -> "排队中"
    ExportStatus.RENDERING -> "渲染中"
    ExportStatus.DONE -> "已完成"
    ExportStatus.FAILED -> "失败"
    else -> status
}

/** 预览状态机对应的弹层：下载中 / 过期 / 错误 / 平台预览。 */
@Composable
private fun PdfPreviewHost(state: AppState, preview: PdfPreviewState) {
    when (preview) {
        PdfPreviewState.Idle -> Unit
        is PdfPreviewState.Downloading -> AlertDialog(
            onDismissRequest = { state.closeExportPreview() },
            title = { Text("正在下载 PDF") },
            text = { Text(if (preview.refreshedUrl) "下载链接已过期，正在刷新…" else "请稍候…") },
            confirmButton = { TextButton(onClick = { state.closeExportPreview() }) { Text("取消") } },
        )
        is PdfPreviewState.Ready -> PdfPreviewDialog(
            title = if (preview.job.type == ExportType.WORKBOOK) "错题本" else "再测试卷",
            bytes = preview.bytes,
            onDismiss = { state.closeExportPreview() },
        )
        is PdfPreviewState.Expired -> AlertDialog(
            onDismissRequest = { state.closeExportPreview() },
            title = { Text("下载链接已过期") },
            text = { Text("请重试以获取新的下载链接。") },
            confirmButton = { TextButton(onClick = { state.openExportPreview(preview.job) }) { Text("重试") } },
            dismissButton = { TextButton(onClick = { state.closeExportPreview() }) { Text("关闭") } },
        )
        is PdfPreviewState.Failed -> AlertDialog(
            onDismissRequest = { state.closeExportPreview() },
            title = { Text("无法预览 PDF") },
            text = { Text(pdfErrorMessage(preview.error)) },
            confirmButton = {
                if (preview.error != PdfPreviewError.LOCAL_PATH_ONLY && preview.error != PdfPreviewError.NOT_READY) {
                    TextButton(onClick = { state.openExportPreview(preview.job) }) { Text("重试") }
                }
            },
            dismissButton = { TextButton(onClick = { state.closeExportPreview() }) { Text("关闭") } },
        )
    }
}
