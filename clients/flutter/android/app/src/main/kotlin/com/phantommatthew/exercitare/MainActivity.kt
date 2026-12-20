package com.phantommatthew.exercitare

import android.graphics.BitmapFactory
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val recognizer by lazy {
        TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "exercitare/textbook_ocr")
            .setMethodCallHandler { call, result ->
                val bytes = call.argument<ByteArray>("bytes")
                when (call.method) {
                    "pdfPageCount" -> {
                        val path = call.argument<String>("path")
                        if (path == null) {
                            result.error("INVALID_PDF", "PDF 路径为空", null)
                        } else {
                            Thread {
                                try {
                                    val count = PDDocument.load(File(path)).use { it.numberOfPages }
                                    runOnUiThread { result.success(count) }
                                } catch (error: Exception) {
                                    runOnUiThread { result.error("PDF_FAILED", error.message, null) }
                                }
                            }.start()
                        }
                    }
                    "extractPdf" -> {
                        if (bytes == null) {
                            result.error("INVALID_PDF", "PDF 内容为空", null)
                        } else {
                            Thread {
                                try {
                                    val text = PDDocument.load(bytes).use { PDFTextStripper().getText(it) }
                                    runOnUiThread { result.success(text) }
                                } catch (error: Exception) {
                                    runOnUiThread { result.error("PDF_FAILED", error.message, null) }
                                }
                            }.start()
                        }
                    }
                    "recognize" -> {
                        val bitmap = bytes?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
                        if (bitmap == null) {
                            result.error("INVALID_IMAGE", "无法解码图片", null)
                        } else {
                            recognizer.process(InputImage.fromBitmap(bitmap, 0))
                                .addOnSuccessListener { result.success(it.text) }
                                .addOnFailureListener { result.error("OCR_FAILED", it.message, null) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        recognizer.close()
        super.onDestroy()
    }
}
