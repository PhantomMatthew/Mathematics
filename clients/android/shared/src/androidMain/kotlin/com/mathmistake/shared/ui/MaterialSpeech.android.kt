package com.mathmistake.shared.ui

import android.speech.tts.TextToSpeech
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import java.util.Locale

@Composable
actual fun rememberLearningSpeech(): LearningSpeech {
    val context = LocalContext.current.applicationContext
    return remember(context) { object : LearningSpeech {
        var ready = false
        val engine = TextToSpeech(context) { status -> ready = status == TextToSpeech.SUCCESS }
        override fun speak(text: String, speed: Float): Boolean {
            if (!ready || text.isBlank()) return false
            if (engine.setLanguage(Locale.SIMPLIFIED_CHINESE) < 0) return false
            engine.setSpeechRate(speed)
            return engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, "selected-learning-text") == TextToSpeech.SUCCESS
        }
        override fun stop() { engine.stop() }
        override fun close() { ready = false; engine.stop(); engine.shutdown() }
    } }
}
