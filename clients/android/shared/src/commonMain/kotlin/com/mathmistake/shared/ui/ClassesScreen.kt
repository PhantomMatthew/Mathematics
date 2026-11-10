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
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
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
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import com.mathmistake.shared.currentEpochSec
import com.mathmistake.shared.deviceUtcOffsetSec
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.model.Assignment
import com.mathmistake.shared.model.Invite
import com.mathmistake.shared.model.InviteStatus
import com.mathmistake.shared.model.OrgRole
import com.mathmistake.shared.model.SchoolClass
import com.mathmistake.shared.net.CompetitionClient

/** 班级：所有用户可加入/退出/查看作业；教师/管理员额外出现管理区（在线 REST，不进 sync）。 */
@Composable
fun ClassesScreen(state: AppState) {
    val managed by state.managedClass.collectAsState()
    val notice by state.notice.collectAsState()
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        notice?.let {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(it, color = MaterialTheme.colorScheme.primary, modifier = Modifier.weight(1f))
                TextButton(onClick = { state.dismissNotice() }) { Text("知道了") }
            }
        }
        val c = managed
        if (c != null) ManagedClassSection(state, c) else ClassesHome(state)
    }
}

@Composable
private fun ClassesHome(state: AppState) {
    val competitionClient = remember(state) { CompetitionClient(state::notebookRequest, state::notebookScope) }
    val orgs by state.orgs.collectAsState()
    val classes by state.classes.collectAsState()
    val allAssignments by state.myAssignments.collectAsState()
    val assignments = remember(allAssignments) { visibleMyAssignments(allAssignments) }
    val consent by state.detailConsent.collectAsState()
    val busy by state.busy.collectAsState()

    Text("班级", style = MaterialTheme.typography.titleLarge)
    JoinSection(state)
    HorizontalDivider()

    Text("我的班级", style = MaterialTheme.typography.titleMedium)
    if (classes.isEmpty()) Text("尚未加入任何班级")
    for (c in classes) {
        Column(Modifier.fillMaxWidth()) {
            Text("${c.name}（${c.orgName}）" + if (orgs.any { it.id == c.orgId && it.archived }) " 【已归档】" else "", style = MaterialTheme.typography.titleSmall)
            Text(
                "${if (c.myRole == OrgRole.TEACHER) "教师" else if (c.myRole == OrgRole.STUDENT) "学生" else "管理员"} · 学生 ${c.studentCount} · 教师 ${c.teacherCount}" +
                    if (c.archived) " · 已归档" else "",
                style = MaterialTheme.typography.bodySmall,
            )
            if (c.myRole == OrgRole.STUDENT) {
                Text("老师仅能看到班级聚合统计，不会看到你的个人错题。", style = MaterialTheme.typography.bodySmall)
                if (c.allowMistakeDetail) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Switch(checked = consent[c.id] == true, onCheckedChange = { state.setMistakeDetailConsent(c.id, it) }, enabled = !busy)
                        Text("向老师开放我的错题明细（可随时关闭）")
                    }
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (c.myRole == OrgRole.STUDENT || c.myRole == OrgRole.TEACHER) {
                    var confirm by remember(c.id) { mutableStateOf(false) }
                    if (confirm) {
                        Button(onClick = { confirm = false; state.leaveClass(c.id) }, enabled = !busy) { Text("确认退出") }
                        TextButton(onClick = { confirm = false }) { Text("取消") }
                    } else {
                        OutlinedButton(onClick = { confirm = true }, enabled = !busy) { Text("退出班级") }
                    }
                }
            }
        }
        HorizontalDivider()
    }

    Text("我的作业", style = MaterialTheme.typography.titleMedium)
    if (assignments.isEmpty()) Text("暂无作业")
    for (a in assignments) {
        val row = myRow(a)
        Column(Modifier.fillMaxWidth()) {
            Text("${a.title}（${a.className}）", style = MaterialTheme.typography.titleSmall)
            Text("知识点：${a.kpName.ifBlank { "知识点 ${a.kpId}" }}" + (row?.let { " · ${assignmentStudentLabel(it)}" } ?: ""), style = MaterialTheme.typography.bodySmall)
            if (a.kind == "bank_paper") {
                Text("题库试卷：${a.bankPaperTitle}（修订 ${a.bankPaperRevision}）", style = MaterialTheme.typography.bodySmall)
            }
            Button(onClick = { state.openAssignmentPractice(a) }, enabled = !busy && canOpenAssignment(a)) { Text("去练习") }
            if (a.kind == "bank_paper" && a.answerReviewEnabled && row != null) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Switch(checked = row.answerShared, onCheckedChange = { shared ->
                        state.launch("更新作答分享失败") {
                            competitionClient.shareAnswers(a.id, shared)
                            state.refreshClasses()
                        }
                    }, enabled = !busy)
                    Text("允许本班教师查看我的作答并评分", style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
    HorizontalDivider()
    TeacherHome(state, orgs, classes)
}

@Composable
private fun JoinSection(state: AppState) {
    val preview by state.invitePreview.collectAsState()
    val busy by state.busy.collectAsState()
    var code by remember { mutableStateOf("") }
    var consent by remember { mutableStateOf(false) }
    Text("加入班级", style = MaterialTheme.typography.titleMedium)
    OutlinedTextField(
        value = code,
        onValueChange = { code = it; consent = false; state.clearInvitePreview() },
        label = { Text("邀请码（8 位）") },
        singleLine = true,
    )
    OutlinedButton(onClick = { state.previewInvite(code) }, enabled = !busy && code.isNotBlank()) { Text("查看邀请码信息") }
    preview?.let { p ->
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("${p.orgName} · ${p.className.ifBlank { "（教师邀请）" }}", style = MaterialTheme.typography.titleSmall)
            if (p.teacherNicknames.isNotEmpty()) Text("老师：${p.teacherNicknames.joinToString("、")}")
            if (p.status != InviteStatus.ACTIVE) Text("该邀请码不可用（${inviteStatusLabel(p.status)}）", color = MaterialTheme.colorScheme.error)
            if (p.alreadyMember) Text("你已在该班级中")
            if (p.requiresConsent) {
                Text("加入后老师可看到：${p.sharedWithTeacher.joinToString("、").ifBlank { "班级聚合学习统计" }}", style = MaterialTheme.typography.bodySmall)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked = consent, onCheckedChange = { consent = it })
                    Text("我同意向老师共享学习统计（仅聚合，可随时退出撤销）")
                }
            }
            Button(
                onClick = { state.joinClass(code, consent || !p.requiresConsent); code = ""; consent = false },
                enabled = !busy && p.status == InviteStatus.ACTIVE && !p.alreadyMember && (consent || !p.requiresConsent),
            ) { Text("加入") }
        }
    }
}

fun inviteStatusLabel(status: String): String = when (status) {
    InviteStatus.ACTIVE -> "有效"
    InviteStatus.EXPIRED -> "已过期"
    InviteStatus.REVOKED -> "已撤销"
    InviteStatus.EXHAUSTED -> "已用完"
    else -> status
}

@Composable
private fun TeacherHome(state: AppState, orgs: List<com.mathmistake.shared.model.Org>, classes: List<SchoolClass>) {
    val busy by state.busy.collectAsState()
    val subjects by state.subjects.collectAsState()
    Text("教师 / 管理", style = MaterialTheme.typography.titleMedium)
    var orgName by remember { mutableStateOf("") }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        OutlinedTextField(value = orgName, onValueChange = { orgName = it }, label = { Text("机构名称") }, singleLine = true)
        OutlinedButton(onClick = { state.createOrg(orgName, "SCHOOL"); orgName = "" }, enabled = !busy && orgName.isNotBlank()) { Text("创建机构") }
    }

    val archivedOrgs = orgs.filter { it.archived }
    if (archivedOrgs.isNotEmpty()) {
        Text("已归档机构（只读）：${archivedOrgs.joinToString("、") { it.name }}", style = MaterialTheme.typography.bodySmall)
    }
    val creatable = orgsForClassCreation(orgs).filter { !it.archived }
    if (creatable.isNotEmpty()) {
        var orgIdx by remember { mutableStateOf(0) }
        var menu by remember { mutableStateOf(false) }
        var name by remember { mutableStateOf("") }
        var grade by remember { mutableStateOf("") }
        var subjectId by remember { mutableStateOf<Int?>(null) }
        var subjectMenu by remember { mutableStateOf(false) }
        val org = creatable[orgIdx.coerceIn(0, creatable.lastIndex)]
        Text("新建班级", style = MaterialTheme.typography.titleSmall)
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("机构：")
            TextButton(onClick = { menu = true }) { Text(org.name) }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                creatable.forEachIndexed { i, o -> DropdownMenuItem(text = { Text(o.name) }, onClick = { orgIdx = i; menu = false }) }
            }
        }
        OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("班级名称") }, singleLine = true)
        OutlinedTextField(value = grade, onValueChange = { grade = it }, label = { Text("年级 1-12（可选）") }, singleLine = true)
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("学科：")
            TextButton(onClick = { subjectMenu = true }) { Text(subjects.firstOrNull { it.id == subjectId }?.name ?: "不限") }
            DropdownMenu(expanded = subjectMenu, onDismissRequest = { subjectMenu = false }) {
                DropdownMenuItem(text = { Text("不限") }, onClick = { subjectId = null; subjectMenu = false })
                subjects.forEach { s -> DropdownMenuItem(text = { Text(s.name) }, onClick = { subjectId = s.id; subjectMenu = false }) }
            }
        }
        Button(onClick = { state.createClass(org.id, name, grade, subjectId); name = "" }, enabled = !busy && name.isNotBlank()) { Text("创建班级") }
    }

    val manageable = manageableClasses(orgs, classes)
    if (manageable.isNotEmpty()) {
        Text("管理班级", style = MaterialTheme.typography.titleSmall)
        for (c in manageable) {
            TextButton(onClick = { state.openManagedClass(c) }) {
                Text("${c.name}（${c.orgName}）" + if (orgs.any { it.id == c.orgId && it.archived }) " 【已归档】" else "")
            }
        }
    }
}

@Composable
private fun ManagedClassSection(state: AppState, c: SchoolClass) {
    val orgs by state.orgs.collectAsState()
    val members by state.classMembers.collectAsState()
    val invites by state.classInvites.collectAsState()
    val orgInvites by state.orgInvites.collectAsState()
    val stats by state.classStats.collectAsState()
    val assignments by state.classAssignments.collectAsState()
    val detail by state.assignmentDetail.collectAsState()
    val busy by state.busy.collectAsState()
    val isAdmin = orgs.any { it.id == c.orgId && it.myRole == OrgRole.ORG_ADMIN }

    Row(verticalAlignment = Alignment.CenterVertically) {
        TextButton(onClick = { state.closeManagedClass() }) { Text("← 返回") }
        Text(c.name, style = MaterialTheme.typography.titleLarge)
    }

    Text("邀请码", style = MaterialTheme.typography.titleMedium)
    val archived = orgs.any { it.id == c.orgId && it.archived }
    if (archived) Text("该机构已归档（只读），无法创建邀请码", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
    InviteCreator(onCreate = { maxUses, hours -> state.createClassInvite(OrgRole.STUDENT, maxUses, hours) }, label = "学生邀请码", busy = busy || archived)
    InviteList(invites, busy, onRevoke = { state.revokeInvite(it) })
    if (isAdmin) {
        InviteCreator(onCreate = { maxUses, hours -> state.createOrgTeacherInvite(maxUses, hours) }, label = "教师邀请码（机构）", busy = busy || archived)
        InviteList(orgInvites, busy, onRevoke = { state.revokeInvite(it) })
    }
    HorizontalDivider()

    Text("班级统计（仅聚合）", style = MaterialTheme.typography.titleMedium)
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for (d in listOf(7, 30, 90)) OutlinedButton(onClick = { state.loadClassStats(d) }, enabled = !busy) { Text("近 $d 天") }
    }
    val st = stats
    if (st == null) Text("暂无统计") else {
        Text("学生 ${st.studentCount} · 错题 ${st.totalMistakes}（未掌握 ${st.unmasteredMistakes}，新增 ${st.newMistakes}，近期掌握 ${st.masteredInWindow}）")
        if (!st.suppressed) Text("复习完成 ${st.reviewsDone} 次 · 参与率 ${formatPercent(st.reviewParticipationRate)}（${st.studentsReviewed}/${st.studentCount}）· 逾期 ${st.overdueReviews}")
        statsSnapshotNotice(st)?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        val suppressedNotice = statsSuppressedNotice(st)
        Text("薄弱知识点", style = MaterialTheme.typography.titleSmall)
        if (suppressedNotice != null) Text(suppressedNotice, color = MaterialTheme.colorScheme.primary)
        else if (st.weakKps.isEmpty()) Text("暂无数据")
        for (w in st.weakKps) Text("${w.kpName.ifBlank { "知识点 ${w.kpId}" }} · 影响 ${w.studentsAffected} 人 · 未掌握 ${w.unmasteredCount} · 遗忘 ${w.totalLapses} 次")
    }
    HorizontalDivider()

    Text("成员（${members.size}）", style = MaterialTheme.typography.titleMedium)
    for (m in members) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                "${m.nickname.ifBlank { m.userId.take(8) }} · ${if (m.role == OrgRole.TEACHER) "教师" else "学生"}",
                modifier = Modifier.weight(1f),
            )
            var confirm by remember(m.userId) { mutableStateOf(false) }
            if (confirm) {
                TextButton(onClick = { confirm = false; state.removeClassMember(m.userId) }, enabled = !busy) { Text("确认移除", color = MaterialTheme.colorScheme.error) }
            } else {
                TextButton(onClick = { confirm = true }, enabled = !busy) { Text("移除") }
            }
        }
    }
    HorizontalDivider()

    AssignmentSection(state, assignments, detail, busy)
}

@Composable
private fun InviteCreator(onCreate: (String, String) -> Unit, label: String, busy: Boolean) {
    var maxUses by remember { mutableStateOf("") }
    var hours by remember { mutableStateOf("") }
    Text(label, style = MaterialTheme.typography.titleSmall)
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        OutlinedTextField(value = maxUses, onValueChange = { maxUses = it }, label = { Text("次数（可选）") }, singleLine = true, modifier = Modifier.weight(1f))
        OutlinedTextField(value = hours, onValueChange = { hours = it }, label = { Text("有效小时（可选）") }, singleLine = true, modifier = Modifier.weight(1f))
        OutlinedButton(onClick = { onCreate(maxUses, hours) }, enabled = !busy) { Text("生成") }
    }
}

@Composable
private fun InviteList(invites: List<Invite>, busy: Boolean, onRevoke: (String) -> Unit) {
    val clipboard = LocalClipboardManager.current
    for (i in invites) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                "${i.code} · ${if (i.role == OrgRole.TEACHER) "教师" else "学生"} · ${inviteStatusLabel(i.status)} · ${i.useCount}/${if (i.maxUses > 0) i.maxUses.toString() else "∞"}" +
                    (i.expiresAt?.let { " · 至 ${it.take(16).replace('T', ' ')}" } ?: ""),
                modifier = Modifier.weight(1f),
                style = MaterialTheme.typography.bodySmall,
            )
            TextButton(onClick = { clipboard.setText(AnnotatedString(i.code)) }) { Text("复制") }
            if (i.status == InviteStatus.ACTIVE) TextButton(onClick = { onRevoke(i.id) }, enabled = !busy) { Text("撤销") }
        }
    }
}

@Composable
private fun AssignmentSection(state: AppState, assignments: List<Assignment>, detail: Assignment?, busy: Boolean) {
    val competitionClient = remember(state) { CompetitionClient(state::notebookRequest, state::notebookScope) }
    val forest by state.knowledgeForest.collectAsState()
    var title by remember { mutableStateOf("") }
    var kpId by remember { mutableStateOf<Long?>(null) }
    var kpMenu by remember { mutableStateOf(false) }
    var per by remember { mutableStateOf("2") }
    var limit by remember { mutableStateOf("") }
    var dueAt by remember { mutableStateOf<Long?>(null) }
    var offsetsText by remember { mutableStateOf("") }
    val options = remember(forest) { flattenKnowledgePoints(forest).filter { it.level >= 3 || it.level == 0 } }

    Text("作业", style = MaterialTheme.typography.titleMedium)
    OutlinedTextField(value = title, onValueChange = { title = it }, label = { Text("作业标题") }, singleLine = true)
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("知识点：")
        TextButton(onClick = { kpMenu = true }) { Text(options.firstOrNull { it.id == kpId }?.name ?: "请选择") }
        DropdownMenu(expanded = kpMenu, onDismissRequest = { kpMenu = false }) {
            options.forEach { o -> DropdownMenuItem(text = { Text("${o.subjectName} · ${o.name}") }, onClick = { kpId = o.id; kpMenu = false }) }
        }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedTextField(value = per, onValueChange = { per = it }, label = { Text("每道错题出题数 1-5") }, singleLine = true, modifier = Modifier.weight(1f))
        OutlinedTextField(value = limit, onValueChange = { limit = it }, label = { Text("限时分钟（可选）") }, singleLine = true, modifier = Modifier.weight(1f))
    }
    val dueEpoch = dueAt
    val dueError = dueEpoch?.let { validateDueEpoch(it, currentEpochSec()) }
    val hasDue = dueEpoch != null
    // 无截止时偏移被禁用（服务端会 400）；开启截止后默认 24 小时
    LaunchedEffect(hasDue) { if (!hasDue) offsetsText = "" else if (offsetsText.isBlank()) offsetsText = "$DEFAULT_REMINDER_OFFSET_HOURS" }
    val offsetsParsed = parseReminderOffsets(offsetsText)
    var pickingDue by remember { mutableStateOf(false) }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        OutlinedButton(
            onClick = { pickingDue = true },
            modifier = Modifier.weight(1f).semantics { contentDescription = "选择作业截止日期和时间" },
        ) {
            Text(dueEpoch?.let { "截止 " + formatLocalDateTime(it, deviceUtcOffsetSec(it)) } ?: "选择截止时间（可选）")
        }
        if (hasDue) TextButton(onClick = { dueAt = null }) { Text("清除") }
    }
    dueError?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
    if (pickingDue) DateTimePickDialog(onDismiss = { pickingDue = false }) { dueAt = it; pickingDue = false }
    OutlinedTextField(
        value = offsetsText, onValueChange = { offsetsText = it }, singleLine = true, modifier = Modifier.fillMaxWidth(),
        enabled = hasDue, label = { Text("截止前提醒（小时，≤3 个，留空=不提醒）") },
        isError = hasDue && !offsetsParsed.ok, supportingText = { if (hasDue) offsetsParsed.error?.let { Text(it) } },
    )
    Button(
        onClick = { state.createAssignment(title, kpId, per, limit, dueEpoch, offsetsParsed.value) },
        enabled = !busy && title.isNotBlank() && kpId != null && dueError == null && (!hasDue || offsetsParsed.ok),
    ) { Text("布置作业") }

    for (a in assignments) {
        val p = a.progress
        TextButton(onClick = { state.openAssignment(a.id) }) {
            Text("${a.title} · ${a.kpName}" + (p?.let { " · 完成 ${it.finished}/${it.total}" } ?: "") + if (a.withdrawn) " · 已撤回" else "")
        }
    }
    detail?.let { a ->
        HorizontalDivider()
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(a.title, style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
            TextButton(onClick = { state.closeAssignment() }) { Text("收起") }
        }
        Text(
            (a.dueAt?.let { "截止：$it" } ?: "未设置截止") +
                (a.reminderOffsetsHours?.let { if (it.isEmpty()) " · 不提醒" else " · 提前 ${it.joinToString("、")} 小时提醒" } ?: ""),
            style = MaterialTheme.typography.bodySmall,
        )
        val notice by state.assignmentNotice.collectAsState()
        notice?.let {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(it, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                TextButton(onClick = { state.clearAssignmentNotice() }) { Text("知道了") }
            }
        }
        a.progress?.let {
            Text("共 ${it.total} 人 · 已派发 ${it.assigned} · 失败 ${it.failed} · 进行中 ${it.inProgress} · 已完成 ${it.finished}" +
                if (it.scored > 0) " · 平均分 ${formatScore(it.avgScore)}" else "", style = MaterialTheme.typography.bodySmall)
        }
        var reviewing by remember(a.id) { mutableStateOf<com.mathmistake.shared.model.AssignmentStudent?>(null) }
        for (s in a.students) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("${s.nickname.ifBlank { s.userId.take(8) }}：${assignmentStudentLabel(s)}", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                if (a.answerReviewEnabled && s.answerShared && s.userId.isNotBlank()) {
                    TextButton(onClick = { reviewing = s }) { Text("查看并评分") }
                }
            }
        }
        reviewing?.let { student ->
            AssignmentAnswerReviewDialog(
                competitionClient, a.id, student.userId, student.nickname.ifBlank { "学生" },
                onDismiss = { reviewing = null },
            )
        }
        if (a.withdrawn) {
            Text("该作业已撤回：不再提醒学生，也不可重新派发", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
        } else {
            if (hasRedispatchable(a)) OutlinedButton(onClick = { state.redispatchAssignment(a.id) }, enabled = !busy) { Text("重新派发失败项") }
            var editing by remember(a.id) { mutableStateOf(false) }
            var confirmNudge by remember(a.id) { mutableStateOf(false) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = { editing = true }, enabled = !busy) { Text("编辑截止与提醒") }
                OutlinedButton(onClick = { confirmNudge = true }, enabled = !busy) { Text("一键催交") }
            }
            if (editing) ScheduleEditDialog(a, onDismiss = { editing = false }) { dueEpoch, clearDue, offsets ->
                editing = false
                state.updateAssignmentSchedule(a.id, dueEpoch, clearDue, offsets)
            }
            if (confirmNudge) {
                AlertDialog(
                    onDismissRequest = { confirmNudge = false },
                    title = { Text("催交未完成的学生？") },
                    text = { Text("将向本作业所有未完成的学生推送提醒；同一作业短时间内不可重复催交。") },
                    confirmButton = { TextButton(onClick = { confirmNudge = false; state.nudgeAssignment(a.id) }) { Text("确认催交") } },
                    dismissButton = { TextButton(onClick = { confirmNudge = false }) { Text("取消") } },
                )
            }
            var confirmWithdraw by remember(a.id) { mutableStateOf(false) }
            if (confirmWithdraw) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = { confirmWithdraw = false; state.withdrawAssignment(a.id) }, enabled = !busy) { Text("确认撤回") }
                    TextButton(onClick = { confirmWithdraw = false }) { Text("取消") }
                }
            } else {
                OutlinedButton(onClick = { confirmWithdraw = true }, enabled = !busy) { Text("撤回作业") }
            }
        }
    }
}

/** 编辑截止与提醒：日期+时间选择绝对时刻（须晚于当前，可清除）；未改动截止时不重发 due_at。 */
@Composable
private fun ScheduleEditDialog(
    a: Assignment,
    onDismiss: () -> Unit,
    onSave: (dueEpochSec: Long?, clearDue: Boolean, offsets: List<Int>?) -> Unit,
) {
    val hadDue = a.dueAt != null
    var newDue by remember(a.id) { mutableStateOf<Long?>(null) }
    var offsetsText by remember(a.id) { mutableStateOf(a.reminderOffsetsHours?.joinToString(",") ?: "") }
    var dueTouched by remember(a.id) { mutableStateOf(false) }
    var picking by remember(a.id) { mutableStateOf(false) }
    val dueError = newDue?.let { validateDueEpoch(it, currentEpochSec()) }
    val willHaveDue = if (dueTouched) newDue != null && dueError == null else hadDue
    if (picking) DateTimePickDialog(onDismiss = { picking = false }) { newDue = it; dueTouched = true; picking = false }
    val offsetsParsed = parseReminderOffsets(offsetsText)
    val conflict = validateOffsetsWithDue(willHaveDue, offsetsParsed.value ?: emptyList())
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("编辑截止与提醒") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    (a.dueAt?.let { "当前截止：$it" } ?: "当前未设置截止") + "（新的截止必须在未来）",
                    style = MaterialTheme.typography.bodySmall,
                )
                OutlinedButton(
                    onClick = { picking = true },
                    modifier = Modifier.semantics { contentDescription = "选择作业截止日期和时间" },
                ) {
                    val shown = newDue
                    Text(
                        when {
                            dueTouched && shown == null -> "已清除截止"
                            shown != null -> "新截止 " + formatLocalDateTime(shown, deviceUtcOffsetSec(shown))
                            else -> "选择新的截止时间"
                        },
                    )
                }
                if (hadDue || newDue != null) {
                    TextButton(onClick = { newDue = null; dueTouched = hadDue }) { Text(if (hadDue) "清除截止" else "撤销选择") }
                }
                dueError?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
                OutlinedTextField(
                    value = offsetsText,
                    onValueChange = { offsetsText = it },
                    label = { Text("截止前提醒（小时，≤3 个，留空=不提醒）") },
                    singleLine = true,
                    enabled = willHaveDue,
                    isError = !offsetsParsed.ok || conflict != null,
                    supportingText = { (offsetsParsed.error ?: conflict)?.let { Text(it) } },
                )
            }
        },
        confirmButton = {
            TextButton(
                enabled = dueError == null && offsetsParsed.ok && conflict == null,
                onClick = {
                    val clear = dueTouched && newDue == null
                    onSave(if (dueTouched) newDue else null, clear, offsetsParsed.value)
                },
            ) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}
