package com.exercitare.android

import android.Manifest
import android.content.ContentResolver
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.core.content.FileProvider
import androidx.compose.ui.platform.LocalContext
import com.exercitare.shared.ui.App
import com.exercitare.shared.ui.AppState
import com.exercitare.shared.ui.parsePushRoute
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    override fun onResume() {
        super.onResume()
        (application as ExercitareApplication).graph.appState.setFocusForeground(true)
    }
    override fun onPause() {
        (application as ExercitareApplication).graph.appState.setFocusForeground(false)
        super.onPause()
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 100)
        }
        val state = (application as ExercitareApplication).graph.appState
        routePush(state, intent)
        setContent {
            ExercitareApp(state)
        }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        routePush((application as ExercitareApplication).graph.appState, intent)
    }

    // 通知点击（含后台系统托盘通知）的 data 以字符串 extras 到达；非作业类推送 parsePushRoute 返回 null
    private fun routePush(state: AppState, intent: android.content.Intent?) {
        val extras = intent?.extras ?: return
        val data = extras.keySet().mapNotNull { k -> extras.getString(k)?.let { k to it } }.toMap()
        parsePushRoute(data)?.let { state.handlePushRoute(it) }
        listOf("type", "route").forEach { intent.removeExtra(it) }
    }
}

@Composable
private fun ExercitareApp(state: AppState) {
    val context = LocalContext.current
    val composeScope = rememberCoroutineScope()
    val token by state.token.collectAsState()
    LaunchedEffect(token?.accessToken) {
        if (token != null) {
            FcmPushManager.refreshRegistration(context, (context.applicationContext as ExercitareApplication).graph)
        }
    }
    fun processImage(uri: Uri) {
        composeScope.launch {
            val prepared = withContext(Dispatchers.IO) {
                readAndConstrainImage(context.contentResolver, uri)
            }
            if (prepared == null) {
                state.showPlatformError("图片读取失败，请换一张重试")
                return@launch
            }
            val (bytes, ext) = prepared
            state.onCaptureImage(bytes, ext)
            OcrPreview.recognize(bytes) { preview -> state.setOcrPreview(preview) }
        }
    }
    val pickLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia(),
    ) { uri ->
        if (uri != null) processImage(uri)
    }
    var cameraUri by rememberSaveable { mutableStateOf<Uri?>(null) }
    val cameraLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.TakePicture(),
    ) { captured ->
        val uri = cameraUri
        cameraUri = null
        if (captured && uri != null) processImage(uri)
    }
    App(state, onCapture = {
        pickLauncher.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
    }, onOpenUrl = { url ->
        runCatching {
            context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(url)))
        }
    }, onCamera = {
        runCatching {
            val output = File(context.cacheDir, "captures/${UUID.randomUUID()}.jpg")
            check(output.parentFile?.mkdirs() == true || output.parentFile?.isDirectory == true)
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.pdfshare", output)
            cameraUri = uri
            cameraLauncher.launch(uri)
        }.onFailure {
            state.showPlatformError("无法启动系统相机，请改用相册或文件导入")
        }
    })
}

/** 录入图片大小上限（15MB）；超限走采样解码 + JPEG 重压缩降级，仍失败返回 null。 */
private const val MAX_IMAGE_BYTES = 15L * 1024 * 1024

/** 降级重压缩的目标最长边（像素）。 */
private const val DOWNSCALE_MAX_DIM = 1600

/**
 * 读取选图字节（IO 线程）：未超限按原字节 + MIME 推断扩展名返回；
 * 超限时采样解码重压缩为 JPEG（ext=jpg）降级，解码失败返回 null 交由上层提示。
 */
private fun readAndConstrainImage(resolver: ContentResolver, uri: Uri): Pair<ByteArray, String>? {
    val ext = when (resolver.getType(uri)) {
        "image/png" -> "png"
        "image/heic", "image/heif" -> "heic"
        "image/webp" -> "webp"
        else -> "jpg" // image/jpeg 及未知类型按 jpg 处理（openapi.yaml file_ext 枚举）
    }
    val raw = resolver.openInputStream(uri)?.use { readCapped(it, MAX_IMAGE_BYTES) }
    if (raw != null) return raw to ext
    // 超限（或流读取中断）：采样解码 + JPEG 重压缩降级
    val compressed = downscaleToJpeg(resolver, uri) ?: return null
    return compressed to "jpg"
}

/**  capped 读取：超过 cap 返回 null（避免 OOM 读入整张大图）。 */
private fun readCapped(input: InputStream, cap: Long): ByteArray? {
    val out = ByteArrayOutputStream()
    val buf = ByteArray(64 * 1024)
    var total = 0L
    while (true) {
        val n = input.read(buf)
        if (n < 0) break
        total += n
        if (total > cap) return null
        out.write(buf, 0, n)
    }
    return out.toByteArray()
}

/** 超限降级：两遍 decodeStream（首遍仅读尺寸），按最长边 1600px 采样后 JPEG quality 85 重压缩。 */
private fun downscaleToJpeg(resolver: ContentResolver, uri: Uri): ByteArray? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    var sample = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) > DOWNSCALE_MAX_DIM) sample *= 2
    val opts = BitmapFactory.Options().apply { inSampleSize = sample }
    val bitmap = resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) } ?: return null
    val out = ByteArrayOutputStream()
    return try {
        bitmap.compress(Bitmap.CompressFormat.JPEG, 85, out)
        out.toByteArray()
    } finally {
        bitmap.recycle()
    }
}
