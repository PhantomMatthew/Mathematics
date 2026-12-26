package com.exercitare.shared.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Surface
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp

object ExercitareColors {
    val Primary = Color(0xFF2563EB)
    val PrimarySoft = Color(0xFFEAF1FF)
    val Background = Color(0xFFF5F6FA)
    val Surface = Color(0xFFFFFFFF)
    val SurfaceSoft = Color(0xFFF8FAFD)
    val Text = Color(0xFF172033)
    val SecondaryText = Color(0xFF697386)
    val Outline = Color(0xFFE4E8F0)
    val Success = Color(0xFF16866B)
}

@Composable
fun ExercitareTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = lightColorScheme(
            primary = ExercitareColors.Primary,
            onPrimary = Color.White,
            primaryContainer = ExercitareColors.PrimarySoft,
            onPrimaryContainer = ExercitareColors.Primary,
            background = ExercitareColors.Background,
            onBackground = ExercitareColors.Text,
            surface = ExercitareColors.Surface,
            onSurface = ExercitareColors.Text,
            surfaceVariant = ExercitareColors.SurfaceSoft,
            onSurfaceVariant = ExercitareColors.SecondaryText,
            outline = ExercitareColors.Outline,
        ),
        shapes = Shapes(
            small = RoundedCornerShape(10.dp),
            medium = RoundedCornerShape(16.dp),
            large = RoundedCornerShape(22.dp),
        ),
        content = content,
    )
}

@Composable
fun ExercitareCard(
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(20.dp),
        color = ExercitareColors.Surface,
        border = BorderStroke(1.dp, ExercitareColors.Outline),
        content = content,
    )
}
