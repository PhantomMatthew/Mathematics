package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.KeyboardType
import kotlinx.coroutines.launch
import kotlinx.serialization.json.*

@Composable
internal fun LearnerLogin(state: AppState) {
    var accepting by remember { mutableStateOf(false) }
    var recovering by remember { mutableStateOf(false) }
    var username by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var confirmed by remember { mutableStateOf(false) }
    var preview by remember { mutableStateOf<JsonObject?>(null) }
    var scopes by remember { mutableStateOf(emptySet<String>()) }
    var error by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    val coroutine = rememberCoroutineScope()
    Text("独立学习账号：孩子自己保管密码、控制共享；家长不能重置。密码与交接码不保存到草稿。")
    Row { Checkbox(recovering,{recovering=it;accepting=false;code="";password="";preview=null},enabled=!busy);Text("忘记密码：使用本人恢复码") }
    if(recovering) {
        Text("恢复消费整批码并撤销旧会话，不恢复家庭共享。成功后重新生成恢复码。")
        OutlinedTextField(code,{code=it},label={Text("本人保管的恢复码")},visualTransformation=PasswordVisualTransformation(),
            keyboardOptions=KeyboardOptions(keyboardType=KeyboardType.Password,autoCorrectEnabled=false),enabled=!busy)
    }
    if(!recovering)
    Row { Checkbox(accepting, { accepting = it; preview = null; confirmed = false; scopes = emptySet() },enabled = !busy); Text("首次接收托管档案") }
    if (accepting) {
        OutlinedTextField(code, { code = it; preview = null; confirmed = false; scopes = emptySet() }, label = { Text("一次性交接码") },enabled = !busy)
        OutlinedButton(enabled = !busy, onClick = { busy = true; coroutine.launch {
            try { preview = state.previewLearnerHandoff(code) } catch (e: Exception) { error = e.message.orEmpty() }
            finally { busy = false }
        } }) { Text("预览交接对象") }
        preview?.let { p ->
            Text("${p["nickname"].familyText()} · 来自 ${p["parent_name"].familyText()} · 到期 ${p["expires_at"].familyText()}")
            p["requested_scopes"].familyScopes().forEach { permission ->
                Row {
                    Checkbox(permission in scopes, { scopes = if (it) scopes + permission else scopes - permission },enabled = !busy)
                    Text(familyPermissions[permission] ?: permission)
                }
            }
            Row { Checkbox(confirmed, { confirmed = it },enabled = !busy); Text("我确认接收档案，仅共享所选权限") }
        }
    }
    OutlinedTextField(username, { username = it }, label = { Text("用户名（6–40位 ASCII 字母、数字、_.-）") },enabled = !busy)
    OutlinedTextField(password, { password = it }, label = { Text(if(recovering)"新密码（12–128 UTF-8 字节）" else "密码（12–128 UTF-8 字节）") },
        keyboardOptions=KeyboardOptions(keyboardType=KeyboardType.Password,autoCorrectEnabled=false),
        visualTransformation = PasswordVisualTransformation(), modifier = Modifier.fillMaxWidth(),enabled = !busy)
    if (error.isNotEmpty()) Text(error)
    Button(enabled = !busy && (!accepting || (preview != null && confirmed)), onClick = {
        val name = username.trim().lowercase()
        if (!Regex("[a-z0-9][a-z0-9_.-]{5,39}").matches(name) || password.encodeToByteArray().size !in 12..128) {
            error = "请检查用户名和密码长度"
        } else {
            busy = true
            val login = state.learnerLogin(buildJsonObject {
                put("username", name)
                if(recovering) {put("new_password",password);put("code",code)} else put("password", password)
                if (accepting) { put("code", code); put("confirmed", true); put("granted_scopes", JsonArray(scopes.sorted().map(::JsonPrimitive))) }
            })
            password = ""; code = ""; preview = null; confirmed = false; scopes = emptySet()
            coroutine.launch { login.join(); busy = false }
        }
    }) { Text(if(recovering) "恢复密码并登录" else if (accepting) "接收档案并登录" else "独立账号登录") }
    DisposableEffect(Unit) { onDispose { password = ""; code = "" } }
}
