package com.mathmistake.android

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * ML Kit 端侧文字识别预览（中文模型，捆绑式离线可用）。
 * 仅用于录入等待期的本地即时反馈：结果只进 UI 状态（AppState.setOcrPreview），
 * 不写本地库、不进同步 payload；权威结果（含公式 LaTeX）以服务端 OCR 为准。
 */
object OcrPreview {
    /** 预览解码的最长边上限（像素）：大图采样缩小，避免全尺寸解码占内存/拖慢识别。 */
    private const val PREVIEW_MAX_DIM = 2048

    private val recognizer by lazy {
        TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /**
     * 异步识别图片字节，回调识别文本（解码/识别失败或无文本时回调 null）。
     * Bitmap 解码在 IO 线程采样进行（回调线程解码大图会卡 UI）；
     * 结果回调线程由 ML Kit 决定，AppState 状态流写入线程安全。
     */
    fun recognize(bytes: ByteArray, onResult: (String?) -> Unit) {
        scope.launch {
            val bitmap = decodeSampled(bytes)
            if (bitmap == null) {
                onResult(null)
                return@launch
            }
            recognizer.process(InputImage.fromBitmap(bitmap, 0))
                .addOnSuccessListener { result -> onResult(result.text.trim().ifBlank { null }) }
                .addOnFailureListener { onResult(null) }
        }
    }

    /** 采样解码：先读尺寸再按最长边 PREVIEW_MAX_DIM 降采样。 */
    private fun decodeSampled(bytes: ByteArray): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) > PREVIEW_MAX_DIM) sample *= 2
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
    }
}
