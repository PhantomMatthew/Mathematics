package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.deviceTimeZoneId

/** 通知偏好 / 免打扰（GET/PUT /notifications/preferences，整体替换）。 */
@Composable
internal fun NotificationSettingsScreen(state: AppState) {
    val prefs by state.notificationPrefs.collectAsState()
    val notice by state.notificationNotice.collectAsState()
    val busy by state.busy.collectAsState()
    val loaded = prefs

    if (loaded == null) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("通知与免打扰", style = MaterialTheme.typography.titleLarge)
            Text(if (busy) "加载中…" else "尚未加载通知偏好", style = MaterialTheme.typography.bodySmall)
            OutlinedButton(onClick = { state.openNotificationSettings() }, enabled = !busy) { Text("重试") }
            OutlinedButton(onClick = { state.navigate(Screen.Settings) }) { Text("返回设置") }
        }
        return
    }

    // 以服务端版本（updated_at）为 key：保存后/重新加载后表单重置为最新值
    val key = loaded.updatedAt ?: "init"
    var review by remember(key) { mutableStateOf(loaded.categories.review) }
    var assignment by remember(key) { mutableStateOf(loaded.categories.assignment) }
    var system by remember(key) { mutableStateOf(loaded.categories.system) }
    var quietEnabled by remember(key) { mutableStateOf(loaded.quietHours != null) }
    var start by remember(key) { mutableStateOf(loaded.quietHours?.start ?: "22:00") }
    var end by remember(key) { mutableStateOf(loaded.quietHours?.end ?: "07:00") }
    var timezone by remember(key) { mutableStateOf(loaded.quietHours?.timezone ?: deviceTimeZoneId()) }

    Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("通知与免打扰", style = MaterialTheme.typography.titleLarge)
        PrefSwitch("复习提醒", review) { review = it }
        PrefSwitch("作业通知", assignment) { assignment = it }
        PrefSwitch("系统通知", system) { system = it }
        Text(
            "免打扰期间：系统通知会被丢弃；复习提醒与作业通知会延后到免打扰结束后发送。",
            style = MaterialTheme.typography.bodySmall,
        )
        PrefSwitch("开启免打扰", quietEnabled) { quietEnabled = it }
        if (quietEnabled) {
            var pickStart by remember(key) { mutableStateOf(false) }
            var pickEnd by remember(key) { mutableStateOf(false) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(
                    onClick = { pickStart = true },
                    modifier = Modifier.weight(1f).semantics { contentDescription = "免打扰开始时间 $start，点击选择" },
                ) { Text("开始 $start") }
                OutlinedButton(
                    onClick = { pickEnd = true },
                    modifier = Modifier.weight(1f).semantics { contentDescription = "免打扰结束时间 $end，点击选择" },
                ) { Text("结束 $end") }
            }
            if (pickStart) TimePickDialog("选择免打扰开始时间", start, { pickStart = false }) { start = it; pickStart = false }
            if (pickEnd) TimePickDialog("选择免打扰结束时间", end, { pickEnd = false }) { end = it; pickEnd = false }
            if (!isValidHHMM(start) || !isValidHHMM(end) || start == end) {
                Text("开始与结束时间必须有效且不相同。", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
            }
            if (isOvernight(start, end)) {
                Text("该时段跨午夜：从当天 $start 持续到次日 $end。", style = MaterialTheme.typography.bodySmall)
            }
            OutlinedTextField(
                value = timezone, onValueChange = { timezone = it }, singleLine = true,
                label = { Text("时区（IANA，默认设备时区）") }, modifier = Modifier.fillMaxWidth(),
            )
            OutlinedButton(onClick = { timezone = deviceTimeZoneId() }) { Text("使用设备时区") }
        }
        notice?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(
                onClick = {
                    state.saveNotificationPreferences(
                        buildQuietHoursRequest(review, assignment, system, quietEnabled, start, end, timezone),
                    )
                },
                enabled = !busy,
            ) { Text("保存") }
            OutlinedButton(onClick = { state.navigate(Screen.Settings) }) { Text("返回设置") }
        }
    }
}

@Composable
private fun PrefSwitch(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
        Text(label)
        Switch(checked = checked, onCheckedChange = onChange)
    }
}
