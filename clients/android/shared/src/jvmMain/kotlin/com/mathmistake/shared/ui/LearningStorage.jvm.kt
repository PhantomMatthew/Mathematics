package com.mathmistake.shared.ui

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.Base64

class FileLearningStorage(private val root: File = File(System.getProperty("user.home"), ".mathmistakes/learning")) : LearningStorage {
    private fun file(scope: String) = File(root, Base64.getUrlEncoder().withoutPadding().encodeToString(scope.toByteArray()) + ".json")
    override fun read(scope: String): String? = file(scope).takeIf { it.isFile }?.readText()
    override fun write(scope: String, value: String) {
        check(root.isDirectory || root.mkdirs()) { "Cannot create learning draft directory" }
        val destination = file(scope)
        val next = File(destination.path + ".next")
        java.io.FileOutputStream(next).use { it.write(value.toByteArray()); it.fd.sync() }
        Files.move(next.toPath(), destination.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
    }
}
actual fun platformLearningStorage(): LearningStorage = FileLearningStorage()
