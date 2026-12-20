package com.exercitare.shared

import java.io.File

fun migrateLegacyDesktopStorage(home: File = File(System.getProperty("user.home"))) {
    val legacy = File(home, ".mathmistakes")
    val destination = File(home, ".exercitare")
    if (destination.exists() || !legacy.isDirectory) return
    legacy.copyRecursively(destination, overwrite = false)
}
