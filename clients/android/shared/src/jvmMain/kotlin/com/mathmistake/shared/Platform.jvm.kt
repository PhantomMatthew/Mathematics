package com.mathmistake.shared

actual val defaultBaseUrl: String = "http://localhost:9080"

actual fun currentEpochSec(): Long = System.currentTimeMillis() / 1000

actual fun deviceTimeZoneId(): String = java.util.TimeZone.getDefault().id

actual fun deviceUtcOffsetSec(epochSec: Long): Int = java.util.TimeZone.getDefault().getOffset(epochSec * 1000) / 1000
