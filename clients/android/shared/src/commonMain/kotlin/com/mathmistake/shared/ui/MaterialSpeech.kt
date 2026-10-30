package com.mathmistake.shared.ui

import androidx.compose.runtime.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay

interface LearningSpeech {
    fun speak(text: String, speed: Float): Boolean
    fun stop()
    fun close()
}
private object SpeechFocus {
    var epoch=0
    private var current:LearningSpeech?=null
    fun stop(){epoch++;current?.stop();current=null}
    fun claim(engine:LearningSpeech){current?.stop();current=engine}
    fun close(engine:LearningSpeech){if(current===engine)stop();engine.close()}
}

@Composable expect fun rememberLearningSpeech(): LearningSpeech

@Composable
fun MaterialSpeechControls(state: AppState, sources: Map<String, String>, sameAccount: suspend () -> Boolean) {
    val speech = rememberLearningSpeech()
    var selected by remember { mutableStateOf("") }
    var speed by remember { mutableStateOf(.8f) }
    var status by remember { mutableStateOf("") }
    var generation by remember { mutableIntStateOf(0) }
    val foreground by state.focusForeground.collectAsState()
    val scope = rememberCoroutineScope()
    fun stop() { generation++; SpeechFocus.stop();speech.stop() }
    LaunchedEffect(foreground, sources) { stop() }
    LaunchedEffect(speech) {
        while(true) { delay(1000); if(!sameAccount()) stop() }
    }
    DisposableEffect(speech) { onDispose { SpeechFocus.close(speech) } }
    Column {
        Text("朗读所选可见文本；不使用麦克风，低龄默认慢速")
        sources.keys.forEach { label ->
            OutlinedButton(onClick = { stop(); selected = label }) { Text("选择：$label") }
        }
        Slider(speed, { stop(); speed = it }, valueRange = .5f..1.4f,
            modifier=Modifier.semantics{contentDescription="朗读速度；低龄默认慢速"})
        OutlinedButton(enabled = foreground && sources.containsKey(selected), onClick = {
            stop(); val token = generation;val speechToken=SpeechFocus.epoch
            scope.launch {
                if(!sameAccount())stop()
                else if (token == generation && speechToken==SpeechFocus.epoch && foreground) {
                    SpeechFocus.claim(speech)
                    status = if (speech.speak(sources[selected].orEmpty().take(12000), speed))
                        "已请求平台朗读；可随时停止。若无声音或缺少引擎，请阅读下方文本" else "未安装可用语音引擎，请阅读下方文本"
                }
            }
        }) { Text("朗读所选文本") }
        OutlinedButton(onClick = { stop() }) { Text("停止朗读") }
        Text(status)
        SelectionContainer { Text(sources[selected].orEmpty()) }
    }
}
