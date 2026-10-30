package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import kotlinx.serialization.json.*

private const val analyticsPrivacy = "仅本人可见的可选分析，默认关闭；另行明确允许后仅记录实际资料打开的必要事件，不采集点击流、注意力、屏幕或系统观察。" +
    "实际证据、自报、协助与未知分别展示，不认证或改变掌握度。保留90天，策略 in-app-v1，以在线设置为准。" +
    "关闭或删除清除全部派生报告、建议反馈、订阅和待发分析通知，不删除错题、作答、每日任务或正常进度。" +
    "设置与反馈必须明确在线发送，不自动重放、不进入离线队列；结果仅在内存。"

@Composable
fun AnalyticsWorkspace(session: AnalyticsSession, onBack: () -> Unit, openSource: suspend (String, String?) -> Unit) {
    var revision by remember { mutableIntStateOf(0) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var confirmation by remember { mutableStateOf<String?>(null) }
    var weekly by remember { mutableStateOf(false) }
    var monthly by remember { mutableStateOf(false) }
    var zone by remember { mutableStateOf("Asia/Shanghai") }
    var note by remember { mutableStateOf("") }
    var days by remember { mutableIntStateOf(30) }
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboardManager.current
    fun run(action: suspend () -> Unit) {
        if (busy) return
        busy = true; error = null
        scope.launch {
            try { action() } catch (e: Exception) { error = "${e.message}；未排队，请重新读取后手动重试。" }
            finally { busy = false; revision++ }
        }
    }
    @Composable fun Action(label: String, action: suspend () -> Unit) {
        OutlinedButton(onClick = { run(action) }, enabled = !busy) { Text(label) }
    }
    @Composable fun Payload(value: JsonObject) {
        Text("状态：${value["status"] ?: "未知"} · 窗口：${value["window_days"] ?: "未知"}天")
        Text("证据缺口 / 限制：${value["uncertainties"] ?: "未知"}")
        value["evidence"].analyticsRows().forEach { e ->
            Text("依据 ${e["id"]} · ${e["kind"]} · ${e["at"] ?: "时间未知"}")
            Text("证据类型（实际 / 自报 / 协助 / 未知）：${e["evidence_basis"] ?: "未知"}")
            Action("打开证据来源") { openSource(e["source_kind"].analyticsText(), e["source_id"].analyticsText().ifEmpty { null }) }
        }
        value["findings"].analyticsRows().forEach { f ->
            Text("${f["reason"]}\n依据：${f["evidence_ids"]}\n限制：${f["uncertainties"] ?: "未知"}")
        }
        value["recommendations"].analyticsRows().forEach { r ->
            Text("${r["title"]} · ${r["status"] ?: "未知"}")
            Text("${r["reason"]}\n依据：${r["evidence_ids"]}\n限制：${r["uncertainties"] ?: "未知"}")
            (r["action"] as? JsonObject)?.let { action ->
                Action("执行建议（打开原学习功能）") { openSource(action["kind"].analyticsText(), action["id"].analyticsText().ifEmpty { null }) }
            }
            if (r["status"] == JsonPrimitive("active") && session.enabled) {
                Action("拒绝此建议") { session.feedback(r["id"].analyticsText(), "dismiss", note) }
                Action("纠正此建议") { session.feedback(r["id"].analyticsText(), "correct", note) }
            }
        }
    }
    LaunchedEffect(session) { run { session.readPreferences() } }
    LaunchedEffect(session) {
        while (true) {
            delay(1000)
            if (!session.validateScope()) revision++
        }
    }
    DisposableEffect(session) { onDispose { session.invalidate() } }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        // Read revision so mutations in the memory-only session redraw the page.
        key(revision) { Text("本人证据分析与周月报", style = MaterialTheme.typography.titleLarge) }
        Text(analyticsPrivacy)
        if(session.enabled) {
            Text("必要事件仅材料 UUID、随机事件 UUID、打开时间、同一登录设备及同意版本。只证明打开，不代表注意力或掌握。待发最多100条、24小时过期。")
            OutlinedButton(onClick={confirmation="events"},enabled=!busy){Text("明确允许必要资料事件（material-open-v1）")}
            Action("撤销必要资料事件同意"){session.setEnabled(true,eventsPolicy="")}
            Action("查看本人必要事件（最多50条）"){session.listEvents()}
            session.eventHistory?.let { Text(it.toString()) }
            if(session.eventHistory?.get("next_cursor")!=null)Action("下一页必要事件"){session.listEvents(true)}
        }
        OutlinedButton(onClick = { session.invalidate(); onBack() }) { Text("关闭本人分析") }
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        Text(if (session.enabled) "已开启" else "未开启 / 尚未在线确认")
        Action("在线读取设置") { session.readPreferences() }
        session.preferences?.let { p ->
            Text("策略 ${p["policy_version"]} · 保留 ${p["retention_days"]}天")
            OutlinedButton(onClick = { confirmation = "toggle" }, enabled = !busy) {
                Text(if (session.enabled) "关闭并清除派生数据" else "本人明确开启分析")
            }
        }
        OutlinedButton(onClick = { confirmation = "delete" }, enabled = !busy) { Text("删除全部派生数据（不删除正常学习）") }
        if (session.enabled) {
            Row { listOf(7,30,90).forEach { d ->
                FilterChip(selected = days == d, onClick = { days = d }, label = { Text("${d}天") })
            } }
            Action("在线读取已有记录分析") { session.analyze(days) }
            OutlinedTextField(note, { if (it.length <= 500) note = it }, label = { Text("拒绝 / 纠正说明（可选，最多500字，不含原答案）") })
            session.result?.let { Payload(it) }
            Text("服务器按所选 IANA 时区，在完整日历周 / 月结束后生成报告，不在本机伪造。" +
                "站内提醒可选，沿用通知设置与免打扰；不扩大任何家长权限。")
            Action("在线读取订阅") {
                session.readSubscription()
                weekly = session.subscription?.get("weekly") == JsonPrimitive(true)
                monthly = session.subscription?.get("monthly") == JsonPrimitive(true)
                zone = session.subscription?.get("time_zone").analyticsText().ifEmpty { "Asia/Shanghai" }
            }
            if (session.subscription != null) {
                Row { Checkbox(weekly, { weekly = it }); Text("每周报告") }
                Row { Checkbox(monthly, { monthly = it }); Text("每月报告") }
                OutlinedTextField(zone, { zone = it }, label = { Text("IANA 时区") })
                Action("明确保存在线订阅") { session.subscribe(weekly, monthly, zone) }
            }
            Action("读取已生成报告") { session.listReports() }
            session.reports.forEach { r ->
                Action("${r["period"]} · ${r["window_start"]} — ${r["window_end"]} · ${r["created_at"]}") {
                    session.readReport(r["id"].analyticsText())
                }
            }
            if (session.cursor != null) Action("下一页") { session.listReports(next = true) }
            session.report?.let { r ->
                Text("${r["period"]} · ${r["window_start"]} — ${r["window_end"]}")
                (r["payload"] as? JsonObject)?.let { Payload(it) }
                Action("明确导出当前报告 JSON 到剪贴板") {
                    session.readReport(r["id"].analyticsText())
                    clipboard.setText(AnnotatedString(session.report.toString()))
                }
            }
            Text("报告不包含在既有笔记备份中；导出仅包含本人明确选择、服务器实际返回的报告。剪贴板由系统管理，请自行保护和清理。")
        }
    }
    confirmation?.let { mode ->
        AlertDialog(onDismissRequest = { confirmation = null }, title = { Text("本人确认") },
            text = { Text(analyticsPrivacy) },
            confirmButton = { TextButton(onClick = {
                confirmation = null
                run {
                    if (mode == "delete") { session.deleteData() }
                    else if(mode=="events")session.setEnabled(true,eventsPolicy="material-open-v1")
                    else {session.setEnabled(!session.enabled)}
                }
            }) { Text("确认") } },
            dismissButton = { TextButton(onClick = { confirmation = null }) { Text("取消") } })
    }
}
