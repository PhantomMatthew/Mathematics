package com.mathmistake.shared.ui

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp
import com.hrm.latex.renderer.LatexAutoWrap
import com.hrm.latex.renderer.model.LatexConfig
import com.hrm.latex.renderer.model.LatexTheme

@Composable
fun MathFormula(
    latex: String,
    modifier: Modifier = Modifier,
    fontSize: TextUnit = 16.sp,
) {
    if (latex.isBlank()) return
    LatexAutoWrap(
        latex = latex,
        modifier = modifier.semantics { contentDescription = "公式：$latex" },
        config = LatexConfig(
            fontSize = fontSize,
            theme = LatexTheme.material3(),
            accessibilityEnabled = true,
        ),
    )
}
