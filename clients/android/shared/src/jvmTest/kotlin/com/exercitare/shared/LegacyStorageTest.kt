package com.exercitare.shared

import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class LegacyStorageTest {
    @Test
    fun copiesLegacyDesktopDataBeforeFirstNewLaunch() {
        val home = Files.createTempDirectory("exercitare-migration").toFile()
        try {
            val legacy = home.resolve(".mathmistakes").apply { mkdirs() }
            legacy.resolve("auth.json").writeText("tokens")
            legacy.resolve("exercitare-sync.db").writeBytes(byteArrayOf(1, 2, 3))

            migrateLegacyDesktopStorage(home)

            assertEquals("tokens", home.resolve(".exercitare/auth.json").readText())
            assertTrue(home.resolve(".exercitare/exercitare-sync.db").isFile)
            assertTrue(legacy.resolve("auth.json").isFile)
        } finally {
            home.deleteRecursively()
        }
    }
}
