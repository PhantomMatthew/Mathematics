package com.mathmistake.shared

actual val defaultBaseUrl: String = "http://localhost:9080"

actual fun currentEpochSec(): Long = System.currentTimeMillis() / 1000
