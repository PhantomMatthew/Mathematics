package com.mathmistake.shared.auth

import com.mathmistake.shared.model.TokenPair
import kotlinx.coroutines.test.runTest
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

/**
 * 桌面端静态保护单测（jvmMain）：
 * FileTokenStore 写入后权限收紧 0600/0700；persistentDeviceId 首启生成并持久化。
 * Windows 无 POSIX 权限视图时跳过权限断言（实现本身 try/catch 忽略）。
 */
class FileTokenStoreTest {

    private val posixSupported =
        java.nio.file.FileSystems.getDefault().supportedFileAttributeViews().contains("posix")

    private fun tempDir(): File = Files.createTempDirectory("mathmistake-test").toFile()

    @Test
    fun saveRestrictsPermissionsToOwnerOnly() = runTest {
        val dir = tempDir()
        val store = FileTokenStore(File(dir, "auth.json"))

        store.save(TokenPair(accessToken = "acc", refreshToken = "ref"))

        if (posixSupported) {
            assertEquals(
                "rw-------",
                PosixFilePermissions.toString(Files.getPosixFilePermissions(File(dir, "auth.json").toPath())),
                "token 文件 0600",
            )
            assertEquals(
                "rwx------",
                PosixFilePermissions.toString(Files.getPosixFilePermissions(dir.toPath())),
                "目录 0700",
            )
        }
        assertEquals("acc", store.load()?.accessToken)
    }

    @Test
    fun persistentDeviceIdGeneratesOnceAndReuses() {
        val dir = tempDir()
        val file = File(dir, "device_id")

        val first = persistentDeviceId(file)
        val second = persistentDeviceId(file)

        assertEquals(first, second, "重启后复用同一 deviceId")
        assertTrue(first.isNotBlank())
        if (posixSupported) {
            assertEquals(
                "rw-------",
                PosixFilePermissions.toString(Files.getPosixFilePermissions(file.toPath())),
                "device_id 文件 0600",
            )
        }
    }

    @Test
    fun persistentDeviceIdDistinctAcrossFreshDirs() {
        val a = persistentDeviceId(File(tempDir(), "device_id"))
        val b = persistentDeviceId(File(tempDir(), "device_id"))
        assertNotEquals(a, b, "首启各自生成随机 UUID")
    }
}
