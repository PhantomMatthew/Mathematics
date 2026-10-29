package com.mathmistake.shared.auth

import com.mathmistake.shared.model.TokenPair
import kotlinx.serialization.json.Json
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission

/**
 * 权限收紧（桌面端 token 静态保护）：文件 0600、父目录 0700，仅属主可读写。
 * Windows 不支持 POSIX 权限视图，setPosixFilePermissions 抛 UnsupportedOperationException，
 * 此时静默忽略（Windows 依赖用户目录 ACL 隔离，无等价 POSIX 语义）。
 */
internal fun restrictToOwnerOnly(file: File) {
    file.parentFile?.let { dir ->
        runCatching {
            Files.setPosixFilePermissions(
                dir.toPath(),
                setOf(
                    PosixFilePermission.OWNER_READ,
                    PosixFilePermission.OWNER_WRITE,
                    PosixFilePermission.OWNER_EXECUTE,
                ),
            )
        }
    }
    runCatching {
        Files.setPosixFilePermissions(
            file.toPath(),
            setOf(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE),
        )
    }
}

/** desktop（jvm）：TokenPair 存用户目录 JSON 配置文件，写入后收紧 0600/0700。 */
class FileTokenStore(
    private val file: File = File(System.getProperty("user.home"), ".mathmistakes/auth.json"),
) : TokenStore {
    private val json = Json { ignoreUnknownKeys = true }

    override suspend fun load(): TokenPair? {
        if (!file.isFile) return null
        restrictToOwnerOnly(file) // 收紧历史遗留的宽松权限
        return runCatching { json.decodeFromString<TokenPair>(file.readText()) }.getOrNull()
    }

    override suspend fun save(tokens: TokenPair) {
        file.parentFile?.mkdirs()
        file.writeText(json.encodeToString(TokenPair.serializer(), tokens))
        restrictToOwnerOnly(file)
    }

    override suspend fun clear() {
        file.delete()
    }
}

actual fun createPlatformTokenStore(): TokenStore = FileTokenStore()
