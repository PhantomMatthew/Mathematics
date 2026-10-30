package com.mathmistake.shared.ui

import androidx.compose.runtime.*
import java.util.concurrent.TimeUnit

@Composable
actual fun rememberLearningSpeech(): LearningSpeech = remember { object : LearningSpeech {
    var process: Process? = null
    override fun stop() { process?.destroy(); process = null }
    override fun close() = stop()
    override fun speak(text: String, speed: Float): Boolean {
        stop()
        if (text.isBlank()) return false
        return try {
            val os = System.getProperty("os.name").lowercase()
            val command = when {
                os.contains("mac") -> listOf("/usr/bin/say", "-r", (180 * speed).toInt().toString(), "--", text)
                os.contains("win") -> listOf("powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                    "[Console]::InputEncoding = [System.Text.Encoding]::UTF8; Add-Type -AssemblyName System.Speech; " +
                    "\$s = New-Object System.Speech.Synthesis.SpeechSynthesizer; " +
                    "\$s.Rate = [int]\$env:MATH_SPEECH_RATE; \$s.Speak([Console]::In.ReadToEnd())")
                else -> listOf("spd-say", "-w", "-r", ((speed - 1) * 100).toInt().toString(), "--", text)
            }
            val builder = ProcessBuilder(command).redirectOutput(ProcessBuilder.Redirect.DISCARD)
                .redirectError(ProcessBuilder.Redirect.DISCARD)
            if (os.contains("win")) builder.environment()["MATH_SPEECH_RATE"] = ((speed - 1) * 10).toInt().toString()
            process = builder.start()
            if (os.contains("win")) process!!.outputStream.bufferedWriter(Charsets.UTF_8).use { it.write(text) }
            !(process!!.waitFor(150, TimeUnit.MILLISECONDS) && process!!.exitValue() != 0)
        } catch (_: Exception) { false }
    }
} }
