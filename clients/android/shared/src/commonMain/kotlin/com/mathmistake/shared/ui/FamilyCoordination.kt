package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.PasswordVisualTransformation
import kotlinx.coroutines.launch
import kotlinx.serialization.json.*

@Composable
internal fun FamilyCredentialChangeDialog(m: FamilyModel, onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    var current by remember { mutableStateOf("") }
    var next by remember { mutableStateOf("") }
    var confirmation by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var changed by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    fun clear() { current = ""; next = ""; confirmation = "" }
    DisposableEffect(Unit) { onDispose { clear() } }
    AlertDialog(
        onDismissRequest = { clear(); onClose() },
        title = { Text("修改我自己的独立账号密码") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text("当前登录账号：${m.accountId}。仅限已设置独立密码的本人账号，不能替孩子修改或找回密码。")
                Text("必须在线；密码不保存、不排队。修改后全部刷新会话被撤销，当前访问令牌可能暂时仍有效，请退出并重新登录。")
                if (!changed) {
                    OutlinedTextField(current,{current=it},label={Text("当前密码")},visualTransformation=PasswordVisualTransformation(),enabled=!busy)
                    OutlinedTextField(next,{next=it},label={Text("新密码（12–128 UTF-8 字节）")},visualTransformation=PasswordVisualTransformation(),enabled=!busy)
                    OutlinedTextField(confirmation,{confirmation=it},label={Text("再次输入新密码")},visualTransformation=PasswordVisualTransformation(),enabled=!busy)
                    if (confirmation.isNotEmpty() && confirmation != next) Text("两次新密码不一致")
                }
                if (error.isNotEmpty()) Text(error)
                if (busy) LinearProgressIndicator()
                if (changed) Text("密码已修改，输入已清除。请到设置退出并用新密码重新登录。")
            }
        },
        confirmButton = {
            if (!changed) TextButton(enabled=!busy && current.isNotEmpty() && next.isNotEmpty() && confirmation==next,onClick={
                busy=true; error=""
                scope.launch {
                    try { m.changeCredentials(current,next); clear(); changed=true }
                    catch (_:Exception) { error="修改未确认，请检查当前密码、新密码长度与网络；未自动重试。若已修改，请用新密码重新登录。" }
                    finally { busy=false }
                }
            }) { Text("在线修改我的密码") }
        },
        dismissButton = { TextButton(onClick={clear();onClose()}) { Text(if (changed) "完成" else "取消（清除输入）") } },
    )
}

@Composable
internal fun ReportFacts(value: JsonElement) {
    when (value) {
        is JsonObject -> value.forEach { (key, item) ->
            if (key !in listOf("answer", "images", "steps", "raw_answer")) {
                if (item is JsonObject || item is JsonArray) { Text(key, style = MaterialTheme.typography.titleSmall); ReportFacts(item) }
                else Text("$key: ${item.familyText()}")
            }
        }
        is JsonArray -> value.forEach { ReportFacts(it) }
        else -> Text(value.familyText())
    }
}

@Composable
internal fun FamilyCoordination(m: FamilyModel) {
    val scope = rememberCoroutineScope()
    val fields = remember { mutableStateMapOf<String, String>().apply { putAll(m.draftFields) } }
    LaunchedEffect(m.draftFields.toMap()) {
        fields.keys.filter { m.durable(it) && it !in m.draftFields }.forEach(fields::remove)
    }
    var report by remember { mutableStateOf<JsonObject?>(null) }
    var proposals by remember { mutableStateOf(emptyList<JsonObject>()) }
    var disputes by remember { mutableStateOf(emptyList<JsonObject>()) }
    var handoff by remember { mutableStateOf<JsonObject?>(null) }
    var assistance by remember { mutableStateOf(m.draftFields["companion:${m.childId}:assistance"] ?: "none") }
    var participated by remember { mutableStateOf(false) }
    fun key(kind: String, name: String) = "$kind:${m.childId}:$name"
    fun v(k: String) = fields[k].orEmpty().trim()
    @Composable fun field(k: String, label: String, locked: Boolean = false) {
        OutlinedTextField(fields[k].orEmpty(), { fields[k] = it; m.saveField(k, it) }, label = { Text(label) },
            enabled = !m.busy && !locked, modifier = Modifier.fillMaxWidth())
    }
    @Composable fun action(label: String, allowed: Boolean = true, work: suspend () -> Unit) {
        OutlinedButton(onClick = { scope.launch { m.run(work) } }, enabled = !m.busy && allowed) { Text(label) }
    }
    Text("共享争议与暂停", style = MaterialTheme.typography.titleMedium)
    Text("报告争议将撤销这对关系的共享访问，不是法律监护核验或裁定。")
    field("relationship_id", "关系 UUID"); field("dispute_reason", "争议原因（不保存草稿）")
    action("报告争议并停止共享") {
        require(v("dispute_reason").isNotBlank())
        m.stableWrite("dispute","/family/disputes", buildJsonObject {
            put("relationship_id", v("relationship_id")); put("reason", v("dispute_reason"))
        })
        fields["dispute_reason"] = ""; m.refresh()
    }
    action("查看我的争议") { disputes = m.request("/family/disputes").familyItems() }
    disputes.forEach { Text("${it["reason"].familyText()} · ${it["created_at"].familyText()}") }
    if (m.child != null) {
        Text("孩子独立登录交接", style = MaterialTheme.typography.titleMedium)
        Text("仅未认领托管档案可交接。孩子自行设密码并控制共享，家长没有密码重置后门。交接码不落盘。")
        action("确认生成一次性交接码", m.child?.get("managed_child") == JsonPrimitive(true)) {
            handoff = m.request("/family/handoffs", "POST", buildJsonObject { put("child_id", m.childId); put("confirmed", true) })
        }
        handoff?.let { h ->
            androidx.compose.foundation.text.selection.SelectionContainer { Text(h["code"].familyText()) }
            Text("对象 ${h["child_id"].familyText()} · 到期 ${h["expires_at"].familyText()}")
            action("撤销此交接码") { m.request("/family/handoffs/${h["id"].familyText()}", "DELETE"); handoff = null }
            TextButton(onClick = { handoff = null }) { Text("关闭（码不保存）") }
        }
        Text("聚合进展 / 反馈 / 诊断", style = MaterialTheme.typography.titleMedium)
        Text("不含孩子私密原始答案或图片；时间投入不等于掌握度。")
        listOf("progress" to "read_progress", "diagnosis" to "read_progress", "feedback" to "read_feedback").forEach { (path, permission) ->
            action("读取 $path", m.can(permission)) { report = m.request("/family/children/${m.childId}/$path") }
        }
        report?.let { ReportFacts(it) }
        Text("陪伴作答（非独立）", style = MaterialTheme.typography.titleMedium)
        Text("实际操作者为当前家长；陪伴记录不是孩子自主作答，不用于掌握度证明。")
        field(key("companion","mistake_id"), "孩子错题 UUID", m.locked("companion"))
        field(key("companion","paper_id"),"或整卷 UUID（填写时使用试卷题目）",m.locked("companion"))
        field(key("companion","question_id"),"试卷题目 UUID",m.locked("companion"))
        field(key("companion","answer"), "共同讨论后的作答", m.locked("companion"))
        listOf("none","reading","hint","worked_example","dictated").forEach { a ->
            FilterChip(assistance == a, onClick = { assistance = a; m.saveField(key("companion","assistance"),a) }, label = { Text(a) }, enabled = !m.locked("companion"))
        }
        Row { Checkbox(participated, { participated = it }); Text("孩子实际参与（不保存确认）") }
        action(if (m.locked("companion")) "按原内容重试陪伴记录" else "明确保存陪伴记录",
            m.can("companion_work") && (participated || m.locked("companion"))) {
            m.stableWrite("companion", "/family/children/${m.childId}/companion-works", buildJsonObject {
                if (v(key("companion","paper_id")).isEmpty()) put("mistake_id",v(key("companion","mistake_id")))
                else { put("paper_id",v(key("companion","paper_id"))); put("question_id",v(key("companion","question_id"))) }
                put("answer", v(key("companion","answer")))
                put("status","answered"); put("assistance",assistance); put("learner_participated",true)
            })
        }
        if (m.locked("companion")) action("明确放弃待确认陪伴请求") { m.abandon(m.key("companion")) }
        Text("提议 / 调整共享计划", style = MaterialTheme.typography.titleMedium)
        Text("孩子决定接受或拒绝；调整需读取当前计划版本。409保留原提议，不盲目覆盖，不能代完成任务。")
        action("读取可调整的孩子计划", m.can("manage_plans")) {
            m.plans = m.request("/family/children/${m.childId}/plans").familyItems()
        }
        m.plans.forEach { plan ->
            action("调整 ${plan["name"].familyText()} · 版本 ${plan["updated_at"].familyText()}", !m.locked("proposal")) {
                val values = mutableMapOf("plan_id" to plan["id"].familyText(),"base_updated_at" to plan["updated_at"].familyText())
                listOf("name","exam_date","time_zone","minutes_per_day").forEach { values[it] = plan[it].familyText() }
                values.forEach { (name,value) -> val target = key("proposal",name); fields[target] = value; m.saveField(target,value) }
            }
        }
        action("读取计划提议", m.can("manage_plans")) { proposals = m.request("/family/children/${m.childId}/plan-proposals").familyItems() }
        proposals.forEach { Text("${(it["settings"] as? JsonObject)?.get("name").familyText()} · ${it["state"].familyText()} · 版本 ${it["updated_at"].familyText()}") }
        linkedMapOf("plan_id" to "调整已有计划 UUID（新建留空）","base_updated_at" to "原计划版本 RFC3339","name" to "计划名称",
            "exam_date" to "考试日期 YYYY-MM-DD","time_zone" to "IANA 时区（如 Asia/Shanghai）","minutes_per_day" to "每天分钟 5–240","note" to "提议说明").forEach { (name,label) ->
            field(key("proposal",name), label, m.locked("proposal"))
        }
        action(if (m.locked("proposal")) "按原版本重试提议" else "发送提议给孩子决定", m.can("manage_plans")) {
            val minutes = v(key("proposal","minutes_per_day")).toIntOrNull() ?: 0
            if (!m.locked("proposal")) require(minutes in 5..240 && v(key("proposal","name")).isNotBlank())
            m.stableWrite("proposal", "/family/children/${m.childId}/plan-proposals", buildJsonObject {
                listOf("plan_id","base_updated_at").forEach { name -> v(key("proposal",name)).takeIf(String::isNotBlank)?.let { put(name,it) } }
                put("settings",buildJsonObject {
                    listOf("name","exam_date","time_zone").forEach { name -> put(name,v(key("proposal",name))) }; put("minutes_per_day",minutes)
                })
                put("note",v(key("proposal","note")))
            })
        }
        if (m.locked("proposal")) action("明确放弃待确认计划提议") { m.abandon(m.key("proposal")) }
    }
    DisposableEffect(Unit) { onDispose { handoff = null } }
}
