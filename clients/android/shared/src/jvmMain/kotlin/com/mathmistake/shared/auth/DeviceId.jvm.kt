package com.mathmistake.shared.auth

import java.io.File
import java.util.UUID

/**
 * desktop（jvm）：设备 ID（X-Device-Id，协议 §11）首启生成 UUID 并持久化到
 * ~/.mathmistakes/device_id（与 token 同目录，0600/0700），取代硬编码占位值。
 */
fun persistentDeviceId(
    file: File = File(System.getProperty("user.home"), ".mathmistakes/device_id"),
): String {
    if (file.isFile) {
        file.readText().trim().takeIf { it.isNotEmpty() }?.let { return it }
    }
    val id = UUID.randomUUID().toString()
    file.parentFile?.mkdirs()
    file.writeText(id)
    restrictToOwnerOnly(file)
    return id
}
