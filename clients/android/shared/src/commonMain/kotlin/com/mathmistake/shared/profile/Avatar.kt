package com.mathmistake.shared.profile

import androidx.compose.ui.graphics.ImageBitmap
import com.mathmistake.shared.net.ApiHttpException

/** 服务端头像上限（STS 响应 max_bytes 为准，此为兜底）。 */
const val AVATAR_MAX_BYTES = 1_048_576L

/** 缩放目标最长边。 */
const val AVATAR_MAX_EDGE = 512

/** JPEG 质量阶梯：逐级降低直至 ≤ 上限。 */
val AVATAR_JPEG_QUALITIES = intArrayOf(90, 80, 70, 60, 50, 40, 30)

/** 服务端只接受 jpeg/png/webp（heic/gif 400 AVATAR_BAD_TYPE）。 */
enum class AvatarFormat(val ext: String, val mime: String) {
    JPEG("jpg", "image/jpeg"),
    PNG("png", "image/png"),
    WEBP("webp", "image/webp"),
}

/** 按魔数识别格式；无法识别（含 heic/gif）返回 null。 */
fun sniffAvatarFormat(b: ByteArray): AvatarFormat? = when {
    b.size >= 3 && b[0] == 0xFF.toByte() && b[1] == 0xD8.toByte() && b[2] == 0xFF.toByte() -> AvatarFormat.JPEG
    b.size >= 8 && b[0] == 0x89.toByte() && b[1] == 'P'.code.toByte() && b[2] == 'N'.code.toByte() &&
        b[3] == 'G'.code.toByte() -> AvatarFormat.PNG
    b.size >= 12 && b.copyOfRange(0, 4).decodeToString() == "RIFF" && b.copyOfRange(8, 12).decodeToString() == "WEBP" -> AvatarFormat.WEBP
    else -> null
}

/** 等比缩放到最长边 ≤ maxEdge（不放大）。 */
fun fitAvatarDimensions(width: Int, height: Int, maxEdge: Int = AVATAR_MAX_EDGE): Pair<Int, Int> {
    require(width > 0 && height > 0)
    val longest = maxOf(width, height)
    if (longest <= maxEdge) return width to height
    val scale = maxEdge.toDouble() / longest
    return maxOf(1, (width * scale).toInt()) to maxOf(1, (height * scale).toInt())
}

/** 头像上传状态机：Idle → Preparing（压缩）→ Uploading(进度) → Saving（PATCH）→ Done / Failed。 */
sealed interface AvatarUploadState {
    data object Idle : AvatarUploadState
    data object Preparing : AvatarUploadState
    data class Uploading(val sent: Long, val total: Long) : AvatarUploadState {
        /** 0f..1f；total 未知时 0。 */
        val fraction: Float get() = if (total <= 0) 0f else (sent.toFloat() / total).coerceIn(0f, 1f)
    }
    data object Saving : AvatarUploadState
    data object Done : AvatarUploadState
    data class Failed(val message: String) : AvatarUploadState
}

private val AVATAR_ERRORS = mapOf(
    "INVALID_AVATAR_KEY" to "头像标识无效，请重新选择图片上传",
    "AVATAR_NOT_UPLOADED" to "头像尚未上传成功，请重试",
    "AVATAR_TOO_LARGE" to "头像图片超过 1MB，请换一张更小的图片",
    "AVATAR_BAD_TYPE" to "头像仅支持 JPG、PNG、WebP 格式",
    "AVATAR_URL_DEPRECATED" to "应用版本过旧，请更新后再设置头像",
)

/** 服务端头像相关错误码 → 中文；非头像错误码返回 null。 */
fun avatarErrorForCode(code: String): String? = AVATAR_ERRORS[code]

/** 上传链路异常 → 用户提示（503 UPSTREAM_ERROR 单独给存储不可用提示）。 */
fun avatarErrorMessage(e: Throwable): String {
    if (e is ApiHttpException) {
        avatarErrorForCode(e.code)?.let { return it }
        if (e.status == 503 || e.code == "UPSTREAM_ERROR") return "存储服务暂不可用，请稍后重试"
        if (e.status == 401) return "登录已失效，请重新登录"
        return "头像上传失败（${e.status}）"
    }
    return "头像上传失败：${e.message ?: "网络异常"}"
}

/** 无头像时的占位字符（昵称首字，空则「我」）。 */
fun avatarPlaceholderText(nickname: String): String =
    nickname.trim().firstOrNull()?.toString() ?: "我"

/** 压缩为 ≤ AVATAR_MAX_BYTES、最长边 ≤ 512 的 JPEG；无法解码返回 null。 */
expect fun compressAvatar(raw: ByteArray): ByteArray?

/** 解码为可显示位图；失败返回 null。 */
expect fun decodeImageBitmap(bytes: ByteArray): ImageBitmap?
