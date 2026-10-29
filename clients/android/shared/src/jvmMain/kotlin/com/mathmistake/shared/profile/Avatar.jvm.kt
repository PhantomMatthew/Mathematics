package com.mathmistake.shared.profile

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import java.awt.RenderingHints
import java.awt.image.BufferedImage
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import javax.imageio.IIOImage
import javax.imageio.ImageIO
import javax.imageio.ImageWriteParam

actual fun compressAvatar(raw: ByteArray): ByteArray? {
    val src = runCatching { ImageIO.read(ByteArrayInputStream(raw)) }.getOrNull() ?: return null
    val (w, h) = fitAvatarDimensions(src.width, src.height)
    // JPEG 无 alpha：透明 PNG 铺白底
    val rgb = BufferedImage(w, h, BufferedImage.TYPE_INT_RGB)
    rgb.createGraphics().apply {
        setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR)
        color = java.awt.Color.WHITE
        fillRect(0, 0, w, h)
        drawImage(src, 0, 0, w, h, null)
        dispose()
    }
    val writer = ImageIO.getImageWritersByFormatName("jpeg").next()
    try {
        for (q in AVATAR_JPEG_QUALITIES) {
            val out = ByteArrayOutputStream()
            val param = writer.defaultWriteParam.apply {
                compressionMode = ImageWriteParam.MODE_EXPLICIT
                compressionQuality = q / 100f
            }
            ImageIO.createImageOutputStream(out).use { ios ->
                writer.output = ios
                writer.write(null, IIOImage(rgb, null, null), param)
            }
            if (out.size() <= AVATAR_MAX_BYTES) return out.toByteArray()
        }
        return null
    } finally {
        writer.dispose()
    }
}

actual fun decodeImageBitmap(bytes: ByteArray): ImageBitmap? =
    runCatching { ImageIO.read(ByteArrayInputStream(bytes))?.toComposeImageBitmap() }.getOrNull()
