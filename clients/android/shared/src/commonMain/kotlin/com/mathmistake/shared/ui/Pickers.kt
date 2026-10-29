package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DateRangePicker
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.rememberDateRangePickerState
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import com.mathmistake.shared.currentEpochSec
import com.mathmistake.shared.deviceUtcOffsetSec

/** 24 小时制时间选择对话框；确定回调 HH:MM。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun TimePickDialog(title: String, initial: String, onDismiss: () -> Unit, onPick: (String) -> Unit) {
    val (h, m) = if (isValidHHMM(initial)) initial.substring(0, 2).toInt() to initial.substring(3, 5).toInt() else 0 to 0
    val state = rememberTimePickerState(initialHour = h, initialMinute = m, is24Hour = true)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Column { TimePicker(state = state) } },
        confirmButton = {
            TextButton(onClick = {
                onPick(state.hour.toString().padStart(2, '0') + ":" + state.minute.toString().padStart(2, '0'))
            }) { Text("确定") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

/** 先选日期再选时间，回调绝对时刻（epoch 秒）；晚于当前由调用方/校验函数把关。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DateTimePickDialog(onDismiss: () -> Unit, onPick: (Long) -> Unit) {
    var dateMillis by remember { mutableStateOf<Long?>(null) }
    val chosen = dateMillis
    if (chosen == null) {
        val state = rememberDatePickerState()
        DatePickerDialog(
            onDismissRequest = onDismiss,
            confirmButton = {
                TextButton(enabled = state.selectedDateMillis != null, onClick = { dateMillis = state.selectedDateMillis }) { Text("下一步") }
            },
            dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
        ) { DatePicker(state = state) }
    } else {
        TimePickDialog("选择截止时间", "23:59", onDismiss) { hhmm ->
            val offset = deviceUtcOffsetSec(chosen.floorDiv(1000L))
            onPick(localDateTimeToEpochSec(chosen, hhmm.substring(0, 2).toInt(), hhmm.substring(3, 5).toInt(), offset))
        }
    }
}

/** 日期范围选择（含首尾日），回调 [from,to) 的 RFC3339。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DateRangePickDialog(onDismiss: () -> Unit, onPick: (String?, String?) -> Unit) {
    val state = rememberDateRangePickerState()
    DatePickerDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            TextButton(enabled = state.selectedStartDateMillis != null, onClick = {
                val s = state.selectedStartDateMillis
                val e = state.selectedEndDateMillis ?: s
                val offset = deviceUtcOffsetSec(currentEpochSec())
                val (from, to) = createdRangeBounds(s, e, offset)
                onPick(from, to)
            }) { Text("确定") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    ) { DateRangePicker(state = state) }
}
