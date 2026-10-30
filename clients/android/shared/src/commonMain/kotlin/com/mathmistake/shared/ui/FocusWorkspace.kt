package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonPrimitive

@Composable
fun FocusWorkspace(session: FocusSession, state: AppState, onBack: () -> Unit) {
    var revision by remember { mutableIntStateOf(0) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var goal by remember(session) { mutableStateOf(session.session?.get("goal").analyticsText()) }
    var work by remember(session) { mutableStateOf(session.session?.get("work_minutes").analyticsText().ifEmpty { "25" }) }
    var rest by remember(session) { mutableStateOf(session.session?.get("break_minutes").analyticsText().ifEmpty { "5" }) }
    var zone by remember(session) { mutableStateOf(session.session?.get("time_zone").analyticsText().ifEmpty { "Asia/Shanghai" }) }
    var reminders by remember(session) { mutableStateOf(session.session?.get("reminders_enabled") == JsonPrimitive(true)) }
    var deleting by remember { mutableStateOf(false) }
    var switching by remember { mutableStateOf(false) }
    var nextGoal by remember { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    val foreground by state.focusForeground.collectAsState()
    fun run(action: suspend () -> Unit) {
        if (busy) return
        busy = true; error = null
        scope.launch {
            try { action() } catch (e: Exception) { error = "${e.message}；未排队，请刷新后手动继续" }
            finally { busy = false; revision++ }
        }
    }
    @Composable fun Action(label: String, action: suspend () -> Unit) {
        OutlinedButton(onClick = { run(action) }, enabled = !busy && !session.busy && foreground) { Text(label) }
    }
    LaunchedEffect(session) {
        while (true) {
            delay(1000)
            revision++
        }
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        key(revision) { Text("学习会话与休息提醒", style = MaterialTheme.typography.headlineSmall) }
        Text("可选手动计时；分析关闭也可用，不开启分析或报告订阅。服务器确认的近似会话时间不等于专注或掌握度。" +
            "后台、锁屏、休眠和关闭应用停止心跳；离线暂停失败由45秒服务器租约保守暂停，不补造缺失时间。" +
            "休息按墙钟继续，到期必须本人继续。应用内切换页面继续本次会话，顶部可随时控制；仅应用前台站内提醒，遵守服务器免打扰与开关，不申请系统通知权限。")
        OutlinedButton(onClick = onBack) { Text("返回学习（会话继续）") }
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        OutlinedTextField(goal, { if (it.length <= 200) goal = it }, label = { Text("本次目标（最多200字）") })
        OutlinedTextField(work, { work = it }, label = { Text("学习分钟（5–120）") })
        OutlinedTextField(rest, { rest = it }, label = { Text("休息分钟（1–30）") })
        OutlinedTextField(zone, { zone = it }, label = { Text("IANA 时区") })
        Row { Switch(reminders, { reminders = it }); Text("本次站内休息提醒（默认关闭）") }
        Action("刷新本人会话（不会自动继续）") { session.reload() }
        if (session.session == null || session.status == "ended") {
            Action("明确开始学习") { session.start(goal, work.toInt(), rest.toInt(), reminders, zone) }
        }

        session.session?.let { value ->
            Text(value["goal"].analyticsText(), style = MaterialTheme.typography.headlineSmall)
            val label = when (session.status) {
                "working" -> "学习中"; "resting" -> "休息中"; "paused" -> "已暂停"; "ended" -> "已结束"; else -> "未知"
            }
            Text("状态：$label · 已确认约 ${session.confirmedSeconds} 秒", style = MaterialTheme.typography.titleLarge)
            Text(if (session.status == "resting") "休息剩余 ${session.breakSeconds} 秒" else
                "学习剩余 ${session.remainingSeconds} 秒", style = MaterialTheme.typography.titleLarge)
            Text("本次设置：学习 ${value["work_minutes"].analyticsText()} 分钟 / 休息 ${value["break_minutes"].analyticsText()} 分钟 · ${value["time_zone"].analyticsText()}")
            if (!session.owner) Text("另一设备拥有计时；此处只读。明确暂停或继续可接管，不会自动抢回。")
            if (!session.active && session.status == "working") Text("计时尚未继续；恢复或刷新不会自动计时，请明确继续。")
            session.prompt?.let { Text(it, style = MaterialTheme.typography.titleLarge) }
            if (session.status != "ended") {
                Action(if (session.owner) "继续学习（休息中可提前继续）" else "明确继续并接管此会话") { session.command("resume") }
                if (session.status == "working") Action("暂停学习") { session.command("pause") }
                if (session.owner) {
                    OutlinedButton(onClick={nextGoal="";switching=true},enabled=!busy && !session.busy && foreground) {
                        Text("切换任务（确认后暂停，需明确继续）")
                    }
                    if (session.status == "working") {
                        Action("现在休息") { session.command("start_break") }
                        if (session.active) Action("稍后5分钟提醒") { session.command("snooze", minutes = 5) }
                    }
                    if (session.status in listOf("working", "resting")) {
                        Action("跳过本次休息（仍需明确继续）") { session.command("skip_break") }
                    }
                    Action("明确保存本次设置") { session.command("configure", work = work.toInt(),
                        rest = rest.toInt(), reminders = reminders, zone = zone) }
                }
                Action("结束本次会话") { session.command("end") }
            }
        }
        OutlinedButton(onClick = { deleting = true }, enabled = !busy) { Text("清除本人全部会话数据") }
    }
    if (deleting) AlertDialog(onDismissRequest = { deleting = false }, title = { Text("清除本人会话？") },
        text = { Text("停止并删除本人的全部会话数据，不删除正常学习记录。") },
        confirmButton = { TextButton(onClick = { deleting = false; run { session.deleteData() } }) { Text("确认清除") } },
        dismissButton = { TextButton(onClick = { deleting = false }) { Text("取消") } })
    if(switching)AlertDialog(onDismissRequest={switching=false},title={Text("切换任务并暂停")},
        text={Column{
            Text("只更新本次目标并暂停，保留累计时间，不修改任何学习记录。必须再明确继续。")
            OutlinedTextField(nextGoal,{if(it.length<=200)nextGoal=it},label={Text("新任务目标（1–200字）")})
        }},confirmButton={TextButton(enabled=nextGoal.isNotBlank(),onClick={
            switching=false;run{session.command("switch_task",goal=nextGoal)}
        }){Text("确认切换")}},dismissButton={TextButton(onClick={switching=false}){Text("取消")}})
}

@Composable
fun FocusHost(state: AppState) {
    val session by state.focusSession.collectAsState()
    val foreground by state.focusForeground.collectAsState()
    val token by state.token.collectAsState()
    var revision by remember { mutableIntStateOf(0) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(token?.accessToken) { if (token != null) state.restoreFocus() }
    DisposableEffect(state) {
        onDispose { state.focusSession.value?.let { state.closeFocusSession(it) } }
    }
    LaunchedEffect(session, foreground) {
        session?.let { s ->
            try { if (foreground) s.foregrounded() else s.background() }
            catch (e: Exception) { error = e.message }
            revision++
        }
    }
    LaunchedEffect(session) {
        error = null
        val s = session ?: return@LaunchedEffect
        while (true) {
            delay(1000)
            try { s.tick(); if (s.active) error = null }
            catch (e: Exception) { error = "${e.message}；请刷新后手动继续" }
            revision++
        }
    }
    val s = session
    @Suppress("UNUSED_VARIABLE") val redraw = revision
    if (s != null && s.session != null && s.status != "ended") {
        Column {
            Text("学习会话 · 已确认约 ${s.confirmedSeconds} 秒 · " +
                if (s.status == "resting") "休息剩余 ${s.breakSeconds} 秒" else "学习剩余 ${s.remainingSeconds} 秒")
            if (s.status == "paused") Text("已暂停；请明确继续")
            if (s.status == "working" && !s.active) Text("本机未继续计时，请明确继续")
            s.prompt?.let { Text(it, style = MaterialTheme.typography.titleLarge) }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())) {
                TextButton(onClick = { state.focusControls.value = true }) { Text("会话控制 / 设置") }
                mapOf("pause" to "暂停", "resume" to "明确继续", "start_break" to "休息",
                    "snooze" to "稍后5分钟", "end" to "结束").forEach { (action, label) ->
                    TextButton(onClick = { scope.launch {
                        try { error = null; s.command(action, minutes = if (action == "snooze") 5 else null) }
                        catch (e: Exception) { error = "${e.message}；请刷新后手动继续" }
                        revision++
                    } }, enabled = !s.busy && foreground &&
                        (s.owner || action !in listOf("start_break", "snooze")) &&
                        (action !in listOf("start_break", "snooze", "pause") || s.status == "working") &&
                        (action != "snooze" || s.active)) {
                        Text(if (action == "resume" && !s.owner) "明确继续并接管" else label)
                    }
                }
            }
        }
    }
}
