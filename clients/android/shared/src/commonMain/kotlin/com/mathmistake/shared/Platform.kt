package com.mathmistake.shared

/**
 * 开发网关（openapi.yaml servers）端口 9080。
 * Android 模拟器访问宿主机必须走 10.0.2.2，桌面端直接用 localhost。
 * 生产环境地址后续走构建变体（BuildConfig / 打包参数）注入。
 */
expect val defaultBaseUrl: String

/** 当前 Unix 秒（UTC），各平台实现。 */
expect fun currentEpochSec(): Long

/** 设备时区 IANA ID（如 Asia/Shanghai），免打扰时区默认值。 */
expect fun deviceTimeZoneId(): String

/** 设备时区在给定时刻的 UTC 偏移（秒，含夏令时）。 */
expect fun deviceUtcOffsetSec(epochSec: Long): Int
