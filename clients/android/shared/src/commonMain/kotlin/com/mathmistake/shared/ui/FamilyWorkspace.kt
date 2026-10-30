package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import kotlinx.serialization.json.*

@Composable
private fun FamilyPermissions(selected: Set<String>, allowed: Set<String> = familyPermissions.keys,
    enabled: Boolean = true, change: (Set<String>) -> Unit) {
    familyPermissions.forEach { (key, label) ->
        if (key in allowed) Row {
            Checkbox(key in selected, onCheckedChange = { change(if (it) selected + key else selected - key) }, enabled = enabled)
            Text(label, Modifier.padding(top = 12.dp))
        }
    }
}

@Composable
fun FamilyWorkspace(state: AppState, onCapture: () -> Unit = {}) {
    val scope = rememberCoroutineScope()
    var model by remember { mutableStateOf<FamilyModel?>(null) }
    val subjects by state.subjects.collectAsState()
    LaunchedEffect(state) {
        state.notebookScope()?.let { identity ->
            model = FamilyModel(identity, { state.notebookScope() },
                send = { p, m, b -> state.notebookRequest(p, m, b, identity) })
            model?.load()
        }
    }
    val m = model
    if (m == null) { Text("请登录并连接在线服务，家庭权限操作不能离线发送"); return }
    var safety by remember(m.identity) { mutableStateOf(false) }
    if (safety) { FamilySafetyWorkspace(state,m,onBack={safety=false}); return }
    var capturing by remember(m.identity, m.childId) { mutableStateOf(false) }
    var importingSheet by remember(m.identity, m.childId) { mutableStateOf(false) }
    var changingCredentials by remember(m.identity) { mutableStateOf(false) }
    if (changingCredentials) FamilyCredentialChangeDialog(m) { changingCredentials = false }
    if (capturing) {
        Column {
            Text("操作者：家长 · 目标：${m.child?.get("nickname").familyText()} · 原题留在家长账号，审核后返回选择发送（必须在线）")
            OutlinedButton(onClick = { capturing = false; scope.launch { m.loadSources("") } }) { Text("返回选择要发送的题目") }
            if (importingSheet) {
                OutlinedButton(onClick = { importingSheet = false }) { Text("返回图片录入") }
                SheetImportScreen(state, onReview = { state.resumeSheetMistake(it, false); importingSheet = false })
            } else CaptureScreen(state, onCapture, onSheetImport = { importingSheet = true })
        }
        return
    }
    val fields = remember(m.identity) { mutableStateMapOf<String, String>().apply { putAll(m.draftFields) } }
    var declaration by remember(m.identity) { mutableStateOf(false) }
    var childDeclaration by remember(m.identity) { mutableStateOf(false) }
    var confirmed by remember(m.identity) { mutableStateOf(false) }
    var requested by remember(m.identity) { mutableStateOf(setOf("read_summary")) }
    var granted by remember(m.identity) { mutableStateOf(emptySet<String>()) }
    var relationship by remember(m.identity) { mutableStateOf("parent") }
    var code by remember(m.identity) { mutableStateOf("") }
    var createdCode by remember(m.identity) { mutableStateOf<JsonObject?>(null) }
    var sourceId by remember(m.identity, m.childId) { mutableStateOf("") }
    var revokePath by remember { mutableStateOf<String?>(null) }
    var abandonKey by remember { mutableStateOf<String?>(null) }
    var editRelation by remember { mutableStateOf<JsonObject?>(null) }
    var editScopes by remember { mutableStateOf(emptySet<String>()) }
    val seenAcknowledgements = remember(m.identity) { mutableMapOf<String, Int>() }
    LaunchedEffect(m.acknowledged.toMap()) {
        m.acknowledged.forEach { (key, count) ->
            if (seenAcknowledgements[key] != count) {
                seenAcknowledgements[key] = count
                if (key == "child:") {
                    fields["nickname"] = ""; fields["grade"] = ""; childDeclaration = false
                } else {
                    fields.keys.filter { it.startsWith("$key:") }.forEach { fields.remove(it) }
                    if (key == "capture:${m.childId}") sourceId = ""
                }
            }
        }
    }
    val clipboard = LocalClipboardManager.current
    fun value(key: String) = fields[key].orEmpty().trim()
    val subjectId = value("capture:${m.childId}:subject_id").toIntOrNull()
    @Composable fun field(key: String, label: String, locked: Boolean = false) {
        OutlinedTextField(fields[key].orEmpty(), onValueChange = { fields[key] = it; m.saveField(key, it) }, label = { Text(label) },
            enabled = !m.busy && !locked, modifier = Modifier.fillMaxWidth())
    }
    @Composable fun action(label: String, allowed: Boolean = true, block: suspend () -> Unit) {
        OutlinedButton(onClick = { scope.launch { block() } }, enabled = !m.busy && allowed) { Text(label) }
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("家庭与家长", style = MaterialTheme.typography.titleLarge)
        Text("在线明确授权 · 自我声明 / 双方确认，不是法定监护认证。没有屏幕或浏览历史权限。")
        if (m.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        m.error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        if (m.notice.isNotEmpty()) Text(m.notice)
        action("刷新家庭关系") { m.load() }
        action("修改我自己的独立账号密码") { changingCredentials = true }
        action("本人恢复码 / 有界家庭争议与实际操作员处理") { safety = true }
        key(m.identity, m.childId) { FamilyCoordination(m) }
        action("清除本机家庭草稿与待确认请求（不删除服务端）") {
            m.purgeDrafts(); fields.keys.filter(m::durable).forEach(fields::remove)
        }
        Text("我收到的邀请与共享（无需开启家长档案）", style = MaterialTheme.typography.titleMedium)
        OutlinedTextField(code, onValueChange = { code = it; m.clearPreview(); granted = emptySet(); confirmed = false },
            label = { Text("粘贴邀请码（不保存）") }, enabled = !m.busy)
        action("预览邀请") { m.previewCode(code) }
        if (m.preview.isNotEmpty()) {
            Text("邀请人：${m.preview["parent_name"].familyText()} · 自我声明，非监护认证")
            FamilyPermissions(granted, m.preview["requested_scopes"].familyScopes(), !m.busy) { granted = it }
            Row {
                Checkbox(confirmed, onCheckedChange = { confirmed = it }, enabled = !m.busy)
                Text("我主动确认仅共享所选权限", Modifier.padding(top = 12.dp))
            }
            action("接受所选共享", confirmed) {
                m.accept(granted, confirmed)
                if (m.error == null) code = ""
            }
        }
        m.relationships.forEach { relation ->
            Text("${relation["parent_name"].familyText()} → ${relation["nickname"].familyText()}")
            Text("${relation["status"].familyText()} · 自我声明 / 双方确认 · ${relation["granted_scopes"].familyScopes().joinToString("、")}")
            if (relation["status"].familyText() == "active") {
                if (m.mayEdit(relation)) action("调整共享") {
                    editRelation = relation; editScopes = relation["granted_scopes"].familyScopes()
                }
                action("解除关系") { revokePath = "/family/relationships/${relation["id"].familyText()}" }
            }
        }
        if (m.profile["enabled"] != JsonPrimitive(true)) {
            Text("开启家长协助（接收邀请不需要开启）", style = MaterialTheme.typography.titleMedium)
            field("parent_name", "家长称呼")
            Row {
                Checkbox(declaration, onCheckedChange = { declaration = it })
                Text("我声明为家长或监护人并对协助负责（非法律核验）", Modifier.padding(top = 12.dp))
            }
            action("开启家长档案", declaration) { m.enable(value("parent_name"), declaration) }
        } else {
            Text("家长档案：${m.profile["display_name"].familyText()} · 自我声明")
            Text("创建托管孩子档案（无需手机号）", style = MaterialTheme.typography.titleMedium)
            Text("独立学习档案，暂不提供孩子独立登录或凭据。已有学生账号请使用邀请。")
            field("nickname", "昵称", m.locked("child")); field("grade", "年级 1–12", m.locked("child"))
            Row {
                Checkbox(childDeclaration, onCheckedChange = { childDeclaration = it }, enabled = !m.locked("child"))
                Text("我声明对该托管孩子承担监护责任", Modifier.padding(top = 12.dp))
            }
            action(if (m.locked("child")) "按原内容重试创建" else "创建托管档案") {
                m.createChild(value("nickname"), value("grade").toIntOrNull() ?: 0, childDeclaration)
            }
            if (m.locked("child")) action("放弃此次待确认创建") { abandonKey = m.key("child") }
            Text("邀请已有学生账号", style = MaterialTheme.typography.titleMedium)
            FamilyPermissions(requested, enabled = !m.busy) { requested = it }
            Row {
                FilterChip(relationship == "parent", onClick = { relationship = "parent" }, label = { Text("家长") })
                FilterChip(relationship == "guardian", onClick = { relationship = "guardian" }, label = { Text("监护人") })
            }
            action("创建一次性邀请码") {
                val result = m.createInvitation(requested, relationship)
                if (state.notebookScope() == m.identity) createdCode = result
            }
            m.invitations.forEach { invite ->
                Text("邀请 · ${invite["status"].familyText()} · 到期 ${invite["expires_at"].familyText()}")
                action("撤销邀请", invite["status"].familyText() == "pending") {
                    revokePath = "/family/invitations/${invite["id"].familyText()}"
                }
            }
            Text("选择协助对象（不会切换成孩子账号）", style = MaterialTheme.typography.titleMedium)
            m.children.forEach { child ->
                Row {
                    RadioButton(m.childId == child["child_id"].familyText(), onClick = { m.select(child) })
                    Text("${child["nickname"].familyText()} · ${child["grade"].familyText()}年级", Modifier.padding(top = 12.dp))
                }
            }
            m.child?.let { child ->
                Text("当前为家长协助孩子 ${child["nickname"].familyText()}", style = MaterialTheme.typography.titleLarge)
                Text("家长协助 PARENT_ASSISTED；不会生成独立作答或掌握证据。")
                action("查看学习摘要", m.can("read_summary")) { m.loadSummary() }
                if (m.summary.isNotEmpty()) {
                    val overview = m.summary["overview"] as? JsonObject ?: JsonObject(emptyMap())
                    Text("学习摘要（孩子本人学习记录 · 服务端统计）")
                    Text("错题 ${overview["total_mistakes"].familyText()} · 已掌握 ${overview["mastered_count"].familyText()}")
                    Text("本周新增 ${overview["week_new_count"].familyText()} · 本周复习 ${overview["week_review_count"].familyText()}")
                    Text("连续学习 ${overview["streak_days"].familyText()} 天")
                    Text("不含私密笔记、完整错题正文、屏幕或浏览历史")
                }
                Text("协助录入", style = MaterialTheme.typography.titleMedium)
                Text("相册 / 图片 / 整页裁切 → 审核 OCR → 返回选择发送给孩子。家长原题保留；发送必须在线，不复制已有作答及个人笔记。")
                action("相册 / 图片 / 整页裁切并审核", m.can("assist_capture") && !m.locked("capture")) { state.refreshSubjects(); capturing = true }
                action("加载学科", m.can("assist_capture")) { state.refreshSubjects() }
                subjects.forEach { subject ->
                    FilterChip(subjectId == subject.id, onClick = {
                        val key = "capture:${m.childId}:subject_id"
                        fields[key] = subject.id.toString(); m.saveField(key,subject.id.toString())
                    },
                        label = { Text(subject.name) }, enabled = m.can("assist_capture") && !m.locked("capture"))
                }
                val capture = "capture:${m.childId}"
                field("$capture:stem", "题干文本", m.locked("capture") || !m.can("assist_capture"))
                field("$capture:answer", "正确答案（可选）", m.locked("capture") || !m.can("assist_capture"))
                action(if (m.locked("capture")) "按原内容重试录入" else "协助录入文本",
                    m.can("assist_capture") && (m.locked("capture") || (subjectId != null && value("$capture:stem").isNotEmpty()))) {
                    m.capture(buildJsonObject {
                        put("subject_id", subjectId)
                        put("content", buildJsonObject { put("stem_text", value("$capture:stem")); put("answer", value("$capture:answer")) })
                    })
                }
                if (m.locked("capture")) action("放弃此次待确认录入") { abandonKey = m.key("capture") }
                field("source_query", "搜索我的错题")
                action("从我的错题选择（含已拍摄图片）", m.can("assist_capture")) { m.loadSources(value("source_query")) }
                m.sources.forEach { source ->
                    Row {
                        RadioButton(sourceId == source["id"].familyText(),
                            onClick = { sourceId = source["id"].familyText() }, enabled = !m.locked("capture"))
                        Column {
                            Text((source["content"] as? JsonObject)?.get("stem_text").familyText()
                                .ifBlank { "图片题 · ${source["created_at"].familyText()}" })
                            Text("家长自己的题 · 图片 ${((source["content"] as? JsonObject)?.get("images") as? JsonArray)?.size ?: 0} 张")
                        }
                    }
                }
                action("复制选中错题及图片给孩子", m.can("assist_capture") && !m.locked("capture") && sourceId.isNotEmpty()) {
                    m.capture(buildJsonObject { put("source_mistake_id", sourceId) })
                }
                Text("安排学习计划", style = MaterialTheme.typography.titleMedium)
                Text("仅安排 / 查看，不能替孩子标记完成或掌握。使用孩子自己的已确认知识点与题目。")
                action("查看孩子计划", m.can("manage_plans")) { m.loadPlans() }
                m.plans.forEach { plan ->
                    Text("${plan["name"].familyText()} · 考试 ${plan["exam_date"].familyText()} · 每日 ${plan["minutes_per_day"].familyText()} 分钟")
                    Text("${plan["tasks"].familyRows().size}项任务 · ${plan["warnings"].familyScopes().joinToString("、")}")
                }
                val plan = "plan:${m.childId}"
                field("$plan:name", "计划名称", m.locked("plan") || !m.can("manage_plans"))
                field("$plan:date", "考试日期 YYYY-MM-DD", m.locked("plan") || !m.can("manage_plans"))
                field("$plan:zone", "IANA 时区（如 Asia/Shanghai）", m.locked("plan") || !m.can("manage_plans"))
                field("$plan:minutes", "每天分钟数（5–240）", m.locked("plan") || !m.can("manage_plans"))
                action(if (m.locked("plan")) "按原内容重试计划" else "创建孩子计划", m.can("manage_plans")) {
                    m.createPlan(buildJsonObject {
                        put("name", value("$plan:name")); put("exam_date", value("$plan:date"))
                        put("time_zone", value("$plan:zone").ifEmpty { "Asia/Shanghai" })
                        put("minutes_per_day", value("$plan:minutes").toIntOrNull() ?: 0)
                    })
                }
                if (m.locked("plan")) action("放弃此次待确认计划") { abandonKey = m.key("plan") }
            }
        }
        Text("协助操作历史（谁协助了谁）", style = MaterialTheme.typography.titleMedium)
        m.audit.forEach { item ->
            Text("${item["actor_name"].familyText()} · ${item["action"].familyText()} · ${item["status"].familyText()}")
            Text("孩子 ${item["child_id"].familyText()} · ${item["created_at"].familyText()}")
        }
        Text("不含屏幕截图或浏览历史。录入、计划、陪伴和提议草稿及失败请求按账号、环境和孩子保存；仅手动在线重试，不后台重放。邀请码、交接码、密码与同意确认不保存。")
        OutlinedButton(onClick = { state.navigate(Screen.Settings) }) { Text("返回设置") }
    }
    createdCode?.let { invite ->
        AlertDialog(onDismissRequest = { createdCode = null }, title = { Text("邀请码（仅此次显示）") },
            text = { Column {
                Text("请仅私下交给孩子；由其登录自己账号，预览并主动授权。此码不是法定监护证明。")
                SelectionContainer { Text(invite["code"].familyText()) }
                Text("到期 ${invite["expires_at"].familyText()}")
            } },
            confirmButton = { TextButton(onClick = { clipboard.setText(AnnotatedString(invite["code"].familyText())) }) { Text("复制邀请码") } },
            dismissButton = { TextButton(onClick = { createdCode = null }) { Text("关闭") } })
    }
    revokePath?.let { path ->
        AlertDialog(onDismissRequest = { revokePath = null }, title = { Text("确认撤销") },
            text = { Text("解除后家长访问立即结束，不会删除孩子的学习数据；或撤销该邀请。") },
            confirmButton = { TextButton(onClick = { revokePath = null; scope.launch { m.revoke(path) } }) { Text("确认撤销") } },
            dismissButton = { TextButton(onClick = { revokePath = null }) { Text("取消") } })
    }
    editRelation?.let { relation ->
        AlertDialog(onDismissRequest = { editRelation = null }, title = { Text("调整共享权限") },
            text = { Column {
                Text("仅孩子本人或托管档案创建者可调整。未授予屏幕、浏览记录或教师权限。")
                m.error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                FamilyPermissions(editScopes, enabled = !m.busy) { editScopes = it }
            } },
            confirmButton = { TextButton(enabled = !m.busy, onClick = { scope.launch {
                m.changeSharing(relation, editScopes); if (m.error == null) editRelation = null
            } }) { Text("确认共享") } },
            dismissButton = { TextButton(onClick = { editRelation = null }) { Text("取消") } })
    }
    abandonKey?.let { target ->
        AlertDialog(onDismissRequest = { abandonKey = null }, title = { Text("放弃此次待确认请求？") },
            text = { Text("服务端可能已保存。放弃仅解除本机重试锁定，不删除服务端数据；请先刷新检查再新增。") },
            confirmButton = { TextButton(onClick = { m.abandon(target); abandonKey = null }) { Text("放弃本机重试") } },
            dismissButton = { TextButton(onClick = { abandonKey = null }) { Text("取消") } })
    }
}
